defmodule AwardsVoter.Context.ShowAirtime do
  @moduledoc "UTC show air times and the voting deadline."

  alias AwardsVoter.Context.Models.Show

  def voting_open?(show, now \\ DateTime.utc_now())
  def voting_open?(%Show{air_datetime: nil}, _now), do: true

  def voting_open?(%Show{air_datetime: value}, now) do
    {:ok, datetime, 0} = DateTime.from_iso8601(value <> ":00Z")
    DateTime.diff(now, datetime, :second) <= 600
  end
end
