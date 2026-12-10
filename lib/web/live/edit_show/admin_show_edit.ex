defmodule AwardsVoter.Web.AdminShowEdit do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth

  alias AwardsVoter.Context.{Admin, MusicSearch}
  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Web.Router.Helpers, as: Routes

  def render(assigns) do
    AwardsVoter.Web.AdminView.render_edit_page("show_edit.html", assigns)
  end

  def mount(%{"id" => show_id}, _session, socket) do
    %Show{} = show = Admin.get_show_by_id(show_id)

    socket =
      socket
      |> assign_new(:original_show, fn -> show end)
      |> assign_new(:updated_show, fn -> show end)
      |> assign_new(:show_category, fn -> false end)
      |> assign_new(:selected_category_name, fn -> nil end)
      |> assign_new(:show_contestant, fn -> false end)
      |> assign_new(:selected_contestant_name, fn -> nil end)

    {:ok, socket}
  end

  def handle_event(
        "save_show_details",
        %{"show" => show},
        %{assigns: %{updated_show: updated_show}} = socket
      ) do
    case Show.update(updated_show, show) do
      {:ok, new_show} ->
        {:noreply, assign(socket, :updated_show, new_show)}

      {:errors, _changeset} ->
        {:noreply, put_flash(socket, :error, "Show details are invalid; nothing was applied.")}
    end
  end

  def handle_event(
        "save_category_details",
        %{"category" => updated_category_map},
        %{assigns: %{selected_category_name: selected_category_name, updated_show: updated_show}} =
          socket
      ) do
    original_category = Admin.get_category_by_name(updated_show, selected_category_name)
    new_show = Admin.update_show_category(updated_show, original_category, updated_category_map)

    socket =
      socket
      |> assign(:updated_show, new_show)
      |> assign(:selected_category_name, updated_category_map["name"])

    {:noreply, socket}
  end

  def handle_event(
        "save_category_details",
        %{"new_category" => new_category_map},
        %{assigns: %{updated_show: updated_show}} =
          socket
      ) do
    new_show = Admin.add_show_category(updated_show, new_category_map)

    socket =
      socket
      |> assign(:updated_show, new_show)
      |> assign(:selected_category_name, new_category_map["name"])

    {:noreply, socket}
  end

  def handle_event(
        "save_contestant_details",
        %{"contestant" => updated_contestant_map},
        %{
          assigns: %{
            selected_contestant_name: selected_contestant_name,
            selected_category_name: selected_category_name,
            updated_show: updated_show
          }
        } = socket
      ) do
    original_contestant =
      Admin.get_contestant_by_name(updated_show, selected_category_name, selected_contestant_name)

    case validate_nominee_urls(updated_contestant_map) do
      {:ok, attrs} ->
        new_show =
          Admin.update_show_contestant(
            updated_show,
            selected_category_name,
            original_contestant,
            attrs
          )

        {:noreply,
         socket
         |> clear_flash(:error)
         |> assign(:updated_show, new_show)
         |> assign(:selected_contestant_name, attrs["name"])}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event(
        "save_contestant_details",
        %{"new_contestant" => new_contestant_map},
        %{assigns: %{updated_show: updated_show, selected_category_name: selected_category_name}} =
          socket
      ) do
    case validate_nominee_urls(new_contestant_map) do
      {:ok, attrs} ->
        show = Admin.add_show_contestant(updated_show, selected_category_name, attrs)

        {:noreply,
         socket
         |> clear_flash(:error)
         |> assign(:updated_show, show)
         |> assign(:selected_contestant_name, attrs["name"])}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("show_category", %{"category" => category_name}, socket) do
    socket =
      if socket.assigns.show_category and socket.assigns.selected_category_name == category_name do
        socket
        |> assign(:selected_category_name, nil)
        |> assign(:show_category, false)
      else
        socket
        |> assign(:selected_category_name, category_name)
        |> assign(:show_category, true)
      end
      |> assign(:selected_contestant_name, nil)
      |> assign(:show_contestant, false)

    {:noreply, socket}
  end

  def handle_event("show_contestant", %{"contestant" => contestant_name}, socket) do
    socket =
      if socket.assigns.show_contestant and
           socket.assigns.selected_contestant_name == contestant_name do
        socket
        |> assign(:contestant_changeset, nil)
        |> assign(:show_contestant, false)
      else
        socket
        |> assign(:selected_contestant_name, contestant_name)
        |> assign(:show_contestant, true)
      end

    {:noreply, socket}
  end

  def handle_event("discard_contestant", _params, socket) do
    {:noreply, assign(socket, selected_contestant_name: nil, show_contestant: false)}
  end

  def handle_event(
        "remove_sourced_achievement",
        %{"source_id" => source_id},
        %{
          assigns: %{
            updated_show: show,
            selected_category_name: category_name,
            selected_contestant_name: contestant_name
          }
        } = socket
      ) do
    category = Admin.get_category_by_name(show, category_name)
    contestant = if category, do: Admin.get_contestant_by_name(category, contestant_name)

    if contestant &&
         Enum.any?(contestant.sourced_achievements || [], &(&1["source_id"] == source_id)) do
      facts = Enum.reject(contestant.sourced_achievements, &(&1["source_id"] == source_id))

      updated =
        Admin.update_show_contestant(show, category_name, contestant, %{
          "sourced_achievements" => facts
        })

      {:noreply, assign(socket, :updated_show, updated)}
    else
      {:noreply, put_flash(socket, :error, "Sourced achievement not found.")}
    end
  end

  def handle_event("discard_category", _params, socket) do
    {:noreply,
     assign(socket,
       selected_category_name: nil,
       show_category: false,
       selected_contestant_name: nil,
       show_contestant: false
     )}
  end

  def handle_event(
        "delete_category",
        %{"category" => category_name},
        %{assigns: %{updated_show: show}} = socket
      ) do
    new_show = Admin.remove_category_from_show(show, category_name)

    socket =
      if socket.assigns.show_category and socket.assigns.selected_category_name == category_name do
        socket
        |> assign(:selected_category_name, nil)
        |> assign(:show_category, false)
      else
        socket
      end
      |> assign(:updated_show, new_show)

    {:noreply, socket}
  end

  def handle_event(
        "delete_contestant",
        %{"contestant" => contestant_name},
        %{assigns: %{updated_show: show, selected_category_name: selected_category_name}} = socket
      ) do
    new_show = Admin.remove_contestant_from_show(show, selected_category_name, contestant_name)

    socket =
      if socket.assigns.show_contestant and
           socket.assigns.selected_contestant_name == contestant_name do
        socket
        |> assign(:selected_contestant_name, nil)
        |> assign(:show_contestant, false)
      else
        socket
      end
      |> assign(:updated_show, new_show)

    {:noreply, socket}
  end

  def handle_event("submit_save", _params, %{assigns: %{updated_show: show}} = socket) do
    case Admin.save_show(socket.assigns.original_show, show) do
      :ok -> {:noreply, redirect(socket, to: Routes.admin_path(socket, :get_show, show))}
      {:error, error} -> {:noreply, put_flash(socket, :error, error)}
    end
  end

  def handle_event("show_add_category", _params, socket) do
    socket =
      socket
      |> assign(:selected_category_name, "")
      |> assign(:show_category, true)
      |> assign(:selected_contestant_name, nil)
      |> assign(:show_contestant, false)

    {:noreply, socket}
  end

  def handle_event("show_add_contestant", _params, socket) do
    socket =
      socket
      |> assign(:selected_contestant_name, "")
      |> assign(:show_contestant, true)

    {:noreply, socket}
  end

  defp validate_nominee_urls(attrs) do
    with {:ok, attrs} <- validate_player(attrs) do
      validate_metacritic(attrs)
    end
  end

  defp validate_metacritic(%{"metacritic_url" => url} = attrs) when is_binary(url) do
    url = String.trim(url)

    if url == "" or AwardsVoter.Context.Models.Contestant.metacritic_url(url) do
      {:ok, Map.put(attrs, "metacritic_url", url)}
    else
      {:error, "Enter a valid Metacritic HTTPS URL."}
    end
  end

  defp validate_metacritic(%{"metacritic_url" => _}),
    do: {:error, "Enter a valid Metacritic HTTPS URL."}

  defp validate_metacritic(attrs), do: {:ok, attrs}

  defp validate_player(%{"embed_url" => url} = attrs) when is_binary(url) do
    if String.trim(url) == "" or match?({:ok, _}, MusicSearch.player_url(String.trim(url))) do
      {:ok, attrs |> Map.put("embed_url", String.trim(url)) |> Map.put("spotify_url", nil)}
    else
      {:error, "Enter a valid Apple Music song or album URL, or Spotify player URL."}
    end
  end

  defp validate_player(%{"embed_url" => _}),
    do: {:error, "Enter a valid Apple Music song or album URL, or Spotify player URL."}

  defp validate_player(attrs), do: {:ok, attrs}
end
