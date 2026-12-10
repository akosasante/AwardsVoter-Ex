defmodule AwardsVoter.Context.LegacyDataTest do
  use AwardsVoter.DataCase, async: false
  alias AwardsVoter.Context.LegacyData
  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.Tables.{ShowTable, BallotTable}
  alias AwardsVoter.Repo

  test "one-time import preserves saved details, order, winners, ballot IDs and vote references" do
    nominee = build(:contestant)
    category = %{build(:category) | contestants: [nominee], winner: nominee}
    show = build(:show, categories: [category])
    vote = build(:vote, category: category, contestant: nominee)
    ballot = build(:ballot, show_id: show.id, votes: [vote])

    ballot_data =
      ballot
      |> Map.from_struct()
      |> Map.put(:votes, [
        %{
          id: vote.id,
          category: AwardsVoter.Context.Models.Category.to_map(category),
          contestant: Map.from_struct(nominee)
        }
      ])

    Repo.query!("INSERT INTO legacy_shows (id, data) VALUES ($1, $2)", [
      show.id,
      Show.to_map(show)
    ])

    Repo.query!("INSERT INTO legacy_ballots (id, voter, show_id, data) VALUES ($1, $2, $3, $4)", [
      ballot.id,
      ballot.voter,
      show.id,
      ballot_data
    ])

    assert %{shows: 1, ballots: 1, votes: 1, invalid_votes: 0} = LegacyData.report()
    assert {:ok, _} = LegacyData.import()
    assert %{shows_checked: 1, ballots_checked: 1} = LegacyData.verify!()
    assert ShowTable.get(show.id) == show
    assert BallotTable.get_by_id(ballot.id).id == ballot.id
    assert hd(BallotTable.get_by_id(ballot.id).votes).contestant.id == nominee.id
    assert {:error, _} = LegacyData.import()
  end
end
