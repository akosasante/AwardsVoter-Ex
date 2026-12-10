defmodule AwardsVoter.Web.AdminNominationImport do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.ImportedShows
  alias AwardsVoter.Context.NominationImport

  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       sources: NominationImport.sources(),
       source_key: nil,
       preview: nil,
       loading: false,
       error: nil,
       selected: [],
       compare_id: "",
       name: "",
       air_datetime: ""
     )}
  end

  def render(assigns) do
    ~H"""
    <section class="py-4 px-4 sm:px-10 max-w-4xl mx-auto">
      <h1 class="text-2xl font-bold mb-3">Fetch nominations</h1>
      <p class="mb-3">Review Wikipedia nominations against the official list before creating a show.</p>
      <p class="mb-6">
        <a href="/admin/shows" class="text-blue-700 border-b border-blue-700 font-semibold">Back to show management</a>
      </p>
      <form phx-submit="fetch" class="flex flex-col sm:flex-row items-center justify-center gap-3">
        <label for="source" class="font-semibold">Award show</label>
        <select id="source" name="source" class="max-w-full rounded">
          <%= for {key, source} <- Enum.sort_by(@sources, fn {_, source} -> source.name end) do %>
            <option value={key}>{source.name}</option>
          <% end %>
        </select>
        <button type="submit" disabled={@loading} class={["bg-yellow-500 hover:bg-yellow-400 font-bold py-2 px-4 rounded", @loading && "opacity-50 cursor-not-allowed"]}>Fetch nominations</button>
      </form>
      <%= if @loading do %><p class="mt-4">Fetching nominations…</p><% end %>
      <%= if @error do %><p role="alert" class="mt-4 font-semibold text-red-700">{@error}</p><% end %>
      <%= if @preview do %>
        <p class="mt-6">
          Source: <a href={@preview.source.url} class="text-blue-700 border-b border-blue-700 font-semibold">Wikipedia</a>
          · <a href={@preview.source.official_url} class="text-blue-700 border-b border-blue-700 font-semibold">Official nominations</a>
          · Retrieved {DateTime.to_iso8601(@preview.fetched_at)}
        </p>
        <p class="mt-2">Televised status is unknown unless explicitly confirmed by a source.</p>
        <%= if @matches != [] do %>
          <p role="alert" class="mt-4 font-semibold">Possible existing show found. Compare it below; creation is blocked to protect existing ballots.</p>
        <% end %>
        <form id="compare-show" phx-change="compare" class="mt-6 flex flex-col sm:flex-row items-center justify-center gap-3">
          <label for="compare" class="font-semibold">Compare with an existing show</label>
          <select id="compare" name="show_id" class="max-w-full rounded">
            <option value="">None</option>
            <%= for show <- @shows do %>
              <option value={show.id} selected={show.id == @compare_id}>{show.name}</option>
            <% end %>
          </select>
        </form>
        <%= if @comparison do %>
          <h2 class="text-xl font-bold mt-6">Read-only comparison: {@comparison.name}</h2>
          <p>Names are compared exactly; review possible renames manually. No existing data will be changed.</p>
          <p>Only in source: {Enum.join(@comparison.source_only, ", ")}</p>
          <p>Only in existing show: {Enum.join(@comparison.existing_only, ", ")}</p>
          <%= for item <- @comparison.differences do %>
            <p>{item.name}: only in source: {Enum.join(item.source_only, ", ")}; only in existing show: {Enum.join(item.existing_only, ", ")}</p>
          <% end %>
        <% end %>
        <form id="nomination-review" phx-change="select" phx-submit="create" class="mt-6 text-left">
          <div class="flex flex-col sm:flex-row sm:items-end gap-4">
            <div class="flex flex-col gap-1">
              <label for="show-name" class="font-semibold">Show name</label>
              <input id="show-name" name="name" value={@name} required class="max-w-full rounded" />
            </div>
            <div id="import-airtime-local" phx-hook="LocalAirTime" data-utc={@air_datetime} class="flex flex-col gap-1">
              <label for="air-datetime" class="font-semibold">Air time (your browser's time zone, optional)</label>
              <input id="air-datetime" type="datetime-local" disabled class="max-w-full rounded" />
              <input type="hidden" name="air_datetime" value={@air_datetime} />
              <p data-time-zone>JavaScript is required to edit the air time.</p>
            </div>
          </div>
          <p class="mt-3">Without an air time, voting has no automatic deadline.</p>
          <h2 class="text-xl font-bold mt-6">Select categories</h2>
          <p class="mt-2 mb-4">New shows are created with voting disabled. Select the categories to include:</p>
          <%= for category <- @preview.categories do %>
            <div class="my-4 bg-white border border-gray-300 rounded-lg p-4 shadow-sm">
              <label class="flex items-start gap-3 cursor-pointer">
                <input type="checkbox" name="selected[]" value={category.name}
                  checked={category.name in @selected} disabled={category.pending} class="mt-1" />
                <span>
                  <strong class="text-lg">{category.name}</strong>
                  <%= if category.pending do %>
                    <span class="block text-sm mt-1">Nominees not announced</span>
                  <% else %>
                    <%= if reason = Map.get(@suggestions, category.name) do %><span class="block text-sm mt-1">Suggested: {reason}</span><% end %>
                  <% end %>
                </span>
              </label>
              <%= if not category.pending do %>
                <ul class="mt-3 divide-y divide-gray-200">
                  <%= for nominee <- category.contestants do %>
                    <li class="py-2">
                      <span class="font-medium">{nominee.name}</span>
                      <%= if nominee.description != "" do %>
                        <details class="mt-1 text-sm">
                          <summary class="cursor-pointer text-blue-700">Show credits</summary>
                          <p class="mt-1 text-gray-700 whitespace-pre-line">{nominee.description}</p>
                        </details>
                      <% end %>
                    </li>
                  <% end %>
                </ul>
              <% end %>
            </div>
          <% end %>
          <button type="submit" disabled={@matches != []} class={["bg-yellow-500 hover:bg-yellow-400 font-bold py-2 px-4 rounded", @matches != [] && "opacity-50 cursor-not-allowed"]}>Create selected show</button>
        </form>
      <% end %>
    </section>
    """
  end

  def handle_event("fetch", %{"source" => key}, socket) do
    if Map.has_key?(socket.assigns.sources, key) do
      fetcher = Application.get_env(:awards_voter, :nomination_fetcher, NominationImport)

      {:noreply,
       socket
       |> assign(source_key: key, preview: nil, loading: true, error: nil)
       |> start_async(:fetch, fn -> fetcher.fetch(key) end)}
    else
      {:noreply, assign(socket, error: "Unsupported award show.")}
    end
  end

  def handle_event("select", params, socket) do
    selected = Map.get(params, "selected", [])

    if is_list(selected) do
      {:noreply,
       assign(socket,
         selected: selected,
         name: Map.get(params, "name", ""),
         air_datetime: Map.get(params, "air_datetime", "")
       )}
    else
      {:noreply, assign(socket, error: "Invalid category selection.")}
    end
  end

  def handle_event("compare", %{"show_id" => id}, %{assigns: %{preview: preview}} = socket)
      when not is_nil(preview) do
    show = Enum.find(socket.assigns.shows, &(&1.id == id))
    {:noreply, assign(socket, compare_id: id, comparison: compare(socket.assigns.preview, show))}
  end

  def handle_event("create", params, %{assigns: %{preview: preview}} = socket)
      when not is_nil(preview) do
    result =
      ImportedShows.create(
        socket.assigns.source_key,
        preview,
        Map.get(params, "name", ""),
        Map.get(params, "air_datetime", ""),
        Map.get(params, "selected", [])
      )

    case result do
      {:ok, show} ->
        {:noreply,
         socket
         |> put_flash(:info, "Show created with voting disabled.")
         |> redirect(to: "/admin/shows/#{show.id}")}

      {:error, message} ->
        {:noreply, assign(socket, error: message)}
    end
  end

  def handle_async(:fetch, {:ok, {:ok, preview}}, socket) do
    shows = Admin.get_all_shows()

    previous =
      shows
      |> Enum.filter(
        &String.contains?(String.downcase(&1.name), String.downcase(preview.source.family))
      )
      |> Enum.flat_map(&Enum.map(&1.categories, fn category -> category.name end))

    suggestions =
      Map.new(previous, &{&1, "used in a previous show"})
      |> Map.merge(Map.new(preview.source.suggested, &{&1, "main category"}))

    selected =
      for category <- preview.categories,
          Map.has_key?(suggestions, category.name) and not category.pending,
          do: category.name

    {:noreply,
     assign(socket,
       preview: preview,
       shows: shows,
       matches: ImportedShows.possible_matches(preview.source, shows),
       suggestions: suggestions,
       selected: selected,
       compare_id: "",
       comparison: nil,
       name: preview.source.name,
       air_datetime: "",
       loading: false
     )}
  end

  def handle_async(:fetch, {:ok, {:error, %{message: message}}}, socket),
    do: {:noreply, assign(socket, loading: false, error: message)}

  def handle_async(:fetch, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, loading: false, error: message)}

  def handle_async(:fetch, {:exit, reason}, socket) do
    require Logger
    Logger.error("Nomination fetch failed: #{inspect(reason)}")

    {:noreply,
     assign(socket, loading: false, error: "The nomination fetch failed. Please try again.")}
  end

  defp compare(_preview, nil), do: nil

  defp compare(preview, show) do
    source_names = Enum.map(preview.categories, & &1.name)
    existing_names = Enum.map(show.categories, & &1.name)

    differences =
      for category <- preview.categories,
          existing = Enum.find(show.categories, &(&1.name == category.name)),
          existing,
          not category.pending do
        source = Enum.map(category.contestants, & &1.name)
        existing_names = Enum.map(existing.contestants, & &1.name)

        %{
          name: category.name,
          source_only: source -- existing_names,
          existing_only: existing_names -- source
        }
      end
      |> Enum.reject(&(&1.source_only == [] and &1.existing_only == []))

    %{
      name: show.name,
      source_only: source_names -- existing_names,
      existing_only: existing_names -- source_names,
      differences: differences
    }
  end
end
