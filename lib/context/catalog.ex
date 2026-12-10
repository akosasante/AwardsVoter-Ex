defmodule AwardsVoter.Context.Catalog do
  @moduledoc "Normalized storage and ordered presentation of shows and nominations."
  import Ecto.Query
  import Ecto.Changeset
  alias AwardsVoter.Context.Entities
  alias AwardsVoter.Context.Models.{Show, Category, Contestant}
  alias AwardsVoter.Context.Records.{CategoryRecord, EntityRevision, Nomination}
  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Repo

  @show_fields ~w(name family subject_tags description)a

  def shows do
    Repo.all(from s in ShowTable, where: is_nil(s.archived_at), order_by: s.inserted_at)
    |> present_shows()
  end

  def show(id, include_archived \\ false) do
    if match?({:ok, _}, Ecto.UUID.cast(id)) do
      case Repo.get(ShowTable, id) do
        nil -> :not_found
        %{archived_at: archived} when not is_nil(archived) and not include_archived -> :not_found
        record -> hd(present_shows([record], include_archived))
      end
    else
      :not_found
    end
  end

  def lock_show(id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["awardsvoter-catalog"])

    case Repo.one(
           from s in ShowTable, where: s.id == ^id and is_nil(s.archived_at), lock: "FOR UPDATE"
         ) do
      nil -> :not_found
      record -> hd(present_shows([record]))
    end
  end

  def present_shows(records, include_archived \\ false) do
    ids = Enum.map(records, & &1.id)

    categories =
      Repo.all(
        from c in CategoryRecord,
          where: c.show_id in ^ids and (^include_archived or is_nil(c.archived_at)),
          order_by: [c.position, c.id]
      )

    category_ids = Enum.map(categories, & &1.id)

    nominees =
      Repo.all(
        from n in Nomination,
          join: r in EntityRevision,
          on: r.id == n.entity_revision_id,
          where: n.category_id in ^category_ids and (^include_archived or is_nil(n.archived_at)),
          order_by: [n.position, n.id],
          select: {n, r}
      )

    contestants = Map.new(nominees, fn {n, r} -> {n.id, contestant(n, r)} end)
    grouped = Enum.group_by(nominees, fn {n, _r} -> n.category_id end)

    category_models =
      Enum.map(categories, fn c ->
        {c.show_id,
         %Category{
           id: c.id,
           name: c.name,
           description: c.description,
           contestants:
             Enum.map(Map.get(grouped, c.id, []), fn {n, _r} -> Map.fetch!(contestants, n.id) end),
           winner: Map.get(contestants, c.winner_nomination_id)
         }}
      end)

    Enum.map(records, fn s ->
      attrs = Map.take(s, @show_fields)

      struct(
        Show,
        Map.merge(attrs, %{
          id: s.id,
          published?: s.published,
          voting_enabled?: s.voting_enabled,
          air_datetime:
            if(s.air_datetime, do: Calendar.strftime(s.air_datetime, "%Y-%m-%dT%H:%M")),
          categories: for({show_id, c} <- category_models, show_id == s.id, do: c)
        })
      )
    end)
  end

  def contestant(n, revision) do
    struct(
      Contestant,
      Map.merge(Entities.effective(n, revision), %{
        id: n.id,
        name: n.display_name
      })
    )
  end

  def save_shows(shows) do
    case Entities.transaction(fn ->
           Enum.each(shows, &persist_entry!/1)
         end) do
      {:ok, _} ->
        Enum.each(shows, fn {id, _} -> notify(id) end)
        :ok

      {:error, reason} ->
        raise "Could not save show: #{inspect(reason)}"
    end
  end

  def save_changes(original, updated) do
    case Entities.transaction(fn -> persist_changes!(original, updated) end) do
      {:ok, _} ->
        notify(original.id)
        :ok

      {:error, error} ->
        {:error, error}
    end
  end

  defp persist_entry!({id, model}) do
    if id != model.id, do: Repo.rollback("Show ID does not match.")
    persist_show(model)
  end

  defp persist_changes!(original, updated) do
    current = lock_show(original.id)
    if current == :not_found, do: Repo.rollback("This show no longer exists.")
    persist_show(merge_model(original, current, updated))
  end

  def persist_show(%Show{} = model) do
    model = Show.add_id(model)
    if not Show.to_changeset(model).valid?, do: Repo.rollback("Invalid show details.")
    record = Repo.get(ShowTable, model.id) || %ShowTable{id: model.id}

    attrs =
      Map.merge(Map.take(model, @show_fields), %{
        published: model.published?,
        voting_enabled: model.voting_enabled?,
        air_datetime: datetime!(model.air_datetime),
        archived_at: nil
      })

    record |> change(attrs) |> Repo.insert_or_update!()
    existing = Repo.all(from c in CategoryRecord, where: c.show_id == ^model.id)
    active_ids = Enum.map(model.categories, & &1.id)
    archive_missing(CategoryRecord, Enum.map(existing, & &1.id), active_ids)

    Enum.each(Enum.with_index(model.categories), fn {category, position} ->
      persist_category(model.id, category, position)
    end)

    model
  end

  defp persist_category(show_id, category, position) do
    record =
      Repo.get(CategoryRecord, category.id) || %CategoryRecord{id: category.id, show_id: show_id}

    if record.show_id != show_id, do: Repo.rollback("Category belongs to another show.")

    record =
      record
      |> change(%{
        name: category.name,
        description: category.description,
        position: position,
        archived_at: nil
      })
      |> Repo.insert_or_update!()

    ids = Repo.all(from n in Nomination, where: n.category_id == ^category.id, select: n.id)
    archive_missing(Nomination, ids, Enum.map(category.contestants, & &1.id))

    Enum.each(Enum.with_index(category.contestants), fn {contestant, position} ->
      persist_nomination(show_id, category.id, contestant, position)
    end)

    winner = if category.winner, do: category.winner.id

    if winner && not Enum.any?(category.contestants, &(&1.id == winner)),
      do: Repo.rollback("Winner must be a nomination in this category.")

    Repo.update!(change(record, winner_nomination_id: winner))
  end

  defp persist_nomination(show_id, category_id, contestant, position) do
    record = Repo.get(Nomination, contestant.id)
    new? = is_nil(record)

    if record && record.category_id != category_id,
      do: Repo.rollback("Nomination belongs to another category.")

    {record, revision} =
      if record do
        {record, Repo.get!(EntityRevision, record.entity_revision_id)}
      else
        {entity, _revision} = Entities.create_from(contestant)
        revision = Entities.pinned_revision(show_id, entity)

        {%Nomination{
           id: contestant.id,
           category_id: category_id,
           entity_id: entity.id,
           entity_revision_id: revision.id
         }, revision}
      end

    old = Entities.effective(record, revision)
    supplied = Entities.details(contestant)

    overrides =
      Enum.reduce(supplied, record.overrides, fn {field, value}, acc ->
        key = Atom.to_string(field)

        cond do
          new? and value in [nil, "", []] -> acc
          value == Map.get(old, field) -> acc
          value == Map.get(Entities.details(revision), field) -> Map.delete(acc, key)
          true -> Map.put(acc, key, value)
        end
      end)

    record
    |> change(%{
      display_name: contestant.name,
      position: position,
      overrides: overrides,
      archived_at: nil
    })
    |> Repo.insert_or_update!()
  end

  defp archive_missing(module, existing, active) do
    ids = existing -- active

    if ids != [],
      do:
        Repo.update_all(from(r in module, where: r.id in ^ids),
          set: [archived_at: DateTime.utc_now()]
        )
  end

  def archive_show(id) do
    case Entities.transaction(fn -> archive_record(id) end) do
      {:ok, _} ->
        notify(id)
        :ok

      {:error, reason} ->
        raise "Could not archive show: #{inspect(reason)}"
    end
  end

  defp archive_record(id) do
    case Repo.get(ShowTable, id) do
      nil -> :ok
      record -> Repo.update!(change(record, archived_at: DateTime.utc_now()))
    end
  end

  defp datetime!(value) when value in [nil, ""], do: nil

  defp datetime!(value) do
    value = if String.length(value) == 16, do: value <> ":00Z", else: value

    case DateTime.from_iso8601(value) do
      {:ok, datetime, _} -> %{datetime | microsecond: {elem(datetime.microsecond, 0), 6}}
      _ -> Repo.rollback("Invalid show air time.")
    end
  end

  defp merge_model(original, current, updated) do
    fields = Map.keys(Map.from_struct(updated)) -- [:__meta__, :categories, :contestants, :winner]

    attrs =
      Enum.reduce(fields, %{}, fn key, acc ->
        old = Map.get(original, key)
        new = Map.get(updated, key)
        now = Map.get(current, key)

        if new != old and now != old and now != new,
          do: Repo.rollback("This field changed in another session; reload before saving.")

        Map.put(acc, key, if(new == old, do: now, else: new))
      end)

    merged = struct(current, attrs)

    cond do
      match?(%Show{}, merged) ->
        %{
          merged
          | categories:
              merge_children(original.categories, current.categories, updated.categories)
        }

      match?(%Category{}, merged) ->
        winner = if updated.winner == original.winner, do: current.winner, else: updated.winner

        %{
          merged
          | contestants:
              merge_children(original.contestants, current.contestants, updated.contestants),
            winner: winner
        }

      true ->
        merged
    end
  end

  defp merge_children(original, current, updated) do
    original_by_id = Map.new(original, &{&1.id, &1})
    current_by_id = Map.new(current, &{&1.id, &1})
    updated_by_id = Map.new(updated, &{&1.id, &1})

    Enum.each(original, fn old ->
      if not Map.has_key?(updated_by_id, old.id) and
           Map.get(current_by_id, old.id) not in [nil, old],
         do: Repo.rollback("An item changed while it was being removed; reload before saving.")
    end)

    merged =
      Enum.map(updated, fn new ->
        merge_child(Map.get(original_by_id, new.id), Map.get(current_by_id, new.id), new)
      end)

    merged ++
      Enum.reject(
        current,
        &(Map.has_key?(original_by_id, &1.id) or Map.has_key?(updated_by_id, &1.id))
      )
  end

  defp merge_child(nil, nil, new), do: new
  defp merge_child(nil, same, same), do: same
  defp merge_child(nil, _now, _new), do: Repo.rollback("An item with this ID already exists.")

  defp merge_child(_old, nil, _new),
    do: Repo.rollback("An item was removed; reload before saving.")

  defp merge_child(old, now, new), do: merge_model(old, now, new)

  def set_winner(show_id, category_id, nomination_id) do
    result =
      Entities.transaction(fn -> set_winner_locked(show_id, category_id, nomination_id) end)

    if match?({:ok, _}, result), do: notify(show_id)
    result
  end

  defp set_winner_locked(show_id, category_id, nomination_id) do
    show = lock_show(show_id)
    if show == :not_found, do: Repo.rollback("Show not found.")
    category = Enum.find(show.categories, &(&1.id == category_id))

    if is_nil(category) or not Enum.any?(category.contestants, &(&1.id == nomination_id)),
      do: Repo.rollback("Choose an active nominee from this category.")

    Repo.get!(CategoryRecord, category_id)
    |> change(winner_nomination_id: nomination_id)
    |> Repo.update!()

    show(show_id)
  end

  def notify(id),
    do: AwardsVoter.Web.Endpoint.broadcast!("show:#{id}", "show_access_changed", %{})
end
