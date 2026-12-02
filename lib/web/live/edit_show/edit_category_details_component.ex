defmodule AwardsVoter.Web.EditCategoryDetails do
  @moduledoc false
  use Phoenix.LiveComponent

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Models.Category

  def render(assigns) do
    ~H"""
    <div>{AwardsVoter.Web.AdminView.render_edit_page("edit_category_details.html", assigns)}</div>
    """
  end

  def update(%{show: show, category_name: category_name}, socket) do
    selected_category = Admin.get_category_by_name(show, category_name)

    socket =
      case selected_category do
        nil -> assign(socket, :category_changeset, :new_category)
        _ -> assign(socket, :category_changeset, Category.to_changeset(selected_category))
      end

    {:ok, socket}
  end
end
