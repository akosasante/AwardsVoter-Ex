defmodule AwardsVoter.Web.AdminCategoryDetails do
  @moduledoc false
  use Phoenix.LiveComponent

  def render(%{category: _category} = assigns) do
    ~H"""
    <div>{AwardsVoter.Web.AdminView.render_view_page("category_details.html", assigns)}</div>
    """
  end
end
