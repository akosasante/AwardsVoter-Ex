defmodule AwardsVoter.Web.AdminShowEnrichment do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth

  alias AwardsVoter.Context.{Admin, MusicSearch, NominationImport, ShowEnrichment}
  alias AwardsVoter.Context.Models.Show

  def mount(%{"id" => id} = params, _session, socket) do
    case Admin.get_show_by_id(id) do
      %Show{} = show ->
        sources =
          NominationImport.sources()
          |> Map.merge(ShowEnrichment.trailer_sources())
          |> Map.merge(ShowEnrichment.achievement_sources())

        {:ok,
         assign(socket,
           show: show,
           sources: sources,
           source_key: matching_source(sources, show.name),
           scope: scope(params),
           search_saved_trailers: false,
           refresh_achievements: false,
           preview: nil,
           review_selections: nil,
           review_descriptions: %{},
           progress: nil,
           loading: false,
           error: nil
         )}

      _ ->
        {:ok, socket |> put_flash(:error, "Show not found.") |> redirect(to: "/admin/shows")}
    end
  end

  defp matching_source(sources, name) do
    Enum.find_value(sources, "", fn {key, source} ->
      if source.name == name, do: key
    end)
  end

  def render(assigns) do
    ~H"""
    <section id="enrichment-page" phx-hook="EnrichmentFetchGuard" data-fetching={to_string(@loading)} class="py-4 px-4 sm:px-10 max-w-4xl mx-auto text-left" style="overflow-wrap: anywhere;">
      <a href={"/admin/shows/#{@show.id}"} data-confirm={if @preview && !@loading, do: "Leave without saving the review?"} class="text-blue-700 border-b border-blue-700 font-semibold">Back to show</a>
      <a href={"/admin/shows/#{@show.id}/details/automatic"} class="ml-3 text-blue-700 underline">Find missing details automatically</a>
      <h1 class="text-2xl font-bold mt-4 mb-3">Fetch details: {@show.name}</h1>
      <p class="mb-4">Review suggestions before saving. Existing values are not replaced unless you select a replacement.</p>
      <form id="details-fetch" phx-submit="fetch" phx-change="change_fetch_options" class="bg-white border border-gray-300 rounded-lg p-4">
        <label for="enrichment-source" class="block font-semibold mb-1">Nomination source</label>
        <select id="enrichment-source" name="source" required class="w-full rounded">
          <option value="">Choose a source</option>
          <%= for {key, source} <- Enum.sort_by(@sources, fn {_, source} -> source.name end) do %>
            <option value={key} selected={key == @source_key}>{source.name}</option>
          <% end %>
        </select>
        <label for="enrichment-scope" class="block font-semibold mt-4 mb-1">Fetch scope</label>
        <select id="enrichment-scope" name="scope" class="w-full rounded">
          <option value="show" selected={@scope == :show}>Entire show</option>
          <%= for category <- @show.categories do %>
            <option value={"category:#{category.id}"} selected={@scope == {:category, category.id}}>{category.name}</option>
            <%= for contestant <- category.contestants do %>
              <option value={"contestant:#{category.id}:#{contestant.id}"} selected={@scope == {:contestant, category.id, contestant.id}}>
                {category.name} — {contestant.name}
              </option>
            <% end %>
          <% end %>
        </select>
        <%= if @source_key in ["movie-trailers", "game-trailers"] do %>
          <label class="block mt-4"><input type="checkbox" name="search_saved_trailers" value="1" checked={@search_saved_trailers} /> Also search YouTube when a matching nominee already has a saved video</label>
        <% end %>
        <%= if @source_key in ["wikidata-awards", "igdb-games", "tmdb-movie", "tmdb-tv"] do %>
          <label class="block mt-4"><input type="checkbox" name="refresh_achievements" value="1" checked={@refresh_achievements} /> Fetch fresh suggestions instead of relying on cached or previously approved details</label>
        <% end %>
        <button type="submit" disabled={@loading} data-confirm={if @preview, do: "Fetch again and discard this review?"} class="bg-yellow-500 rounded px-4 py-2 font-bold mt-4">Fetch details</button>
      </form>
      <%= if @loading && !@preview do %>
        <p role="status" class="mt-4">Fetching details<%= if match?({:category, _, _}, @progress), do: " (category #{elem(@progress, 1)} of #{elem(@progress, 2)})" %>… Keep this page open until the fetch finishes.</p>
      <% end %>
      <%= if @error do %><p role="alert" class="mt-4 text-red-700 font-semibold">{@error}</p><% end %>
      <%= if @preview do %>
        <div class="mt-6">
          <h2 class="text-xl font-bold">Review suggestions</h2>
          <%= if Map.get(@preview.source, :type) == :achievement do %>
            <p>Provider results may be incomplete or incorrect. Check that each linked candidate is the correct nominee and explicitly select each fact to save.</p>
            <p class="mt-2">Up to 10 new nominee lookups per fetch; cached results and previously approved details for a matching nominee can be reviewed without another lookup. Successful results are cached for up to 24 hours or until restart. <%= case @preview.source.provider do %><% :wikidata -> %>Wikidata requires a saved English Wikipedia link.<% :igdb -> %>IGDB returns up to five candidates per nominee.<% _ -> %>TMDB returns up to three candidates per nominee.<% end %></p>
            <p class="mt-2" role="status">This fetch: {@preview.achievement_state.saved_hits} nominees with previously approved details, {@preview.achievement_state.cache_hits} cache hits, {@preview.achievement_state.requests} new lookups.</p>
            <%= if @preview.source.provider == :tmdb_movie do %>
              <p class="mt-2">When a TMDB candidate lacks revenue, the saved English Wikipedia article is checked as a fallback. Verify the article matches the film. Metacritic is not an automatic box-office source; <a href="https://www.metacritic.com/" target="_blank" rel="noopener noreferrer" class="text-blue-700 underline">open Metacritic</a> to check it manually.</p>
            <% end %>
          <% else %>
          <%= if Map.get(@preview.source, :type) == :trailer do %>
            <p>Source: YouTube. Search results may not be official trailers or match the nominee; review each video before selecting it.</p>
            <p class="mt-2">Videos saved for an exact matching nominee in another category are offered for review without a new search. Up to 10 new YouTube searches per fetch; successful searches are cached for up to 24 hours or until the server restarts.</p>
            <p class="mt-2" role="status">This fetch: {@preview.trailer_state.saved_hits} nominees with saved videos, {@preview.trailer_state.cache_hits} cache hits, {@preview.trailer_state.requests} new YouTube searches.</p>
            <%= if @preview.trailer_state.skipped > 0 do %>
              <p role="status" class="mt-2">{@preview.trailer_state.skipped} searches skipped. Fetch again or choose a smaller scope to continue; fetching again discards this review.</p>
            <% end %>
          <% else %>
          <p>Source: <a href={@preview.source.url} target="_blank" rel="noopener noreferrer" class="text-blue-700 border-b border-blue-700">Wikipedia</a>. Apple results are candidates; verify the title, artist and album before selecting.</p>
          <p class="mt-2">This app performs up to 10 new Apple searches per fetch or retry. Successful searches, including empty results, are cached for up to 24 hours or until the server restarts. Music artwork and AI summaries are not fetched here.</p>
          <p class="mt-2" role="status">Latest fetch or retry: {@preview.music_state.cache_hits} cache hits, {@preview.music_state.requests} new Apple searches. Wikipedia is fetched again each time you fetch details.</p>
          <%= if @preview.music_state.provider_message do %>
            <p role="alert" class="mt-2 text-red-700">{@preview.music_state.provider_message}</p>
          <% end %>
          <% end %>
          <% end %>
        </div>
        <form id="details-review" phx-submit="save" phx-hook="CategorySearch" class="mt-4">
          <fieldset disabled={@loading}>
          <label for="review-category-search" class="block font-semibold mb-1">Search categories</label>
          <input id="review-category-search" type="search" data-category-search class="w-full rounded mb-4" placeholder="Search category names" />
          <%= for result <- @preview.categories do %>
            <details id={"review-category-#{result.category.id}"} data-category-name={result.category.name} class="bg-white border border-gray-300 rounded-lg mb-3" open={length(@preview.categories) == 1}>
              <summary class="cursor-pointer font-bold text-lg p-4">{result.category.name}</summary>
              <div class="border-t border-gray-200 p-4">
                <%= if Map.get(@preview.source, :type) not in [:trailer, :achievement] do %>
                <%= if result.source_missing do %><p class="text-red-700">This category was not uniquely matched on the source page.</p><% end %>
                <h3 class="font-bold mt-3">Category description</h3>
                <p class="text-sm">Current: {display(result.category.description)}</p>
                <%= if result.descriptions == [] do %>
                  <p class="text-sm">No matching previous description found.</p>
                <% else %>
                  <%= for {description, index} <- Enum.with_index(result.descriptions) do %>
                    <div class="border border-gray-200 rounded p-3 mt-2">
                      <label class="font-semibold">
                        <input type="radio" name={"selection[category:#{result.category.id}:description]"} value={index} checked={selected?(@review_selections, "category:#{result.category.id}:description", to_string(index), blank?(result.category.description) and length(result.descriptions) == 1)} />
                        Use description from {description.source}
                      </label>
                      <textarea name={"descriptions[#{result.category.id}:#{index}]"} rows="3" maxlength="2000" class="w-full rounded mt-2">{Map.get(@review_descriptions, "#{result.category.id}:#{index}", description.value)}</textarea>
                    </div>
                  <% end %>
                  <label class="block mt-2"><input type="radio" name={"selection[category:#{result.category.id}:description]"} value="" checked={selected?(@review_selections, "category:#{result.category.id}:description", "", not (blank?(result.category.description) and length(result.descriptions) == 1))} /> Keep current description</label>
                <% end %>
                <% end %>
                <%= for nominee <- result.contestants do %>
                  <div id={"review-nominee-#{result.category.id}-#{nominee.contestant.id}"} class="border-t border-gray-200 mt-4 pt-4">
                    <h3 class="font-bold">{nominee.contestant.name}</h3>
                    <%= if nominee.error do %><p class="text-red-700 text-sm">{nominee.error}</p><% end %>
                    <%= if Map.get(@preview.source, :type) == :achievement do %>
                      <%= if nominee.achievement do %>
                        <%= for candidate <- nominee.achievement do %>
                          <p class="text-sm mt-2">Candidate: <a href={candidate.url} target="_blank" rel="noopener noreferrer" class="text-blue-700 underline">{candidate.name}</a><%= if candidate.description, do: " — #{candidate.description}" %></p>
                          <%= if candidate.note && candidate.note != "" do %><p role="status">{candidate.note}</p><% end %>
                          <%= if candidate.facts == [] do %><p>No supported facts found for this candidate.</p><% end %>
                        <% end %>
                        <p class="text-sm mt-3">Current image: {display(nominee.contestant.image_url)}</p>
                        <%= for {candidate, index} <- Enum.with_index(nominee.achievement) do %>
                          <%= if Map.get(candidate, :image_url) do %>
                            <label class="flex items-center gap-3 mt-2">
                              <input type="radio" name={"selection[contestant:#{nominee.contestant.id}:image]"} value={index} checked={selected?(@review_selections, "contestant:#{nominee.contestant.id}:image", to_string(index), false)} />
                              <img src={Map.get(candidate, :image_url)} alt={"#{candidate.name} cover or poster"} loading="lazy" class="h-24 w-16 object-contain border border-gray-200 bg-white" />
                              <span>Use this <%= if String.contains?(candidate.url, "/games/"), do: "game cover", else: "movie or series poster" %>: {candidate.name}
                                <a href={candidate.url} target="_blank" rel="noopener noreferrer" class="text-blue-700 underline">Open source</a>
                              </span>
                            </label>
                          <% end %>
                        <% end %>
                        <%= if Enum.any?(nominee.achievement, &is_binary(Map.get(&1, :image_url))) do %>
                          <label class="block mt-2"><input type="radio" name={"selection[contestant:#{nominee.contestant.id}:image]"} value="" checked={selected?(@review_selections, "contestant:#{nominee.contestant.id}:image", "", true)} /> Keep current image</label>
                        <% end %>
                        <%= for {{candidate, fact}, index} <- Enum.with_index(Enum.flat_map(nominee.achievement, fn candidate -> Enum.map(candidate.facts, &{candidate, &1}) end)) do %>
                          <label class="block mt-2">
                            <input type="checkbox" name={"selection[contestant:#{nominee.contestant.id}:achievement:#{index}]"} value="1" />
                            {candidate.name} — {fact["metric"]}: {fact["value"]}
                          </label>
                        <% end %>
                      <% end %>
                    <% else %>
                    <%= if Map.get(@preview.source, :type) == :trailer do %>
                      <p class="text-sm mt-3">Current YouTube URL: {display(nominee.contestant.youtube_url)}</p>
                      <%= for {candidate, index} <- Enum.with_index(nominee.trailers) do %>
                        <label class="block mt-2">
                          <input type="radio" name={"selection[contestant:#{nominee.contestant.id}:youtube_url]"} value={index} checked={selected_music?(@review_selections, "contestant:#{nominee.contestant.id}:youtube_url", to_string(index), false)} />
                          {candidate.title} — {candidate.channel}
                          <a href={candidate.url} target="_blank" rel="noopener noreferrer" class="text-blue-700 border-b border-blue-700">Open YouTube</a>
                        </label>
                      <% end %>
                      <%= if nominee.trailers == [] and is_nil(nominee.error) do %><p class="text-sm">No embeddable YouTube videos found.</p><% end %>
                      <%= if nominee.trailers != [] do %>
                        <label class="block mt-2"><input type="radio" name={"selection[contestant:#{nominee.contestant.id}:youtube_url]"} value="" checked={selected_music?(@review_selections, "contestant:#{nominee.contestant.id}:youtube_url", "", true)} /> Keep current YouTube URL</label>
                      <% end %>
                    <% else %>
                    <p class="text-sm mt-2">Current Wikipedia: {display(nominee.contestant.wiki_url)}</p>
                    <%= if nominee.wiki_url do %>
                      <label class="block mt-1">
                        <input type="checkbox" name={"selection[contestant:#{nominee.contestant.id}:wiki_url]"} value="0" checked={selected?(@review_selections, "contestant:#{nominee.contestant.id}:wiki_url", "0", blank?(nominee.contestant.wiki_url))} />
                        Use <a href={nominee.wiki_url} target="_blank" rel="noopener noreferrer" class="text-blue-700 border-b border-blue-700">Wikipedia link</a>
                      </label>
                    <% else %>
                      <p class="text-sm">No unambiguous Wikipedia link found.</p>
                    <% end %>
                    <p class="text-sm mt-3">Current music link: {display(nominee.contestant.music_url)}</p>
                    <%= if nominee.music_note do %><p class="text-sm">{nominee.music_note}</p><% end %>
                    <%= for {candidate, index} <- Enum.with_index(nominee.music) do %>
                      <label class="block mt-2">
                        <input type="radio" name={"selection[contestant:#{nominee.contestant.id}:music_url]"} value={index} checked={selected_music?(@review_selections, "contestant:#{nominee.contestant.id}:music_url", to_string(index), false)} />
                        <%= if Map.get(candidate, :kind) == :artist do %>
                          Artist: {candidate.artist}
                        <% else %>
                          {candidate.title} — {candidate.artist}<%= if candidate.album, do: " (#{candidate.album})" %>
                        <% end %>
                        <a href={candidate.url} target="_blank" rel="noopener noreferrer" class="text-blue-700 border-b border-blue-700">Open Apple Music</a>
                      </label>
                    <% end %>
                    <%= if nominee.music != [] do %>
                      <label class="block mt-2"><input type="radio" name={"selection[contestant:#{nominee.contestant.id}:music_url]"} value="" checked={selected_music?(@review_selections, "contestant:#{nominee.contestant.id}:music_url", "", true)} /> Keep current music link</label>
                    <% end %>
                    <p class="text-sm mt-3">Current music player: {display(MusicSearch.player_source(nominee.contestant))}</p>
                    <%= for {candidate, index} <- Enum.with_index(nominee.music), match?({:ok, _}, MusicSearch.player_url(candidate.url)) do %>
                      <label class="block mt-2">
                        <input type="radio" name={"selection[contestant:#{nominee.contestant.id}:embed_url]"} value={index} checked={selected_music?(@review_selections, "contestant:#{nominee.contestant.id}:embed_url", to_string(index), false)} />
                        Use Apple player: {candidate.title} — {candidate.artist}<%= if candidate.album, do: " (#{candidate.album})" %>
                      </label>
                    <% end %>
                    <%= if Enum.any?(nominee.music, &match?({:ok, _}, MusicSearch.player_url(&1.url))) do %>
                      <label class="block mt-2"><input type="radio" name={"selection[contestant:#{nominee.contestant.id}:embed_url]"} value="" checked={selected_music?(@review_selections, "contestant:#{nominee.contestant.id}:embed_url", "", true)} /> Keep current music player</label>
                    <% end %>
                    <% end %>
                    <% end %>
                  </div>
                <% end %>
              </div>
            </details>
          <% end %>
          <div class="flex flex-wrap gap-3">
            <button type="submit" class="bg-yellow-500 rounded px-4 py-2 font-bold">Save approved changes</button>
            <%= if ShowEnrichment.skipped_count(@preview) > 0 do %>
              <button type="submit" name="action" value="retry_skipped" disabled={@loading} phx-disable-with="Starting retry…" class={["border border-gray-500 rounded px-4 py-2 font-semibold", @loading && "opacity-50 cursor-not-allowed"]}>Retry skipped Apple searches ({ShowEnrichment.skipped_count(@preview)})</button>
            <% end %>
          </div>
          </fieldset>
          <%= if @loading do %>
            <p role="status" class="mt-3 font-semibold" aria-live="polite">
              <%= case @progress do %>
                <% {:retry, :started, count, name} -> %>
                  Retrying Apple searches: {count} completed (up to 10 this round). Searching: {name}.
                <% {:retry, :completed, count, _name} -> %>
                  Retrying Apple searches: {count} completed (up to 10 this round).
                <% _ -> %>
                  Starting skipped Apple searches…
              <% end %>
              Keep this page open until the retry finishes.
            </p>
          <% end %>
        </form>
      <% end %>
    </section>
    """
  end

  def handle_event("fetch", _params, %{assigns: %{loading: true}} = socket),
    do: {:noreply, assign(socket, error: "Wait for the current fetch to finish.")}

  def handle_event("change_fetch_options", _params, %{assigns: %{loading: true}} = socket),
    do: {:noreply, socket}

  def handle_event(
        "change_fetch_options",
        %{"source" => source, "scope" => scope} = params,
        socket
      ) do
    {:noreply,
     assign(socket,
       source_key: source,
       scope: scope_string(scope),
       search_saved_trailers: params["search_saved_trailers"] == "1",
       refresh_achievements: params["refresh_achievements"] == "1"
     )}
  end

  def handle_event("fetch", %{"source" => source, "scope" => scope} = params, socket) do
    if Map.has_key?(socket.assigns.sources, source) do
      show = socket.assigns.show
      shows = Admin.get_all_shows()
      parent = self()
      scope = scope_string(scope)

      {:noreply,
       socket
       |> assign(
         source_key: source,
         scope: scope,
         preview: nil,
         review_selections: nil,
         review_descriptions: %{},
         error: nil,
         loading: true,
         progress: nil
       )
       |> start_async(:details, fn ->
         ShowEnrichment.fetch(
           show,
           shows,
           source,
           scope,
           fn current, total -> send(parent, {:details_progress, current, total}) end,
           search_saved_trailers: params["search_saved_trailers"] == "1",
           refresh_achievements: params["refresh_achievements"] == "1"
         )
       end)}
    else
      {:noreply, assign(socket, error: "Select a supported nomination source.")}
    end
  end

  def handle_event("save", _params, %{assigns: %{loading: true}} = socket),
    do: {:noreply, assign(socket, error: "Wait for the current fetch to finish.")}

  def handle_event(
        "save",
        %{"action" => "retry_skipped"} = params,
        %{assigns: %{preview: preview, loading: false}} = socket
      )
      when not is_nil(preview) do
    selections = Map.get(params, "selection", %{})
    descriptions = Map.get(params, "descriptions", %{})

    if is_map(selections) and is_map(descriptions) and ShowEnrichment.skipped_count(preview) > 0 do
      parent = self()

      {:noreply,
       socket
       |> assign(
         review_selections: selections,
         review_descriptions: descriptions,
         loading: true,
         error: nil,
         progress: nil
       )
       |> start_async(:retry_details, fn ->
         ShowEnrichment.retry_skipped(preview, fn phase, count, name ->
           send(parent, {:retry_progress, phase, count, name})
         end)
       end)}
    else
      {:noreply, assign(socket, error: "No skipped searches to retry or invalid review values.")}
    end
  end

  def handle_event("save", params, %{assigns: %{preview: preview}} = socket)
      when not is_nil(preview) do
    selections = Map.get(params, "selection", %{})
    descriptions = Map.get(params, "descriptions", %{})

    selections =
      if is_map(selections),
        do: Map.reject(selections, fn {_, value} -> value == "" end),
        else: selections

    case ShowEnrichment.save(socket.assigns.show, preview, selections, descriptions) do
      {:ok, show} ->
        {:noreply,
         socket
         |> put_flash(:info, "Approved details saved.")
         |> redirect(to: "/admin/shows/#{show.id}")}

      {:error, message} ->
        {:noreply, assign(socket, error: message)}
    end
  end

  def handle_info({:details_progress, current, total}, socket),
    do: {:noreply, assign(socket, progress: {:category, current, total})}

  def handle_info({:retry_progress, phase, count, name}, socket),
    do: {:noreply, assign(socket, progress: {:retry, phase, count, name})}

  def handle_async(:details, {:ok, {:ok, preview}}, socket),
    do: {:noreply, assign(socket, preview: preview, loading: false)}

  def handle_async(:details, {:ok, {:error, %{message: message}}}, socket),
    do: {:noreply, assign(socket, error: message, loading: false)}

  def handle_async(:details, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, error: message, loading: false)}

  def handle_async(:details, {:exit, reason}, socket) do
    require Logger
    Logger.error("Detail fetch failed: #{inspect(reason)}")

    {:noreply,
     assign(socket, error: "The detail fetch failed. Please try again.", loading: false)}
  end

  def handle_async(:retry_details, {:ok, {:ok, preview}}, socket),
    do: {:noreply, assign(socket, preview: preview, loading: false)}

  def handle_async(:retry_details, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, error: message, loading: false)}

  def handle_async(:retry_details, {:exit, reason}, socket) do
    require Logger
    Logger.error("Detail retry failed: #{inspect(reason)}")

    {:noreply,
     assign(socket, error: "The retry failed. Your review is still available.", loading: false)}
  end

  defp scope(%{"category" => category, "contestant" => contestant}),
    do: {:contestant, category, contestant}

  defp scope(%{"category" => category}), do: {:category, category}
  defp scope(_), do: :show

  defp scope_string("show"), do: :show
  defp scope_string("category:" <> id), do: {:category, id}

  defp scope_string("contestant:" <> ids) do
    case String.split(ids, ":") do
      [category, contestant] -> {:contestant, category, contestant}
      _ -> :invalid
    end
  end

  defp scope_string(_), do: :invalid
  defp selected?(nil, _key, _value, default), do: default
  defp selected?(selections, key, value, _default), do: Map.get(selections, key) == value
  defp selected_music?(nil, _key, _value, default), do: default

  defp selected_music?(selections, key, value, default),
    do: if(Map.has_key?(selections, key), do: selections[key] == value, else: default)

  defp blank?(value), do: is_nil(value) or value == ""
  defp display(value), do: if(blank?(value), do: "Not set", else: value)
end
