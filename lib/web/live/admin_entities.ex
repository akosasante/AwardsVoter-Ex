defmodule AwardsVoter.Web.AdminEntities do
  use AwardsVoter.Web, :live_view
  on_mount AwardsVoter.Web.AdminAuth
  alias AwardsVoter.Context.{Admin, Catalog, Entities, EnrichmentJobs}
  alias AwardsVoter.Context.Models.Show

  def mount(%{"id" => id}, _session, socket) do
    case Admin.get_show_by_id(id) do
      %Show{} = show ->
        {:ok,
         assign(socket, show: show, selected: nil, info: nil, matches: [], query: "", error: nil)}

      _ ->
        {:ok, socket |> put_flash(:error, "Show not found.") |> redirect(to: "/admin/shows")}
    end
  end

  def handle_params(params, _uri, socket) do
    id = params["nomination"]
    info = if id, do: Entities.info(socket.assigns.show.id, id)

    {:noreply,
     assign(socket,
       selected: id,
       info: info,
       error: if(id && is_nil(info), do: "Nomination not found.")
     )}
  end

  def render(assigns) do
    ~H"""
    <section class="py-4 px-4 sm:px-10 max-w-4xl mx-auto text-left" style="overflow-wrap: anywhere;">
      <a href={"/admin/shows/#{@show.id}"} class="text-blue-700 underline">Back to show</a>
      <h1 class="text-2xl font-bold mt-4">Shared nominee details: {@show.name}</h1>
      <p class="mt-2">Link nominations to the same person or work once. Shared details are approved once for this show. Existing shows keep their pinned version.</p>
      <%= if @error do %><p role="alert" class="mt-3 text-red-700">{@error}</p><% end %>
      <form id="choose-identity" phx-change="choose" class="mt-4">
        <label for="nomination">Nomination</label>
        <select id="nomination" name="nomination" class="w-full rounded">
          <option value="">Choose a nomination</option>
          <%= for category <- @show.categories, nominee <- category.contestants do %>
            <option value={nominee.id} selected={nominee.id == @selected}>{category.name} — {nominee.name}</option>
          <% end %>
        </select>
      </form>

      <%= if @info do %>
        <div class="bg-white border rounded-lg p-4 mt-4">
          <h2 class="text-xl font-bold">{@info.entity.name} — {@info.entity.kind}</h2>
          <p>Using revision {@info.revision.version}. Approved: {if @info.revision.approved_at, do: Calendar.strftime(@info.revision.approved_at, "%Y-%m-%d %H:%M UTC"), else: "imported saved details; original approval time unknown"}.</p>
          <p class="mt-2 font-semibold">Shared changes affect these {@info.affected |> length()} nominations in this show:</p>
          <ul class="list-disc ml-6"><%= for target <- @info.affected do %><li>{target.category} — {target.name}</li><% end %></ul>
          <form id="create-identity" phx-submit="create" class="mt-4">
            <p class="text-sm">When changing a known subject type, previous details are retained as a related identity, not copied onto the new person or work.</p>
            <label>Correct or separate this identity
              <select name="kind" class="rounded"><%= for kind <- Entities.kinds() do %><option value={kind} selected={kind == @info.entity.kind}>{kind}</option><% end %></select>
            </label>
            <button class="border rounded px-3 py-1" data-confirm="Create a separate identity for this nomination? Its saved details and votes remain intact.">Create separate identity</button>
          </form>
        </div>

        <div class="bg-white border rounded-lg p-4 mt-4">
          <h2 class="text-xl font-bold">Link repeated nominations</h2>
          <form id="find-entity" phx-submit="search" class="mt-2">
            <label>Find an existing person or work <input name="query" value={@query} class="w-full rounded" /></label>
            <button class="border rounded px-3 py-1 mt-2">Search identities</button>
          </form>
          <form id="link-identities" phx-submit="link" class="mt-4">
            <label>Use identity
              <select name="entity_id" class="w-full rounded">
                <option value={@info.entity.id}>{@info.entity.name} ({@info.entity.kind}) — current identity</option>
                <%= for entity <- @matches, entity.id != @info.entity.id do %><option value={entity.id}>{entity.name} ({entity.kind})</option><% end %>
              </select>
            </label>
            <p class="mt-2">Select appearances of the same subject. A matching name is a suggestion, not proof. Conflicting saved values remain overrides.</p>
            <%= for category <- @show.categories, nominee <- category.contestants do %>
              <label class="block mt-1"><input type="checkbox" name="nominations[]" value={nominee.id} checked={nominee.id == @selected} /> {category.name} — {nominee.name}</label>
            <% end %>
            <button class="bg-yellow-500 rounded px-4 py-2 font-bold mt-3" data-confirm="Confirm these nominations identify the same subject?">Link selected nominations</button>
          </form>
        </div>

        <div class="bg-white border rounded-lg p-4 mt-4">
          <h2 class="text-xl font-bold">Approve shared details</h2>
          <p>These are shared version values, not nomination overrides. New approvals become available to future shows; other existing shows are not changed.</p>
          <form id="shared-details" phx-submit="approve">
            <input type="hidden" name="base_revision" value={@info.revision.id} />
            <%= for field <- editable_fields() do %>
              <label class="block mt-2">{field |> Atom.to_string() |> String.replace("_", " ")}
                <input name={"details[#{field}]"} value={Map.get(@info.revision, field)} class="w-full rounded" />
              </label>
            <% end %>
            <button class="bg-yellow-500 rounded px-4 py-2 font-bold mt-3" data-confirm="Approve these shared details for all linked nominations listed above?">Approve shared details for this show</button>
          </form>
          <form id="choose-version" phx-submit="version" class="mt-4">
            <label>Use an approved version for this show
              <select name="revision_id" class="w-full rounded"><%= for revision <- @info.revisions do %>
                <option value={revision.id} selected={revision.id == @info.revision.id}>Revision {revision.version}{if revision.id == @info.entity.current_revision_id, do: " — default for new shows"}</option>
              <% end %></select>
            </label>
            <button class="border rounded px-3 py-2 mt-2" data-confirm="Change the version for this entity throughout this show, preserving overrides?">Apply version to this show</button>
          </form>
          <%= if @info.other_shows != [] do %>
            <form id="other-show-versions" phx-submit="other_versions" class="mt-4">
              <input type="hidden" name="revision_id" value={@info.revision.id} />
              <p class="font-semibold">Explicitly apply this show's revision {@info.revision.version} to other shows:</p>
              <%= for other <- @info.other_shows do %>
                <label class="block"><input type="checkbox" name="shows[]" value={other.id} /> {other.name} (currently revision {other.revision})</label>
              <% end %>
              <button class="border rounded px-3 py-2 mt-2" data-confirm="Update only the selected shows, preserving nomination overrides?">Update selected shows</button>
            </form>
          <% end %>
          <details class="mt-4">
            <summary>Compare versions and source dates</summary>
            <%= for revision <- @info.revisions do %>
              <div class="mt-3 border-t pt-2">
                <h3 class="font-semibold">Revision {revision.version}</h3>
                <p>Approved: {if revision.approved_at, do: Calendar.strftime(revision.approved_at, "%Y-%m-%d %H:%M UTC"), else: "unknown (imported)"}</p>
                <%= for field <- editable_fields(), value = Map.get(revision, field), value not in [nil, ""] do %>
                  <p>{field}: {value}</p>
                <% end %>
                <%= if revision.sourced_image do %>
                  <p>Image: {revision.sourced_image["provider"]}; retrieved {revision.sourced_image["retrieved_at"]}</p>
                <% end %>
                <%= for fact <- revision.sourced_achievements do %>
                  <p>{fact["provider"]}: {fact["metric"]} — {fact["value"]}; retrieved {fact["retrieved_at"]}</p>
                <% end %>
              </div>
            <% end %>
          </details>
        </div>

        <div class="bg-white border rounded-lg p-4 mt-4">
          <h2 class="text-xl font-bold">Nomination-specific context</h2>
          <p>Absent override keys inherit shared values; null intentionally hides a field. Associations reference a separate entity and its approved revision, with a role and optional context.</p>
          <p class="text-sm mt-2">Primary entity ID: {@info.entity.id}; pinned revision ID: {@info.revision.id}.</p>
          <form id="nomination-context" phx-submit="context">
            <label class="block mt-2">Associations JSON<textarea name="associations" class="w-full rounded" rows="5">{Jason.encode!(@info.nomination.associations, pretty: true)}</textarea></label>
            <label class="block mt-2">Overrides JSON<textarea name="overrides" class="w-full rounded" rows="5">{Jason.encode!(@info.nomination.overrides, pretty: true)}</textarea></label>
            <button class="border rounded px-3 py-2 mt-2">Save nomination context</button>
          </form>
        </div>
      <% end %>
    </section>
    """
  end

  def handle_event("choose", %{"nomination" => id}, socket) do
    path = "/admin/shows/#{socket.assigns.show.id}/entities"
    {:noreply, push_patch(socket, to: if(id == "", do: path, else: path <> "?nomination=" <> id))}
  end

  def handle_event("search", %{"query" => query}, socket),
    do: {:noreply, assign(socket, query: query, matches: Entities.search(query))}

  def handle_event("create", %{"kind" => kind}, socket),
    do:
      finish(
        socket,
        Entities.create_and_link(socket.assigns.show.id, socket.assigns.selected, kind)
      )

  def handle_event("link", params, socket),
    do:
      finish(
        socket,
        Entities.link(socket.assigns.show.id, params["nominations"] || [], params["entity_id"])
      )

  def handle_event("approve", %{"details" => values, "base_revision" => base}, socket) do
    original = socket.assigns.info.revision
    allowed = Map.new(editable_fields(), &{Atom.to_string(&1), &1})

    attrs =
      values
      |> Map.take(Map.keys(allowed))
      |> Map.new(fn {field, value} ->
        {field, if(String.trim(value) == "", do: nil, else: String.trim(value))}
      end)

    attrs =
      Map.reject(attrs, fn {field, value} ->
        Map.get(original, Map.fetch!(allowed, field)) == value
      end)

    attrs =
      if Map.has_key?(attrs, "image_url"), do: Map.put(attrs, "sourced_image", nil), else: attrs

    result =
      if attrs == %{},
        do: {:error, "No shared details were changed."},
        else: Entities.approve(socket.assigns.show.id, socket.assigns.selected, attrs, base)

    finish(socket, result)
  end

  def handle_event("version", %{"revision_id" => revision}, socket),
    do:
      finish(
        socket,
        Entities.apply_revision(socket.assigns.show.id, socket.assigns.selected, revision)
      )

  def handle_event("context", params, socket) do
    with {:ok, associations} <- Jason.decode(params["associations"] || ""),
         {:ok, overrides} <- Jason.decode(params["overrides"] || "") do
      finish(
        socket,
        Entities.set_context(
          socket.assigns.show.id,
          socket.assigns.selected,
          associations,
          overrides
        )
      )
    else
      {:error, _} ->
        {:noreply, assign(socket, error: "Enter valid JSON for associations and overrides.")}
    end
  end

  def handle_event("other_versions", params, socket) do
    ids = params["shows"] || []

    result =
      Entities.apply_to_shows(
        socket.assigns.show.id,
        socket.assigns.selected,
        params["revision_id"],
        ids
      )

    if match?({:ok, _}, result),
      do:
        Enum.each(ids, fn id ->
          Catalog.notify(id)
          EnrichmentJobs.wake_waiters(id)
        end)

    finish(socket, result)
  end

  defp finish(socket, {:ok, _}) do
    id = socket.assigns.show.id
    Catalog.notify(id)
    EnrichmentJobs.wake_waiters(id)

    {:noreply,
     socket
     |> assign(
       show: Admin.get_show_by_id(id),
       info: Entities.info(id, socket.assigns.selected),
       error: nil
     )
     |> put_flash(:info, "Shared identity details saved.")}
  end

  defp finish(socket, {:error, error}), do: {:noreply, assign(socket, error: error)}

  defp editable_fields, do: Entities.fields() -- [:sourced_achievements, :sourced_image]
end
