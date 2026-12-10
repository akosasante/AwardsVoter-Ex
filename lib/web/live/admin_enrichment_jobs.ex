defmodule AwardsVoter.Web.AdminEnrichmentJobs do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth

  alias AwardsVoter.Context.{Admin, Entities, EnrichmentJobs, EnrichmentPlan, ShowEnrichment}
  alias AwardsVoter.Context.Models.Show

  def mount(%{"id" => id} = params, _session, socket) do
    case Admin.get_show_by_id(id) do
      %Show{} = show ->
        if connected?(socket),
          do: Phoenix.PubSub.subscribe(AwardsVoter.PubSub, "enrichment:#{id}")

        kinds = Map.new(show.categories, &{&1.id, EnrichmentPlan.suggested_kind(show, &1)})

        {:ok,
         assign(socket,
           show: show,
           scope: initial_scope(params),
           kinds: kinds,
           job: nil,
           labels: %{},
           cooldowns: [],
           history: [],
           review: nil,
           show_reviewed: false,
           error: nil
         )}

      _ ->
        {:ok, socket |> put_flash(:error, "Show not found.") |> redirect(to: "/admin/shows")}
    end
  end

  def handle_params(params, _uri, socket) do
    {:noreply, load_page(socket, params["job"], params["item"])}
  end

  def render(assigns) do
    ~H"""
    <section class="py-4 px-4 sm:px-10 max-w-4xl mx-auto text-left" style="overflow-wrap: anywhere;">
      <a href={"/admin/shows/#{@show.id}"} class="text-blue-700 underline">Back to show</a>
      <h1 class="text-2xl font-bold mt-4">Find missing details: {@show.name}</h1>
      <p class="mt-2">Searches run in the background. Suggestions are never saved until you review them.</p>
      <p class="mt-2"><a class="text-blue-700 underline" href={"/admin/shows/#{@show.id}/entities"}>Link repeated nominees and manage shared details</a> to review an entity once for all its linked categories.</p>
      <p class="mt-2">Show tags: {if (@show.subject_tags || []) == [], do: "none", else: Enum.join(@show.subject_tags, ", ")}. <a class="text-blue-700 underline" href={"/admin/shows/#{@show.id}/edit"}>Edit tags</a>.</p>
      <p class="mt-2">Automatic presets currently support Video Games and Music. TV, Film and Books do not yet have automatic presets. <a class="text-blue-700 underline" href={"/admin/shows/#{@show.id}/details"}>Use advanced source-by-source fetching</a>.</p>

      <form id="background-fetch" phx-submit="start" phx-change="settings" class="bg-white border rounded-lg p-4 mt-4">
        <label for="background-scope" class="block font-semibold">Fetch scope</label>
        <select id="background-scope" name="scope" class="w-full rounded">
          <option value="show" selected={@scope == "show"}>Entire show</option>
          <%= for category <- @show.categories do %>
            <option value={"category:#{category.id}"} selected={@scope == "category:#{category.id}"}>{category.name}</option>
            <%= for nominee <- category.contestants do %>
              <option value={"contestant:#{category.id}:#{nominee.id}"} selected={@scope == "contestant:#{category.id}:#{nominee.id}"}>{category.name} — {nominee.name}</option>
            <% end %>
          <% end %>
        </select>
        <p class="mt-4">Confirm what nominees represent in each category. Uncertain categories skip type-specific searches; a show tag alone does not identify a nominee.</p>
        <%= for category <- scoped_categories(@show, @scope) do %>
          <label class="block mt-2">
            <span class="font-semibold">{category.name}</span>
            <select name={"kinds[#{category.id}]"} class="w-full rounded">
              <option value="game" selected={@kinds[category.id] == "game"}>Video games</option>
              <option value="music" selected={@kinds[category.id] == "music"}>Music</option>
              <option value="other" selected={@kinds[category.id] == "other"}>Other / mixed — skip type-specific searches</option>
            </select>
          </label>
        <% end %>
        <button type="submit" phx-disable-with="Preparing searches…" class="bg-yellow-500 rounded px-4 py-2 font-bold mt-4" disabled={@job && @job.status in ["running", "paused"]}>Find missing details</button>
      </form>

      <%= if @error do %><p role="alert" class="mt-4 text-red-700">{@error}</p><% end %>

      <%= if @history != [] do %>
        <details class="mt-4">
          <summary class="cursor-pointer font-semibold">Previous detail fetches</summary>
          <ul><%= for job <- @history do %>
            <li><a class="text-blue-700 underline" href={"/admin/shows/#{@show.id}/details/automatic?job=#{job.id}"}>{Calendar.strftime(job.inserted_at, "%Y-%m-%d %H:%M UTC")} — {job.status}</a></li>
          <% end %></ul>
        </details>
      <% end %>

      <%= if @job do %>
        <% counts = counts(@job.items) %>
        <div id="background-progress" class="bg-white border rounded-lg p-4 mt-4" role="status" aria-live="polite">
          <h2 class="text-xl font-bold">Fetch status: {@job.status}</h2>
          <p>{counts.finished} of {counts.total} unique searches finished; {counts.waiting} waiting for a saved Wikipedia link.</p>
          <p>{length(Enum.uniq(Enum.flat_map(@job.items, & &1.targets)))} nominations covered by these searches.</p>
          <progress value={counts.finished} max={max(counts.total, 1)} class="w-full">{counts.finished} / {counts.total}</progress>
          <p>{counts.pending} pending, {counts.running} running, {counts.awaiting} awaiting review, {counts.no_action} need no action, {counts.reviewed} reviewed, {counts.failed} failed, {counts.skipped} skipped, {counts.reused} reused.</p>
          <%= for cooldown <- @cooldowns do %><p class="text-amber-800">{cooldown.provider} searches are waiting until {Calendar.strftime(cooldown.expires_at, "%Y-%m-%d %H:%M:%S UTC")}.</p><% end %>
          <%= for warning <- @job.warnings do %><p class="text-amber-800">{warning}</p><% end %>
          <div class="flex flex-wrap gap-2 mt-3">
            <%= if @job.status == "running" do %><button phx-click="job_action" phx-value-action="pause" class="border rounded px-3 py-1">Pause</button><% end %>
            <%= if @job.status == "paused" do %><button phx-click="job_action" phx-value-action="resume" class="border rounded px-3 py-1">Resume</button><% end %>
            <%= if @job.status in ["running", "paused"] do %><button phx-click="job_action" phx-value-action="cancel" data-confirm="Cancel remaining work? Saved suggestions remain available." class="border rounded px-3 py-1">Cancel remaining work</button><% end %>
            <%= if counts.failed > 0 and @job.status in ["running", "paused", "completed"] do %><button phx-click="job_action" phx-value-action="retry" class="border rounded px-3 py-1">Retry failed searches</button><% end %>
            <%= if @job.status in ["completed", "cancelled"] do %><button phx-click="job_action" phx-value-action="discard" data-confirm="Discard this fetch and its unsaved suggestions? Saved show details are not affected." class="border rounded px-3 py-1">Discard this fetch</button><% end %>
          </div>
        </div>

        <h2 class="text-xl font-bold mt-6">Searches</h2>
        <form id="search-filters" phx-change="filter_searches" class="mt-2">
          <input type="hidden" name="show_reviewed" value="false" />
          <label>
            <input type="checkbox" name="show_reviewed" value="true" checked={@show_reviewed} />
            Show reviewed searches ({counts.reviewed})
          </label>
        </form>
        <ul class="mt-2">
          <%= for item <- @job.items, @show_reviewed or not reviewed?(item) or (@review && @review.id == item.id) do %>
            <li id={"search-#{item.id}"} class={["border rounded p-3 mb-2", if(reviewed?(item), do: "bg-gray-100 border-gray-400", else: "bg-white")]}>
              <strong>{item_label(@labels, item)}</strong> — {source_label(item.source)}: {item.status}
              <%= if reviewed?(item) do %><span class="inline-block rounded bg-gray-200 px-2 py-1 font-semibold">Reviewed</span><% end %>
              <%= if item.error do %><span class="text-red-700"> — {item.error}</span><% end %>
              <%= if item.status == "pending" and item.next_attempt_at do %><span> — retry after {Calendar.strftime(item.next_attempt_at, "%Y-%m-%d %H:%M:%S UTC")}</span><% end %>
              <%= if no_action?(item) do %>
                <p class="mt-2">No new details found — no action needed.</p>
              <% end %>
              <%= if has_suggestions?(item) do %>
                <.link class="text-blue-700 underline ml-2" patch={"/admin/shows/#{@show.id}/details/automatic?job=#{@job.id}&item=#{item.id}"}>{if reviewed?(item), do: "View reviewed suggestions", else: "Review suggestions"}</.link>
              <% end %>
              <%= if @review && @review.id == item.id do %>
                <.suggestion_review review={@review} labels={@labels} show_id={@show.id} job_id={@job.id} />
              <% end %>
            </li>
          <% end %>
        </ul>
      <% end %>
    </section>
    """
  end

  defp suggestion_review(assigns) do
    ~H"""
    <div id="background-review" class="border-t pt-4 mt-4">
      <h3 class="text-xl font-bold">Review: {item_label(@labels, @review)}</h3>
      <%= for warning <- review_warnings(@review) do %><p role="status" class="mt-2 text-amber-800">{warning}</p><% end %>
      <% choices = review_choices(@review) %>
      <%= if choices == [] do %>
        <p class="mt-3">{if no_action?(@review), do: "No new details found — no action needed.", else: "No suggestions are available. See the search status above."}</p>
      <% else %>
        <p>Verify the source and identity before selecting. Existing values are not replaced.</p>
        <p class="mt-2 font-semibold">Approval updates shared details for linked nominations in this show, preserving their overrides:</p>
        <ul class="list-disc ml-6"><%= for target <- Entities.affected(@show_id, @review.entity_id) do %><li>{target.category} — {target.name}</li><% end %></ul>
        <form id="background-review-form" phx-change="save_draft" phx-submit="save_review">
          <%= for {key, options} <- Enum.group_by(choices, & &1.key) |> Enum.sort_by(&elem(&1, 0)) do %>
            <fieldset class="mt-4 border-t pt-3">
              <legend class="font-semibold">{field_label(hd(options).field)}</legend>
              <input type="hidden" name={"selection[#{key}]"} value="" />
              <%= if hd(options).field != :sourced_achievement do %>
                <label class="block mt-2"><input type="radio" name={"selection[#{key}]"} value="" checked={get_in(@review.draft, ["selections", key]) in [nil, ""]} /> Keep current value</label>
              <% end %>
              <%= for choice <- options do %>
                <label class="block mt-2">
                  <input type={if choice.field == :sourced_achievement, do: "checkbox", else: "radio"} name={"selection[#{key}]"} value={choice.choice} checked={get_in(@review.draft, ["selections", key]) == choice.choice} />
                  {choice_label(choice)}
                  <%= if choice_url(choice) do %><a href={choice_url(choice)} target="_blank" rel="noopener noreferrer" class="text-blue-700 underline">Open source</a><% end %>
                  <%= if choice.field == :sourced_image do %><img src={choice.value.image_url} alt="Suggested image" class="h-24 w-20 object-contain" /><% end %>
                </label>
              <% end %>
            </fieldset>
          <% end %>
          <button type="submit" class="bg-yellow-500 rounded px-4 py-2 font-bold mt-4">Save selected suggestions</button>
        </form>
        <button phx-click="mark_reviewed" phx-value-item={@review.id} class="border rounded px-3 py-2 mt-3">Mark reviewed without saving</button>
      <% end %>
      <.link patch={"/admin/shows/#{@show_id}/details/automatic?job=#{@job_id}"} class="text-blue-700 underline ml-3">Close review</.link>
    </div>
    """
  end

  def handle_event("filter_searches", %{"show_reviewed" => value}, socket)
      when value in ["true", "false"] do
    {:noreply, assign(socket, show_reviewed: value == "true")}
  end

  def handle_event("settings", params, socket) do
    kinds = Map.get(params, "kinds", %{})

    if is_map(kinds) do
      {:noreply,
       assign(socket,
         scope: params["scope"] || socket.assigns.scope,
         kinds: Map.merge(socket.assigns.kinds, kinds)
       )}
    else
      {:noreply, assign(socket, error: "Invalid category types.")}
    end
  end

  def handle_event("start", %{"scope" => scope} = params, socket) do
    submitted_kinds = Map.get(params, "kinds", %{})

    if is_map(submitted_kinds) do
      start_job(socket, scope, Map.merge(socket.assigns.kinds, submitted_kinds))
    else
      {:noreply, assign(socket, error: "Invalid category types.")}
    end
  end

  def handle_event("start", _params, socket),
    do: {:noreply, assign(socket, error: "Choose a valid fetch scope.")}

  def handle_event("job_action", %{"action" => action}, %{assigns: %{job: job}} = socket)
      when not is_nil(job) do
    case EnrichmentJobs.transition(socket.assigns.show.id, job.id, action) do
      {:ok, :deleted} ->
        {:noreply,
         push_patch(socket, to: "/admin/shows/#{socket.assigns.show.id}/details/automatic")}

      {:ok, _} ->
        {:noreply, load_page(socket, job.id, review_id(socket))}

      {:error, error} ->
        {:noreply, assign(socket, error: error)}
    end
  end

  def handle_event("save_draft", params, %{assigns: %{review: review}} = socket)
      when not is_nil(review) do
    selections = Map.get(params, "selection", %{})

    case EnrichmentJobs.save_draft(socket.assigns.show.id, review.id, selections, %{}) do
      :ok ->
        {:noreply,
         assign(socket, review: %{review | draft: %{"selections" => selections}}, error: nil)}

      {:error, error} ->
        {:noreply, assign(socket, error: error)}
    end
  end

  def handle_event("save_review", params, %{assigns: %{review: review, job: job}} = socket)
      when not is_nil(review) do
    case EnrichmentJobs.save_review(
           socket.assigns.show.id,
           review.id,
           Map.get(params, "selection", %{})
         ) do
      {:ok, _show} ->
        {:noreply,
         socket
         |> put_flash(:info, "Approved details saved.")
         |> push_patch(
           to: "/admin/shows/#{socket.assigns.show.id}/details/automatic?job=#{job.id}"
         )}

      {:error, error} ->
        {:noreply, assign(socket, error: error)}
    end
  end

  def handle_event("mark_reviewed", %{"item" => item_id}, %{assigns: %{job: job}} = socket)
      when not is_nil(job) do
    case EnrichmentJobs.mark_reviewed(socket.assigns.show.id, item_id) do
      :ok ->
        {:noreply,
         push_patch(socket,
           to: "/admin/shows/#{socket.assigns.show.id}/details/automatic?job=#{job.id}"
         )}

      {:error, error} ->
        {:noreply, assign(socket, error: error)}
    end
  end

  def handle_event(event, _params, socket)
      when event in [
             "job_action",
             "save_draft",
             "save_review",
             "mark_reviewed",
             "filter_searches"
           ],
      do: {:noreply, assign(socket, error: "The requested fetch or suggestion is not available.")}

  def handle_info(:enrichment_changed, socket) do
    job_id = if socket.assigns.job, do: socket.assigns.job.id
    {:noreply, load_page(socket, job_id, review_id(socket))}
  end

  defp start_job(socket, scope, kinds) do
    case EnrichmentJobs.start(socket.assigns.show.id, parse_scope(scope), kinds) do
      {:ok, job} ->
        {:noreply,
         push_patch(socket,
           to: "/admin/shows/#{socket.assigns.show.id}/details/automatic?job=#{job.id}"
         )}

      {:error, error} ->
        {:noreply, assign(socket, error: error, scope: scope, kinds: kinds)}
    end
  end

  defp load_page(socket, job_id, item_id) do
    show = Admin.get_show_by_id(socket.assigns.show.id)
    history = EnrichmentJobs.history(socket.assigns.show.id)

    job =
      if job_id,
        do: safe_job(socket.assigns.show.id, job_id),
        else: EnrichmentJobs.latest(socket.assigns.show.id)

    review =
      if job && item_id do
        Enum.find(job.items, &(&1.id == item_id and not is_nil(&1.result)))
      end

    socket
    |> assign(
      show: if(match?(%Show{}, show), do: show, else: socket.assigns.show),
      job: job,
      labels: labels(job),
      cooldowns: EnrichmentJobs.cooldowns(),
      history: history,
      review: review,
      error:
        if(job_id && is_nil(job),
          do: "The requested detail fetch was not found.",
          else: socket.assigns.error
        )
    )
  end

  defp safe_job(show_id, job_id) do
    case Ecto.UUID.cast(job_id) do
      {:ok, id} -> EnrichmentJobs.get(show_id, id)
      :error -> nil
    end
  end

  defp review_id(socket), do: if(socket.assigns.review, do: socket.assigns.review.id)

  defp initial_scope(%{"category" => category, "contestant" => contestant}),
    do: "contestant:#{category}:#{contestant}"

  defp initial_scope(%{"category" => category}), do: "category:#{category}"
  defp initial_scope(_), do: "show"
  defp parse_scope("show"), do: :show
  defp parse_scope("category:" <> id), do: {:category, id}

  defp parse_scope("contestant:" <> ids) do
    case String.split(ids, ":") do
      [category, contestant] -> {:contestant, category, contestant}
      _ -> :invalid
    end
  end

  defp parse_scope(_), do: :invalid

  defp scoped_categories(show, scope) do
    case parse_scope(scope) do
      :show -> show.categories
      {:category, id} -> Enum.filter(show.categories, &(&1.id == id))
      {:contestant, id, _} -> Enum.filter(show.categories, &(&1.id == id))
      _ -> []
    end
  end

  defp counts(items) do
    count = fn status -> Enum.count(items, &(&1.status == status)) end
    finished = Enum.count(items, &(&1.status in ["done", "reviewed", "failed", "skipped"]))

    %{
      total: length(items),
      finished: finished,
      pending: count.("pending"),
      running: count.("running"),
      waiting: count.("waiting"),
      awaiting:
        Enum.count(
          items,
          &(has_suggestions?(&1) and not reviewed?(&1))
        ),
      no_action: Enum.count(items, &no_action?/1),
      reviewed: Enum.count(items, &reviewed?/1),
      failed: count.("failed"),
      skipped: count.("skipped"),
      reused: Enum.count(items, &reused?/1)
    }
  end

  defp reviewed?(item), do: item.status == "reviewed" or item.draft["reviewed"] == true

  defp reused?(%{result: nil}), do: false

  defp reused?(item) do
    preview = EnrichmentJobs.decode(item.result)

    states = [
      Map.get(preview, :achievement_state, %{}),
      Map.get(preview, :trailer_state, %{}),
      Map.get(preview, :music_state, %{})
    ]

    Enum.any?(states, &(Map.get(&1, :cache_hits, 0) > 0 or Map.get(&1, :saved_hits, 0) > 0))
  end

  defp labels(nil), do: %{}

  defp labels(job) do
    show = EnrichmentJobs.decode(job.snapshot)

    Map.new(
      for category <- show.categories, nominee <- category.contestants do
        {{category.id, nominee.id}, "#{category.name} — #{nominee.name}"}
      end
    )
  end

  defp item_label(labels, item),
    do: Map.get(labels, {item.category_id, item.contestant_id}, "Removed nominee")

  defp review_warnings(item) do
    preview = EnrichmentJobs.decode(item.result)

    Enum.flat_map(preview.categories, fn category ->
      category_warning =
        if category.source_missing,
          do: ["This category was not uniquely matched on the nomination page."],
          else: []

      category_warning ++
        Enum.flat_map(category.contestants, fn nominee ->
          if nominee.error, do: [nominee.error], else: []
        end)
    end)
  end

  defp source_label("game-trailers"), do: "YouTube game trailer"
  defp source_label("igdb-games"), do: "IGDB game details"
  defp source_label("wikidata-awards"), do: "Wikidata awards"
  defp source_label(_), do: "Wikipedia and Apple Music"

  defp has_suggestions?(%{result: nil}), do: false
  defp has_suggestions?(item), do: review_choices(item) != []

  defp no_action?(item),
    do:
      item.status in ["done", "reviewed"] and is_nil(item.error) and not is_nil(item.result) and
        not has_suggestions?(item)

  defp review_choices(item),
    do: ShowEnrichment.background_choices(EnrichmentJobs.decode(item.result), item.fields)

  defp field_label(:wiki_url), do: "Wikipedia"
  defp field_label(:youtube_url), do: "Video"
  defp field_label(:music_url), do: "Music link"
  defp field_label(:embed_url), do: "Music player"
  defp field_label(:sourced_image), do: "Image"
  defp field_label(:sourced_achievement), do: "Achievement"

  defp choice_label(%{label: label}), do: label
  defp choice_url(%{field: :sourced_achievement, value: fact}), do: fact["source_url"]
  defp choice_url(%{field: :sourced_image, value: value}), do: value.sourced_image["source_url"]
  defp choice_url(%{value: value}) when is_binary(value), do: value
  defp choice_url(_), do: nil
end
