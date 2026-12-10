defmodule AwardsVoter.Context.LegacyData do
  @moduledoc false

  alias AwardsVoter.Repo

  def report do
    shows = rows("shows")
    ballots = rows("ballots")
    categories = Enum.flat_map(shows, &(&1["categories"] || []))
    nominees = Enum.flat_map(categories, &(&1["contestants"] || []))
    votes = Enum.flat_map(ballots, &(&1["votes"] || []))

    %{
      shows: length(shows),
      categories: length(categories),
      nominations: length(nominees),
      ballots: length(ballots),
      votes: length(votes),
      duplicate_category_ids: duplicates(categories),
      duplicate_nomination_ids: duplicates(nominees),
      invalid_ids:
        Enum.count(shows ++ categories ++ nominees ++ ballots, fn row ->
          not match?({:ok, _}, Ecto.UUID.cast(row["id"]))
        end),
      saved_images: Enum.count(nominees, &present?(&1["image_url"])),
      saved_wikipedia_links: Enum.count(nominees, &present?(&1["wiki_url"])),
      saved_achievements:
        Enum.reduce(nominees, 0, &(length(&1["sourced_achievements"] || []) + &2)),
      orphan_ballots:
        Enum.count(ballots, fn b -> not Enum.any?(shows, &(&1["id"] == b["show_id"])) end),
      invalid_winners: Enum.count(categories, &invalid_winner?/1),
      invalid_votes: Enum.count(ballots, &invalid_ballot?(&1, shows))
    }
  end

  def import do
    report = report()

    if report.invalid_ids + report.duplicate_category_ids + report.duplicate_nomination_ids +
         report.orphan_ballots + report.invalid_winners + report.invalid_votes > 0,
       do: raise("Resolve the reported data issues before importing.")

    AwardsVoter.Context.Entities.transaction(
      fn ->
        if Repo.exists?(AwardsVoter.Context.Tables.ShowTable),
          do: Repo.rollback("Normalized shows already exist; import was not repeated.")

        Enum.each(rows("shows"), &import_show!/1)
        Enum.each(rows("ballots"), &import_ballot!/1)

        verify!()
        report
      end,
      timeout: 120_000
    )
  end

  def verify! do
    alias AwardsVoter.Context.Models.{Show, Ballot}
    alias AwardsVoter.Context.Tables.{ShowTable, BallotTable}
    shows = rows("shows")
    ballots = rows("ballots")

    Enum.each(shows, fn attrs ->
      expected = Ecto.embedded_load(Show, attrs, :json)
      actual = ShowTable.get(expected.id)

      unless match?(%Show{}, actual) and preserved?(show_values(expected), show_values(actual)),
        do: raise("Saved show details, ordering or winner references did not survive import.")
    end)

    Enum.each(ballots, fn attrs ->
      expected = Ecto.embedded_load(Ballot, attrs, :json)
      actual = BallotTable.get_by_id(expected.id)

      unless match?(%Ballot{}, actual) and ballot_values(expected) == ballot_values(actual),
        do: raise("A saved ballot or vote reference did not survive import.")
    end)

    %{shows_checked: length(shows), ballots_checked: length(ballots)}
  end

  defp show_values(show) do
    categories =
      Enum.map(show.categories, fn category ->
        %{
          id: category.id,
          name: category.name,
          description: category.description,
          nomination_ids: Enum.map(category.contestants, & &1.id),
          contestants:
            Enum.map(category.contestants, fn nominee ->
              nominee
              |> Map.from_struct()
              |> Map.reject(fn {_key, value} -> value in [nil, "", []] end)
            end),
          winner_id: if(category.winner, do: category.winner.id, else: "none")
        }
      end)

    show
    |> Map.from_struct()
    |> Map.put(:categories, categories)
    |> Map.put(:category_ids, Enum.map(show.categories, & &1.id))
    |> Map.update!(:air_datetime, fn value ->
      if is_binary(value), do: String.slice(value, 0, 16), else: value
    end)
  end

  defp ballot_values(ballot) do
    votes = Enum.map(ballot.votes, &{&1.id, &1.category.id, &1.contestant.id}) |> Enum.sort()
    ballot |> Map.from_struct() |> Map.put(:votes, votes)
  end

  defp preserved?(nil, _actual), do: true
  defp preserved?("", _actual), do: true

  defp preserved?(expected, actual) when is_map(expected) and is_map(actual),
    do: Enum.all?(expected, fn {key, value} -> preserved?(value, Map.get(actual, key)) end)

  defp preserved?(expected, actual) when is_list(expected) and is_list(actual),
    do:
      length(expected) == length(actual) and
        Enum.all?(Enum.zip(expected, actual), fn {a, b} -> preserved?(a, b) end)

  defp preserved?(expected, actual), do: expected == actual

  def rows(name) when name in ["shows", "ballots"] do
    table =
      if Repo.query!("SELECT to_regclass($1)", ["public.legacy_" <> name]).rows == [[nil]],
        do: name,
        else: "legacy_" <> name

    case Repo.query!(
           "SELECT column_name FROM information_schema.columns WHERE table_name = $1 AND column_name = 'data'",
           [table]
         ).rows do
      [] -> []
      _ -> Enum.map(Repo.query!("SELECT data FROM #{table} ORDER BY id").rows, &hd/1)
    end
  end

  defp duplicates(rows) do
    rows |> Enum.frequencies_by(& &1["id"]) |> Enum.count(fn {_id, count} -> count > 1 end)
  end

  defp import_show!(attrs) do
    case AwardsVoter.Context.Models.Show.create(attrs) do
      {:ok, _} ->
        show = Ecto.embedded_load(AwardsVoter.Context.Models.Show, attrs, :json)
        AwardsVoter.Context.Catalog.persist_show(show)

      {:errors, _} ->
        Repo.rollback("A saved show could not be validated.")
    end
  end

  defp import_ballot!(attrs) do
    case AwardsVoter.Context.Models.Ballot.create(attrs) do
      {:ok, _} ->
        ballot = Ecto.embedded_load(AwardsVoter.Context.Models.Ballot, attrs, :json)
        AwardsVoter.Context.Tables.BallotTable.save([{ballot.id, ballot}])

      {:errors, _} ->
        Repo.rollback("A saved ballot could not be validated.")
    end
  end

  defp invalid_winner?(category) do
    winner = category["winner"]
    winner && not Enum.any?(category["contestants"] || [], &(&1["id"] == winner["id"]))
  end

  defp invalid_ballot?(ballot, shows) do
    show = Enum.find(shows, &(&1["id"] == ballot["show_id"]))
    Enum.any?(ballot["votes"] || [], &invalid_vote?(&1, show))
  end

  defp invalid_vote?(_vote, nil), do: true

  defp invalid_vote?(vote, show) do
    category =
      Enum.find(show["categories"] || [], &(&1["id"] == get_in(vote, ["category", "id"])))

    is_nil(category) or
      not Enum.any?(
        category["contestants"] || [],
        &(&1["id"] == get_in(vote, ["contestant", "id"]))
      )
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
