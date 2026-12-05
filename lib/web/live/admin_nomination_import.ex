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
    <section class="py-4 px-10">
      <h1>Fetch nominations</h1>
      <p>Review Wikipedia nominations against the official list before creating a show.</p>
      <p><a href="/admin/shows">Back to show management</a></p>
      <form phx-submit="fetch">
        <label for="source">Award show</label>
        <select id="source" name="source">
          <%= for {key, source} <- Enum.sort_by(@sources, fn {_, source} -> source.name end) do %>
            <option value={key}>{source.name}</option>
          <% end %>
        </select>
        <button type="submit" disabled={@loading}>Fetch nominations</button>
      </form>
      <%= if @loading do %><p>Fetching nominations…</p><% end %>
      <%= if @error do %><p role="alert">{@error}</p><% end %>
      <%= if @preview do %>
        <p>
          Source: <a href={@preview.source.url}>Wikipedia</a>
          · <a href={@preview.source.official_url}>Official nominations</a>
          · Retrieved {DateTime.to_iso8601(@preview.fetched_at)}
        </p>
        <p>Televised status is unknown unless explicitly confirmed by a source.</p>
        <%= if @matches != [] do %>
          <p role="alert">Possible existing show found. Compare it below; creation is blocked to protect existing ballots.</p>
        <% end %>
        <form id="compare-show" phx-change="compare">
          <label for="compare">Compare with an existing show</label>
          <select id="compare" name="show_id">
            <option value="">None</option>
            <%= for show <- @shows do %>
              <option value={show.id} selected={show.id == @compare_id}>{show.name}</option>
            <% end %>
          </select>
        </form>
        <%= if @comparison do %>
          <h2>Read-only comparison: {@comparison.name}</h2>
          <p>Names are compared exactly; review possible renames manually. No existing data will be changed.</p>
          <p>Only in source: {Enum.join(@comparison.source_only, ", ")}</p>
          <p>Only in existing show: {Enum.join(@comparison.existing_only, ", ")}</p>
          <%= for item <- @comparison.differences do %>
            <p>{item.name}: only in source: {Enum.join(item.source_only, ", ")}; only in existing show: {Enum.join(item.existing_only, ", ")}</p>
          <% end %>
        <% end %>
        <form id="nomination-review" phx-change="select" phx-submit="create">
          <label for="show-name">Show name</label>
          <input id="show-name" name="name" value={@name} required />
          <label for="air-datetime">Air time (UTC, optional)</label>
          <input id="air-datetime" type="datetime-local" name="air_datetime" value={@air_datetime} />
          <p>Without an air time, voting has no automatic deadline.</p>
          <p>New shows are created with voting disabled. Select categories to include:</p>
          <%= for category <- @preview.categories do %>
            <div class="my-4">
              <label>
                <input type="checkbox" name="selected[]" value={category.name}
                  checked={category.name in @selected} disabled={category.pending} />
                <strong>{category.name}</strong>
              </label>
              <%= if category.pending do %>
                <span> — nominees not announced</span>
              <% else %>
                <%= if reason = Map.get(@suggestions, category.name) do %><span> — suggested: {reason}</span><% end %>
                <ul>
                  <%= for nominee <- category.contestants do %>
                    <li>{nominee.name}<%= if nominee.description != "" do %> — {nominee.description}<% end %></li>
                  <% end %>
                </ul>
              <% end %>
            </div>
          <% end %>
          <button type="submit" disabled={@matches != []}>Create selected show</button>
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
