defmodule AwardsVoter.Web.AdminContestantDetails do
  @moduledoc false
  use Phoenix.LiveComponent

  def render(assigns) do
    ~H"""
    <div>{AwardsVoter.Web.AdminView.render_view_page("contestant_details.html", assigns)}</div>
    """
  end
end
