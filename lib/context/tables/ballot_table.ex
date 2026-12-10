defmodule AwardsVoter.Context.Tables.BallotTable do
  @moduledoc "Relational ballot and vote persistence."
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias AwardsVoter.Context.{Catalog, Entities}
  alias AwardsVoter.Context.Models.{Ballot, Vote}
  alias AwardsVoter.Context.Records.VoteRecord
  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Repo

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "ballots" do
    field :show_id, Ecto.UUID
    field :voter, :string
    field :ballot_name, :string
    timestamps(type: :utc_datetime_usec)
  end

  def all, do: present(Repo.all(__MODULE__))

  def all_ballots_for_voter(voter),
    do: present(Repo.all(from b in __MODULE__, where: b.voter == ^voter))

  def all_ballots_for_show(id) do
    if valid_id?(id),
      do: present(Repo.all(from b in __MODULE__, where: b.show_id == ^id)),
      else: []
  end

  def get_by_id(id) do
    if valid_id?(id), do: one(Repo.get(__MODULE__, id)), else: :not_found
  end

  def get_by_voter_and_show(voter, show_id) do
    if valid_id?(show_id),
      do:
        one(
          Repo.one(
            from b in __MODULE__, where: b.voter == ^voter and b.show_id == ^show_id, limit: 1
          )
        ),
      else: :not_found
  end

  defp one(nil), do: :not_found
  defp one(record), do: hd(present([record]))
  defp valid_id?(id), do: match?({:ok, _}, Ecto.UUID.cast(id))

  defp present(records) do
    ids = Enum.map(records, & &1.id)

    votes =
      Repo.all(from v in VoteRecord, where: v.ballot_id in ^ids, order_by: [v.inserted_at, v.id])

    show_ids = records |> Enum.map(& &1.show_id) |> Enum.uniq()

    shows =
      Repo.all(from s in ShowTable, where: s.id in ^show_ids)
      |> Catalog.present_shows(true)
      |> Map.new(&{&1.id, &1})

    votes = Enum.group_by(votes, & &1.ballot_id)

    Enum.map(records, fn b ->
      show = Map.fetch!(shows, b.show_id)

      projected =
        for v <- Map.get(votes, b.id, []) do
          category = Enum.find(show.categories, &(&1.id == v.category_id))
          contestant = Enum.find(category.contestants, &(&1.id == v.nomination_id))
          %Vote{id: v.id, category: category, contestant: contestant}
        end

      %Ballot{
        id: b.id,
        show_id: b.show_id,
        voter: b.voter,
        ballot_name: b.ballot_name,
        votes:
          Enum.sort_by(projected, fn v ->
            Enum.find_index(show.categories, &(&1.id == v.category.id))
          end)
      }
    end)
  end

  def save(ballots) do
    case Entities.transaction(fn -> Enum.each(ballots, &persist_ballot/1) end) do
      {:ok, _} -> :ok
      {:error, reason} -> raise "Could not save ballot: #{inspect(reason)}"
    end
  end

  defp persist_ballot({id, ballot}) do
    if id != ballot.id, do: Repo.rollback("Ballot ID does not match.")
    record = Repo.get(__MODULE__, id) || %__MODULE__{id: id}

    record
    |> change(Map.take(ballot, [:show_id, :voter, :ballot_name]))
    |> Repo.insert_or_update!()

    Repo.delete_all(from v in VoteRecord, where: v.ballot_id == ^id)
    Enum.each(ballot.votes, &persist_vote(&1, ballot))
  end

  defp persist_vote(vote, ballot) do
    if is_nil(vote.category) or is_nil(vote.contestant),
      do: Repo.rollback("A vote must select an existing nomination.")

    Repo.insert!(%VoteRecord{
      id: vote.id,
      ballot_id: ballot.id,
      show_id: ballot.show_id,
      category_id: vote.category.id,
      nomination_id: vote.contestant.id
    })
  end

  def delete(id) do
    Repo.delete_all(from b in __MODULE__, where: b.id == ^id)
    :ok
  end
end
