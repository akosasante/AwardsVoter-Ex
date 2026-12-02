defmodule AwardsVoter.Web.EditContestantDetails do
  @moduledoc false
  use Phoenix.LiveComponent

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Models.Contestant

  def render(assigns) do
    ~H"""
    <div>{AwardsVoter.Web.AdminView.render_edit_page("edit_contestant_details.html", assigns)}</div>
    """
  end

  def update(
        %{show: show, category_name: category_name, contestant_name: contestant_name},
        socket
      ) do

    socket = case Admin.get_contestant_by_name(show, category_name, contestant_name) do
      nil ->
        if contestant_name == "" do
          assign(socket, :contestant_changeset, :new_contestant)
        else
          assign(socket, :contestant_changeset, nil)
        end
      selected_contestant -> assign(socket, :contestant_changeset, Contestant.to_changeset(selected_contestant))
    end

    {:ok, socket}
  end
end
