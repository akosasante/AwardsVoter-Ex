defmodule AwardsVoter.Web.BallotController do
  use AwardsVoter.Web, :controller

  alias AwardsVoter.Context.Ballots
  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.ShowAirtime
  alias AwardsVoter.Context.Models.Show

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
        can_vote?: !read_only? and show.voting_enabled? and ShowAirtime.voting_open?(show)
      )
    else
      _ ->
        conn
        |> put_flash(:error, "Ballot not found or unavailable.")
        |> redirect(to: "/")
    end
  end
end
