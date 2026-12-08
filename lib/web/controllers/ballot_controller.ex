defmodule AwardsVoter.Web.BallotController do
  use AwardsVoter.Web, :controller

  alias AwardsVoter.Context.Ballots
  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Models.Show

  # users can still enter their votes up to 10 minutes after the starting time of the show
  @buffer_airdate_duration 60 * 10

  def home(conn, _params) do
    shows = Enum.filter(Admin.get_all_shows(), & &1.published?)
    render(conn, :home_page, shows: shows)
  end

  def get_ballot(conn, %{"id" => id} = params) do
    read_only? = Map.get(params, "read_only") == "true"
    with %AwardsVoter.Context.Models.Ballot{} = ballot <- Ballots.get_ballot(id),
         %Show{published?: true} = show <- Admin.get_show_by_id(ballot.show_id) do
      render(conn, :get_ballot,
        ballot: ballot,
        show: show,
        can_vote?: !read_only? and show.voting_enabled? and airtime_is_valid(show)
      )
    else
      _ ->
        conn
        |> put_flash(:error, "Ballot not found or unavailable.")
        |> redirect(to: "/")
    end
  end

  defp airtime_is_valid(%Show{air_datetime: nil}), do: true

  defp airtime_is_valid(%Show{air_datetime: air_datetime}) do
    {:ok, datetime, _utc_offset} = DateTime.from_iso8601(air_datetime <> ":00Z")
    {:ok, datetime_est} = DateTime.from_naive(datetime, "America/Toronto", Tz.TimeZoneDatabase)
    {:ok, now} = DateTime.now("America/Toronto", Tz.TimeZoneDatabase)
    DateTime.diff(now, datetime_est) <= @buffer_airdate_duration
  end
end
