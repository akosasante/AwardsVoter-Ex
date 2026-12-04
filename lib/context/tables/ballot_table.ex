defmodule AwardsVoter.Context.Tables.BallotTable do
  @moduledoc """
  Manages persistence of voter ballot data.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias AwardsVoter.Context.Models.Ballot
  alias AwardsVoter.Repo

  @primary_key {:id, :string, autogenerate: false}
  schema "ballots" do
    field :voter, :string
    field :show_id, :string
    embeds_one :data, Ballot, on_replace: :update
  end

  @type ballot_tuple :: {String.t(), Ballot.t()}

  @spec all() :: list(Ballot.t())
  def all, do: Enum.map(Repo.all(__MODULE__), & &1.data)

  @spec all_ballots_for_voter(String.t()) :: list(Ballot.t())
  def all_ballots_for_voter(voter) do
    from(record in __MODULE__, where: record.voter == ^voter)
    |> Repo.all()
    |> Enum.map(& &1.data)
  end

  @spec all_ballots_for_show(String.t()) :: list(Ballot.t())
  def all_ballots_for_show(show) do
    from(record in __MODULE__, where: record.show_id == ^show)
    |> Repo.all()
    |> Enum.map(& &1.data)
  end

  @spec get_by_id(String.t()) :: Ballot.t() | :not_found
  def get_by_id(key) do
    case Repo.get(__MODULE__, key) do
      nil -> :not_found
      record -> record.data
    end
  end

  @spec get_by_voter_and_show(String.t(), String.t()) :: Ballot.t() | :not_found
  def get_by_voter_and_show(voter, show) do
    query =
      from record in __MODULE__,
        where: record.voter == ^voter and record.show_id == ^show,
        limit: 1

    case Repo.one(query) do
      nil -> :not_found
      record -> record.data
    end
  end

  @spec save(nonempty_list(ballot_tuple())) :: :ok
  def save(ballots) do
    Repo.transaction(fn ->
      Enum.each(ballots, fn {id, ballot} ->
        %__MODULE__{id: id, voter: ballot.voter, show_id: ballot.show_id}
        |> change()
        |> put_embed(:data, ballot)
        |> Repo.insert!(
          on_conflict: {:replace, [:data, :voter, :show_id]},
          conflict_target: :id
        )
      end)
    end)
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> raise "Failed to save ballots: #{inspect(reason)}"
    end
  end

  @spec delete(String.t()) :: :ok
  def delete(key) do
    Repo.delete_all(from record in __MODULE__, where: record.id == ^key)
    :ok
  end
end
