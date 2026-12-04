defmodule AwardsVoter.Web.BallotController do
  use AwardsVoter.Web, :controller

  alias AwardsVoter.Context.Ballots
  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Models.Show

  # users can still enter their votes up to 10 minutes after the starting time of the show
  @buffer_airdate_duration 60 * 10

  def home(conn, _params) do
    shows = Enum.reject(Admin.get_all_shows(), fn show -> !show.voting_enabled? end)
    render(conn, :home_page, shows: shows)
  end

  def get_ballot(conn, %{"id" => id} = params) do
    read_only? = Map.get(params, "read_only") == "true"
    ballot = Ballots.get_ballot(id)
    show = Admin.get_show_by_id(ballot.show_id)
    within_airtime = airtime_is_valid(show)

    render(conn, :get_ballot,
      ballot: ballot,
      show: show,
      can_vote?: !read_only? and within_airtime
    )
  end

  defp airtime_is_valid(%Show{air_datetime: nil}), do: true

  defp airtime_is_valid(%Show{air_datetime: air_datetime}) do
    {:ok, datetime, _utc_offset} = DateTime.from_iso8601(air_datetime <> ":00Z")
    {:ok, datetime_est} = DateTime.from_naive(datetime, "America/Toronto", Tz.TimeZoneDatabase)
    {:ok, now} = DateTime.now("America/Toronto", Tz.TimeZoneDatabase)
    DateTime.diff(now, datetime_est) <= @buffer_airdate_duration
  end
end
