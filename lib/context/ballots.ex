defmodule AwardsVoter.Context.Ballots do
  @moduledoc """
  Entrypoint for methods to manage voter ballots
  """

  alias AwardsVoter.Context.Models.Vote
  alias AwardsVoter.Context.Models.Ballot
  alias AwardsVoter.Context.Tables.BallotTable
  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.Models.{Category, Contestant}
  alias AwardsVoter.Repo

  defdelegate vote_changeset(vote), to: Vote, as: :to_changeset
  defdelegate ballot_changeset(ballot), to: Ballot, as: :to_changeset

  def create_vote(%Category{} = category, %Contestant{} = contestant),
    do: %Vote{id: Ecto.UUID.generate(), category: category, contestant: contestant}

  def new_ballot(), do: Ballot.to_changeset()

  def get_ballot(id) do
    BallotTable.get_by_id(id)
  end

  def create_ballot(ballot_map) do
    with {:ok, ballot} <- Ballot.create(ballot_map),
         ballot <- Ballot.add_id(ballot),
         :ok <- BallotTable.save([{ballot.id, ballot}]) do
      ballot
    end
  end

  def save_ballot(%Ballot{} = existing_ballot) do
    BallotTable.save([{existing_ballot.id, existing_ballot}])
  end

  def with_open_show(show_id, callback) do
    Repo.transaction(fn ->
      case ShowTable.lock(show_id) do
        %Show{published?: true, voting_enabled?: true} = show ->
          callback.(show)

        _ ->
          Repo.rollback(:voting_unavailable)
      end
    end)
  end

  def find_ballot_by_voter_and_show(voter_name, show_id) do
    case BallotTable.get_by_voter_and_show(voter_name, show_id) do
      %Ballot{} = ballot -> ballot
      _ -> nil
    end
  end

  def fetch_ballots_for_show(show_id) do
    BallotTable.all_ballots_for_show(show_id)
  end

  def count_correct_votes(%Ballot{votes: votes}) do
    Enum.count(votes, fn %Vote{} = vote -> Vote.winning_vote?(vote) end)
  end
end
