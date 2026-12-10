defmodule AwardsVoter.Context.Entities do
  @moduledoc "Approved identities and immutable detail snapshots shared by nominations."
  import Ecto.Query
  import Ecto.Changeset

  alias AwardsVoter.Context.Models.Contestant

  alias AwardsVoter.Context.Records.{
    CategoryRecord,
    Entity,
    EntityIdentifier,
    EntityRevision,
    Nomination
  }

  alias AwardsVoter.Repo
  alias AwardsVoter.Context.Tables.ShowTable

  @kinds ~w(person group organization game film tv recording album book unknown)
  @fields ~w(description image_url wiki_url youtube_url music_url music_label embed_url spotify_url metacritic_url billboard_stats sourced_achievements sourced_image)a
  def kinds, do: @kinds
  def fields, do: @fields

  def transaction(fun, opts \\ []) do
    Repo.transaction(
      fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["awardsvoter-catalog"])
        fun.()
      end,
      opts
    )
  end

  def details(%EntityRevision{} = revision), do: Map.take(revision, @fields)
  def details(%Contestant{} = contestant), do: Map.take(contestant, @fields)

  def effective(nomination, revision) do
    values =
      Enum.reduce(nomination.overrides, details(revision), fn {key, value}, acc ->
        case Enum.find(@fields, &(Atom.to_string(&1) == key)) do
          nil -> acc
          :sourced_achievements -> Map.put(acc, :sourced_achievements, value || [])
          field -> Map.put(acc, field, value)
        end
      end)

    case values do
      %{sourced_image: %{"image_url" => source_url}, image_url: image_url}
      when source_url != image_url ->
        Map.put(values, :sourced_image, nil)

      _ ->
        values
    end
  end

  def create_from(contestant, kind \\ nil) do
    kind = kind || inferred_kind(contestant)
    if kind not in @kinds, do: Repo.rollback("Choose a supported entity type.")
    identifiers = identifiers(contestant)

    matches =
      identifiers
      |> Enum.flat_map(fn attrs ->
        case Repo.get_by(EntityIdentifier, attrs) do
          nil -> []
          identifier -> [Repo.get!(Entity, identifier.entity_id)]
        end
      end)
      |> Enum.uniq_by(& &1.id)

    if length(matches) > 1,
      do: Repo.rollback("Saved provider identifiers disagree; resolve the entity identity.")

    matched = List.first(matches)

    if matched && matched.kind != kind,
      do: Repo.rollback("Saved provider identity has an incompatible type.")

    if matched do
      {matched, Repo.get!(EntityRevision, matched.current_revision_id)}
    else
      entity = Repo.insert!(%Entity{name: contestant.name, kind: kind})
      revision = insert_revision(entity, details(contestant), nil)
      entity = Repo.update!(change(entity, current_revision_id: revision.id))

      Enum.each(identifiers, fn attrs ->
        Repo.insert!(struct(EntityIdentifier, Map.put(attrs, :entity_id, entity.id)))
      end)

      {entity, revision}
    end
  end

  def insert_revision(entity, attrs, approved_at \\ DateTime.utc_now()) do
    attrs = Map.take(attrs, @fields)
    validate_details!(attrs)

    version =
      (Repo.one(
         from r in EntityRevision, where: r.entity_id == ^entity.id, select: max(r.version)
       ) || 0) + 1

    struct(
      EntityRevision,
      Map.merge(attrs, %{entity_id: entity.id, version: version, approved_at: approved_at})
    )
    |> Repo.insert!()
  end

  def nomination(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(Nomination, id)
      :error -> nil
    end
  end

  def info(show_id, nomination_id) do
    case scoped_nomination(show_id, nomination_id) do
      nil ->
        nil

      n ->
        entity = Repo.get!(Entity, n.entity_id)

        %{
          nomination: n,
          entity: entity,
          revision: Repo.get!(EntityRevision, n.entity_revision_id),
          revisions:
            Repo.all(
              from r in EntityRevision,
                where: r.entity_id == ^entity.id,
                order_by: [desc: r.version]
            ),
          affected: affected(show_id, entity.id),
          other_shows: other_shows(show_id, entity.id)
        }
    end
  end

  defp other_shows(show_id, entity_id) do
    Repo.all(
      from n in Nomination,
        join: c in CategoryRecord,
        on: c.id == n.category_id,
        join: s in ShowTable,
        on: s.id == c.show_id,
        join: r in EntityRevision,
        on: r.id == n.entity_revision_id,
        where:
          n.entity_id == ^entity_id and s.id != ^show_id and is_nil(s.archived_at) and
            is_nil(c.archived_at) and is_nil(n.archived_at),
        order_by: s.name,
        select: %{id: s.id, name: s.name, revision: r.version}
    )
    |> Enum.uniq_by(& &1.id)
  end

  def apply_to_shows(show_id, nomination_id, revision_id, show_ids) when is_list(show_ids) do
    transaction(fn ->
      n = scoped_nomination(show_id, nomination_id) || Repo.rollback("Nomination not found.")
      allowed = other_shows(show_id, n.entity_id) |> Enum.map(& &1.id)

      if show_ids == [] or Enum.any?(show_ids, &(&1 not in allowed)),
        do: Repo.rollback("Choose linked, active shows to update.")

      Enum.each(Enum.uniq(show_ids), fn id ->
        apply_other_show!(id, n.entity_id, revision_id)
      end)
    end)
  end

  def search(query) when is_binary(query) do
    query = String.trim(query)

    if query == "",
      do: [],
      else:
        Repo.all(
          from e in Entity,
            where: ilike(e.name, ^("%" <> query <> "%")),
            order_by: e.name,
            limit: 30
        )
  end

  defp apply_other_show!(show_id, entity_id, revision_id) do
    target = hd(affected(show_id, entity_id))

    case apply_revision(show_id, target.id, revision_id) do
      {:ok, _} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  def affected(show_id, entity_id) do
    Repo.all(
      from n in Nomination,
        join: c in CategoryRecord,
        on: n.category_id == c.id,
        where:
          c.show_id == ^show_id and n.entity_id == ^entity_id and is_nil(n.archived_at) and
            is_nil(c.archived_at),
        order_by: [c.position, n.position],
        select: %{id: n.id, category: c.name, name: n.display_name}
    )
  end

  def approve(show_id, nomination_id, attrs, expected_revision_id) do
    transaction(fn ->
      n = scoped_nomination(show_id, nomination_id) || Repo.rollback("Nomination not found.")

      original =
        get_by_id(EntityRevision, expected_revision_id) ||
          Repo.rollback("Original revision not found.")

      if original.entity_id != n.entity_id,
        do: Repo.rollback("The linked identity changed; review again.")

      attrs = normalize_attrs!(attrs)
      entity = resolve_approved_identity!(show_id, n, attrs)
      n = Repo.get!(Nomination, n.id)
      pinned = Repo.get!(EntityRevision, n.entity_revision_id)
      current = Repo.get!(EntityRevision, entity.current_revision_id)
      selected = merge_approved!(details(original), details(pinned), attrs)

      revision =
        if selected == details(pinned), do: pinned, else: insert_revision(entity, selected)

      canonical = merge_approved!(details(original), details(current), attrs)

      default =
        cond do
          canonical == details(current) -> current
          canonical == selected -> revision
          true -> insert_revision(entity, canonical)
        end

      Repo.update!(
        change(entity, current_revision_id: default.id, lock_version: entity.lock_version + 1)
      )

      ids = Enum.map(affected(show_id, entity.id), & &1.id)

      Repo.update_all(from(n in Nomination, where: n.id in ^ids),
        set: [entity_revision_id: revision.id, updated_at: DateTime.utc_now()],
        inc: [lock_version: 1]
      )

      add_identifiers!(entity, struct(Contestant, Map.put(canonical, :name, entity.name)))
      revision
    end)
  end

  def link(show_id, nomination_ids, entity_id) when is_list(nomination_ids) do
    transaction(fn ->
      entity = get_by_id(Entity, entity_id) || Repo.rollback("Entity not found.")
      if nomination_ids == [], do: Repo.rollback("Select at least one nomination to link.")
      existing = List.first(affected(show_id, entity.id))

      revision_id =
        if existing,
          do: Repo.get!(Nomination, existing.id).entity_revision_id,
          else: entity.current_revision_id

      revision = Repo.get!(EntityRevision, revision_id)

      Enum.each(nomination_ids, fn id ->
        n = scoped_nomination(show_id, id) || Repo.rollback("Nomination not found in this show.")
        old = effective(n, Repo.get!(EntityRevision, n.entity_revision_id))
        overrides = Map.merge(preserving_overrides(old, details(revision)), n.overrides)

        Repo.update!(
          change(n,
            entity_id: entity.id,
            entity_revision_id: revision.id,
            overrides: overrides,
            lock_version: n.lock_version + 1
          )
        )
      end)

      entity
    end)
  end

  def create_and_link(show_id, nomination_id, kind) do
    transaction(fn ->
      n = scoped_nomination(show_id, nomination_id) || Repo.rollback("Nomination not found.")
      if kind not in @kinds, do: Repo.rollback("Choose a supported entity type.")
      entity = Repo.insert!(%Entity{name: n.display_name, kind: kind})
      {attrs, associations} = separate_details(n, kind)
      revision = insert_revision(entity, attrs)
      entity = Repo.update!(change(entity, current_revision_id: revision.id))

      Repo.update!(
        change(n,
          entity_id: entity.id,
          entity_revision_id: revision.id,
          overrides: %{},
          associations: associations,
          lock_version: n.lock_version + 1
        )
      )

      add_identifiers!(entity, struct(Contestant, Map.put(attrs, :name, entity.name)))
      entity
    end)
  end

  def apply_revision(show_id, nomination_id, revision_id) do
    transaction(fn ->
      n = scoped_nomination(show_id, nomination_id) || Repo.rollback("Nomination not found.")
      revision = get_by_id(EntityRevision, revision_id) || Repo.rollback("Revision not found.")

      if revision.entity_id != n.entity_id,
        do: Repo.rollback("This revision belongs to another entity.")

      ids = Enum.map(affected(show_id, n.entity_id), & &1.id)

      Repo.update_all(from(n in Nomination, where: n.id in ^ids),
        set: [entity_revision_id: revision.id, updated_at: DateTime.utc_now()],
        inc: [lock_version: 1]
      )

      revision
    end)
  end

  defp separate_details(n, kind) do
    old = Repo.get!(Entity, n.entity_id)

    if old.kind in ["unknown", kind] do
      {effective(n, Repo.get!(EntityRevision, n.entity_revision_id)), n.associations}
    else
      association = %{
        "role" => "previous_identity",
        "entity_id" => n.entity_id,
        "entity_revision_id" => n.entity_revision_id,
        "context" => %{"previous_overrides" => n.overrides}
      }

      {details(%Contestant{}), n.associations ++ [association]}
    end
  end

  def set_context(show_id, nomination_id, associations, overrides) do
    transaction(fn ->
      n = scoped_nomination(show_id, nomination_id) || Repo.rollback("Nomination not found.")
      validate_associations!(associations)
      attrs = normalize_attrs!(overrides)
      values = Map.merge(details(Repo.get!(EntityRevision, n.entity_revision_id)), attrs)
      validate_details!(values)

      Repo.update!(
        change(n,
          associations: associations,
          overrides: Map.new(attrs, fn {k, v} -> {Atom.to_string(k), v} end),
          lock_version: n.lock_version + 1
        )
      )
    end)
  end

  def preserving_overrides(old, base) do
    for {field, value} <- old,
        value not in [nil, "", []],
        value != Map.get(base, field),
        into: %{},
        do: {Atom.to_string(field), value}
  end

  def pinned_revision(show_id, entity) do
    case List.first(affected(show_id, entity.id)) do
      nil -> Repo.get!(EntityRevision, entity.current_revision_id)
      first -> Repo.get!(EntityRevision, Repo.get!(Nomination, first.id).entity_revision_id)
    end
  end

  defp scoped_nomination(show_id, id) do
    if match?({:ok, _}, Ecto.UUID.cast(id)) and match?({:ok, _}, Ecto.UUID.cast(show_id)) do
      Repo.one(
        from n in Nomination,
          join: c in CategoryRecord,
          on: n.category_id == c.id,
          where:
            n.id == ^id and c.show_id == ^show_id and is_nil(c.archived_at) and
              is_nil(n.archived_at)
      )
    end
  end

  defp get_by_id(schema, id) do
    if match?({:ok, _}, Ecto.UUID.cast(id)), do: Repo.get(schema, id)
  end

  defp normalize_attrs!(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} ->
      field =
        Enum.find(@fields, &(to_string(&1) == to_string(key))) ||
          Repo.rollback("Unknown detail field.")

      {field, value}
    end)
  end

  defp normalize_attrs!(_), do: Repo.rollback("Details must be an object.")

  defp merge_approved!(original, current, attrs) do
    Enum.reduce(attrs, current, fn
      {:sourced_achievements, incoming}, acc ->
        additions = (incoming || []) -- original.sourced_achievements

        merged =
          merge_facts!(original.sourced_achievements, current.sourced_achievements, additions)

        Map.put(acc, :sourced_achievements, merged)

      {field, value}, acc ->
        old = Map.get(original, field)
        now = Map.get(current, field)

        if now != old and now != value,
          do: Repo.rollback("Shared details changed; review them again.")

        Map.put(acc, field, value)
    end)
  end

  defp validate_details!(attrs) do
    cs =
      Contestant.changeset(
        %Contestant{name: "Identity"},
        Map.put(attrs, :sourced_achievements, Map.get(attrs, :sourced_achievements) || [])
      )

    if not cs.valid?, do: Repo.rollback("Invalid shared detail or source metadata.")
  end

  defp merge_facts!(original, current, additions) do
    Enum.reduce(additions, current, fn fact, facts ->
      matching = &same_fact?(&1, fact)
      old = Enum.find(original, matching)
      now = Enum.find(facts, matching)

      if now != old and now != fact,
        do: Repo.rollback("An achievement changed; review it again.")

      Enum.reject(facts, matching) ++ [fact]
    end)
  end

  defp same_fact?(left, right),
    do:
      Map.take(left, ["provider", "metric", "source_id"]) ==
        Map.take(right, ["provider", "metric", "source_id"])

  defp validate_associations!(associations) when is_list(associations) do
    Enum.each(associations, fn association ->
      with %{"role" => role, "entity_id" => entity_id, "entity_revision_id" => revision_id} <-
             association,
           true <- is_binary(role) and String.trim(role) != "",
           {:ok, _} <- Ecto.UUID.cast(entity_id),
           {:ok, _} <- Ecto.UUID.cast(revision_id),
           %EntityRevision{entity_id: ^entity_id} <- Repo.get(EntityRevision, revision_id),
           true <- is_map(Map.get(association, "context", %{})) do
        :ok
      else
        _ ->
          Repo.rollback(
            "An association must reference an entity and one of its revisions, with a role and optional context object."
          )
      end
    end)
  end

  defp validate_associations!(_), do: Repo.rollback("Associations must be a JSON array.")

  defp inferred_kind(contestant) do
    case Enum.find(identifiers(contestant), &(&1.provider in ["igdb", "tmdb"])) do
      %{namespace: "game"} -> "game"
      %{namespace: "movie"} -> "film"
      %{namespace: "tv"} -> "tv"
      _ -> "unknown"
    end
  end

  defp identifiers(contestant) do
    sources =
      (contestant.sourced_achievements || []) ++
        if(is_map(contestant.sourced_image), do: [contestant.sourced_image], else: [])

    sources
    |> Enum.flat_map(&provider_identifiers/1)
    |> Enum.uniq()
  end

  defp add_identifiers!(entity, contestant) do
    Enum.each(identifiers(contestant), fn attrs ->
      existing = Repo.get_by(EntityIdentifier, attrs)

      cond do
        is_nil(existing) ->
          Repo.insert!(struct(EntityIdentifier, Map.put(attrs, :entity_id, entity.id)))

        existing.entity_id == entity.id ->
          :ok

        true ->
          Repo.rollback(
            "This provider identity is already linked to another entity; resolve the identity first."
          )
      end
    end)
  end

  defp provider_identifiers(source) do
    case Regex.run(~r/^(IGDB|TMDB):(game|movie|tv):(\d+):/, source["source_id"] || "") do
      [_, provider, namespace, id] ->
        [%{provider: String.downcase(provider), namespace: namespace, external_id: id}]

      _ ->
        wikidata_identifier(source)
    end
  end

  defp wikidata_identifier(%{"provider" => "Wikidata", "source_id" => source_id}) do
    case Regex.run(~r/^(Q[1-9]\d*):P(?:166|1411):Q[1-9]\d*$/, source_id) do
      [_, id] -> [%{provider: "wikidata", namespace: "item", external_id: id}]
      _ -> []
    end
  end

  defp wikidata_identifier(_), do: []

  defp resolve_approved_identity!(show_id, nomination, attrs) do
    entity = Repo.get!(Entity, nomination.entity_id)
    candidate = struct(Contestant, Map.put(attrs, :name, entity.name))
    inferred = inferred_kind(candidate)
    kind = if entity.kind == "unknown", do: inferred, else: entity.kind

    matches =
      identifiers(candidate)
      |> Enum.flat_map(fn identifier ->
        case Repo.get_by(EntityIdentifier, identifier) do
          nil -> []
          found -> [found.entity_id]
        end
      end)
      |> Enum.uniq()

    case matches do
      [] ->
        Repo.update!(change(entity, kind: kind))

      [id] when id == entity.id ->
        Repo.update!(change(entity, kind: kind))

      [id] ->
        link_to_known!(show_id, entity, Repo.get!(Entity, id), kind, attrs)

      _ ->
        Repo.rollback("Selected provider identities disagree; resolve the identity first.")
    end
  end

  defp clear_link_conflicts!(original, attrs) do
    nomination = Repo.get!(Nomination, original.id)

    inherited =
      attrs
      |> Map.keys()
      |> Enum.map(&Atom.to_string/1)
      |> Enum.reject(&Map.has_key?(original.overrides, &1))

    Repo.update!(change(nomination, overrides: Map.drop(nomination.overrides, inherited)))
  end

  defp link_to_known!(show_id, entity, target, kind, attrs) do
    if kind == "unknown" or kind != target.kind,
      do: Repo.rollback("Confirm the compatible subject type and link this identity first.")

    ids = Enum.map(affected(show_id, entity.id), & &1.id)
    originals = Repo.all(from n in Nomination, where: n.id in ^ids)

    case link(show_id, ids, target.id) do
      {:ok, linked} ->
        Enum.each(originals, &clear_link_conflicts!(&1, attrs))
        linked

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end
end
