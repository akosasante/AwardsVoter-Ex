defmodule AwardsVoter.Web.AdminShowDetails do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth

  alias AwardsVoter.Context.{Admin, Catalog, MusicSearch}
  alias AwardsVoter.Context.Models.Show

  def render(assigns) do
    AwardsVoter.Web.AdminView.render_view_page("show_details.html", assigns)
  end

  def mount(_params, %{"show_id" => show_id}, socket) do
    socket =
      assign_new(socket, :show, fn ->
        case Admin.get_show_by_id(show_id) do
          %Show{} = show -> show
          _ -> nil
        end
      end)
      |> assign_new(:show_modal, fn -> false end)

    {:ok, socket}
  end

  def handle_event(
        "show_modal",
        %{"show_modal_type" => "music", "show_modal_content" => value},
        socket
      ) do
    case MusicSearch.player_url(value) do
      {:ok, url} ->
        {:noreply,
         assign(socket, show_modal: true, show_modal_type: "music", show_modal_content: url)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "This music player URL is invalid.")}
    end
  end

  def handle_event(
        "show_modal",
        %{"show_modal_type" => type, "show_modal_content" => value},
        socket
      ) do
    socket =
      socket
      |> assign(:show_modal, true)
      |> assign(:show_modal_type, type)
      |> assign(:show_modal_content, value)

    {:noreply, socket}
  end

  def handle_event("close_modal", _params, socket) do
    socket = assign(socket, :show_modal, false)
    {:noreply, socket}
  end

  def handle_event(
        "set_as_winner",
        %{"category_id" => category_id, "nomination_id" => nomination_id},
        %{assigns: %{show: show}} = socket
      ) do
    case Catalog.set_winner(show.id, category_id, nomination_id) do
      {:ok, updated} ->
        AwardsVoter.Web.Endpoint.broadcast_from!(self(), "show:#{show.id}", "winner_updated", %{
          category: category_id,
          contestant: nomination_id
        })

        {:noreply, assign(socket, :show, updated)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, reason)}
    end
  end
end
