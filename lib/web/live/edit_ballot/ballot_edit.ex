defmodule AwardsVoter.Web.BallotEdit do
  use AwardsVoter.Web, :live_view
  on_mount {AwardsVoter.Web.PublicShowAccess, :ballot_vote}

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Ballots
  alias AwardsVoter.Context.MusicSearch
  alias AwardsVoter.Web.BallotView
  alias AwardsVoter.Web.Router.Helpers, as: Routes

  # users can still enter their votes up to 10 minutes after the starting time of the show

  def render(assigns) do
    BallotView.render("edit_ballot.html", assigns)
  end

  def mount(%{"id" => ballot_id}, _session, socket) do
    socket = assign_new(socket, :original_ballot, fn -> Ballots.get_ballot(ballot_id) end)

    socket =
      assign_new(socket, :vote_map, fn ->
        generate_vote_map(socket.assigns.original_ballot.votes)
      end)

    socket =
      assign_new(socket, :show, fn ->
        Admin.get_show_by_id(socket.assigns.original_ballot.show_id)
      end)

    socket =
      socket
      |> assign(:show_modal, false)
      |> assign(:preview, false)
      |> assign(:preview_summary, false)
      |> assign(:current_category, nil)

    {:ok, socket}
  end

  def handle_params(
        %{"current_category" => current_category_name},
        _uri,
        %{assigns: %{show: show}} = socket
      ) do
    current_category =
      Admin.get_category_by_id(show, current_category_name) || List.first(show.categories)

    socket = assign(socket, :current_category, current_category)
    {:noreply, socket}
  end

  def handle_params(_params, _uri, %{assigns: %{show: show}} = socket) do
    {:noreply, assign(socket, :current_category, List.first(show.categories))}
  end

  def handle_event(
        "update_vote",
        %{"vote" => voted_contestant},
        %{assigns: %{current_category: category, vote_map: vote_map}} = socket
      ) do
    if category && Admin.get_contestant_by_id(category, voted_contestant) do
      {:noreply, assign(socket, :vote_map, Map.put(vote_map, category.id, voted_contestant))}
    else
      {:noreply, put_flash(socket, :error, "Nominee not found.")}
    end
  end

  def handle_event(
        "next_category",
        %{"category" => current_category_name},
        %{assigns: %{show: show}} = socket
      ) do
    index =
      Enum.find_index(show.categories, fn category -> category.id == current_category_name end)

    if index do
      next_category = Enum.at(show.categories, rem(index + 1, length(show.categories)))
      {:noreply, push_patch(socket, to: category_path(socket, next_category.id))}
    else
      {:noreply, put_flash(socket, :error, "Category not found.")}
    end
  end

  def handle_event(
        "prev_category",
        %{"category" => current_category_name},
        %{assigns: %{show: show}} = socket
      ) do
    index =
      Enum.find_index(show.categories, fn category -> category.id == current_category_name end)

    if index do
      next_category = Enum.at(show.categories, rem(index, length(show.categories)) - 1)
      {:noreply, push_patch(socket, to: category_path(socket, next_category.id))}
    else
      {:noreply, put_flash(socket, :error, "Category not found.")}
    end
  end

  def handle_event(
        "reset_vote",
        %{"category" => category_name_to_reset},
        %{assigns: %{vote_map: vote_map, show: show}} = socket
      ) do
    if Admin.get_category_by_id(show, category_name_to_reset) do
      {:noreply, assign(socket, :vote_map, Map.delete(vote_map, category_name_to_reset))}
    else
      {:noreply, put_flash(socket, :error, "Category not found.")}
    end
  end

  def handle_event("submit_ballot", _, %{assigns: %{preview: true}} = socket) do
    {:noreply, assign(socket, :preview_summary, true)}
  end

  def handle_event("resume_preview", _, %{assigns: %{preview: true}} = socket) do
    {:noreply, assign(socket, :preview_summary, false)}
  end

  def handle_event(
        "submit_ballot",
        _,
        %{assigns: %{vote_map: vote_map, original_ballot: original_ballot, show: show}} = socket
      ) do
    result =
      Ballots.with_open_show(show.id, fn current_show ->
        if AwardsVoter.Context.ShowAirtime.voting_open?(current_show) do
          save_votes(vote_map, current_show, original_ballot)
        else
          :airtime_passed
        end
      end)

    case result do
      {:ok, {:saved, updated_ballot}} ->
        AwardsVoter.Web.Endpoint.broadcast_from!(self(), "show:#{show.id}", "ballot_updated", %{
          ballot: updated_ballot
        })

        {:noreply,
         redirect(socket, to: Routes.ballot_path(socket, :get_ballot, original_ballot.id))}

      {:ok, :airtime_passed} ->
        {:noreply,
         socket
         |> put_flash(:error, "The show has already started, no new votes allowed.")
         |> redirect(to: Routes.ballot_path(socket, :get_ballot, original_ballot.id))}

      {:error, :voting_unavailable} ->
        {:noreply, socket |> put_flash(:error, "Voting is unavailable.") |> redirect(to: "/")}

      {:ok, :show_changed} ->
        {:noreply,
         socket
         |> put_flash(:error, "The show changed. Please review your selections again.")
         |> redirect(to: Routes.live_path(socket, AwardsVoter.Web.BallotEdit, original_ballot.id))}
    end
  end

  def handle_event(
        "show_modal",
        %{"show_modal_type" => "wikipedia", "show_modal_content" => value},
        %{assigns: %{current_category: category}} = socket
      ) do
    if category &&
         Enum.any?(
           category.contestants,
           &(BallotView.wikipedia_frame_url(&1) == value)
         ) do
      {:noreply,
       assign(socket, show_modal: true, show_modal_type: "wikipedia", show_modal_content: value)}
    else
      {:noreply, put_flash(socket, :error, "This Wikipedia URL is invalid.")}
    end
  end

  def handle_event(
        "show_modal",
        %{"show_modal_type" => "youtube", "show_modal_content" => value},
        %{assigns: %{current_category: category}} = socket
      ) do
    if category &&
         Enum.any?(category.contestants, fn contestant ->
           BallotView.format_youtube_url(contestant.youtube_url) == value
         end) do
      {:noreply,
       assign(socket, show_modal: true, show_modal_type: "youtube", show_modal_content: value)}
    else
      {:noreply, put_flash(socket, :error, "This YouTube video URL is invalid.")}
    end
  end

  def handle_event(
        "show_modal",
        %{
          "show_modal_type" => "music",
          "show_modal_content" => value,
          "contestant_id" => contestant_id
        },
        %{assigns: %{current_category: category}} = socket
      ) do
    with true <- not is_nil(category),
         contestant when not is_nil(contestant) <-
           Admin.get_contestant_by_id(category, contestant_id),
         {:ok, url} <- MusicSearch.player_url(value),
         ^url <- MusicSearch.player(contestant) do
      {:noreply,
       assign(socket,
         show_modal: true,
         show_modal_type: "music",
         show_modal_content: url,
         show_modal_music_link: BallotView.music_link(contestant)
       )}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "This music player URL is invalid.")}
    end
  end

  def handle_event("show_modal", %{"show_modal_type" => "music"}, socket) do
    {:noreply, put_flash(socket, :error, "This music player URL is invalid.")}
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

  defp save_votes(vote_map, show, ballot) do
    case vote_map_into_votes(vote_map, show) do
      {:ok, votes} ->
        updated_ballot = Map.put(ballot, :votes, votes)
        :ok = Ballots.save_ballot(updated_ballot)
        {:saved, updated_ballot}

      :error ->
        :show_changed
    end
  end

  defp category_path(socket, name) do
    base =
      if socket.assigns.preview do
        "/admin/shows/#{socket.assigns.show.id}/preview"
      else
        Routes.live_path(socket, AwardsVoter.Web.BallotEdit, socket.assigns.original_ballot.id)
      end

    base <> "?" <> URI.encode_query(%{current_category: name})
  end

  defp generate_vote_map(votes) do
    Enum.reduce(votes, %{}, fn vote, vote_map ->
      Map.put(vote_map, vote.category.id, vote.contestant.id)
    end)
  end

  defp vote_map_into_votes(vote_map, show) do
    Enum.reduce_while(vote_map, {:ok, []}, fn {category_name, contestant_name}, {:ok, votes} ->
      with %AwardsVoter.Context.Models.Category{} = category <-
             Admin.get_category_by_id(show, category_name),
           %AwardsVoter.Context.Models.Contestant{} = contestant <-
             Admin.get_contestant_by_id(category, contestant_name) do
        vote = Ballots.create_vote(category, contestant)

        {:cont, {:ok, [vote | votes]}}
      else
        _ -> {:halt, :error}
      end
    end)
  end
end
