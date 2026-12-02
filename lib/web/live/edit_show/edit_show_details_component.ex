defmodule AwardsVoter.Web.EditShowDetails do
  @moduledoc false
  use Phoenix.LiveComponent

  alias AwardsVoter.Context.Models.Show

  def render(assigns) do
    ~H"""
    <div>{AwardsVoter.Web.AdminView.render_edit_page("edit_show_details.html", assigns)}</div>
    """
  end

  def update(%{show: show}, socket) do
    socket = assign(socket, :show_changeset, Show.to_changeset(show))
    {:ok, socket}
  end
end
