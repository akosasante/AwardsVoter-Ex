defmodule AwardsVoter.Context.ShowAirtimeTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.{Models.Show, ShowAirtime}

  test "voting uses the stored UTC instant and includes the ten minute buffer" do
    show = %Show{air_datetime: "2027-01-16T01:00"}
    assert ShowAirtime.voting_open?(show, ~U[2027-01-16 01:10:00Z])
    refute ShowAirtime.voting_open?(show, ~U[2027-01-16 01:10:01Z])
  end

  test "a missing air time has no automatic deadline" do
    assert ShowAirtime.voting_open?(%Show{air_datetime: nil}, ~U[2027-01-16 01:10:01Z])
  end

  test "malformed air times are rejected before saving" do
    assert {:errors, changeset} = Show.create(%{"name" => "Show", "air_datetime" => "invalid"})
    assert changeset.errors[:air_datetime]
  end
end
