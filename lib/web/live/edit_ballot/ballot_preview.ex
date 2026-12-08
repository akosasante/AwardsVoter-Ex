defmodule AwardsVoter.Web.BallotPreview do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Models.{Ballot, Show}
  alias AwardsVoter.Web.BallotEdit

  defdelegate render(assigns), to: BallotEdit
  defdelegate handle_params(params, uri, socket), to: BallotEdit
  defdelegate handle_event(event, params, socket), to: BallotEdit

  def mount(%{"id" => id}, _session, socket) do
    case Admin.get_show_by_id(id) do
      %Show{} = show ->
        {:ok,
         assign(socket,
           show: show,
           original_ballot: %Ballot{show_id: id, votes: []},
           vote_map: %{},
           preview: true,
           preview_summary: false,
           current_category: nil,
           show_modal: false
         )}

      _ ->
        {:ok, socket |> put_flash(:error, "Show not found.") |> redirect(to: "/admin/shows")}
    end
  end
end
