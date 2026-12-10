defmodule AwardsVoter.Context.EnrichmentJobs do
  @moduledoc """
  Persistent work and review state for background detail fetching.
  """

  import Ecto.Query
  import Ecto.Changeset
  require Logger

  alias AwardsVoter.Context.{Admin, Entities, EnrichmentPlan, ShowEnrichment}
  alias AwardsVoter.Context.Records.{Entity, Nomination}
  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.Tables.{EnrichmentItem, EnrichmentJob, ShowTable}
  alias AwardsVoter.Repo

  @active ~w(running paused)
  @lease_seconds 180
  @max_attempts 3

  def start(show_id, scope, kinds) do
    case Repo.transaction(fn -> start_locked(show_id, scope, kinds) end) do
      {:ok, job} ->
        notify(show_id)
        {:ok, job}

      {:error, message} ->
        {:error, message}
    end
  rescue
    error in DBConnection.ConnectionError ->
      Logger.error(
        "Could not start detail fetch for show #{show_id}: #{Exception.message(error)}"
      )

      {:error,
       "The database could not finish starting the fetch. Reload to check for an active fetch before retrying."}
  end

  defp start_locked(show_id, scope, kinds) do
    show = ShowTable.lock(show_id)
    if show == :not_found, do: Repo.rollback("The show no longer exists.")

    if Repo.exists?(
         from j in EnrichmentJob, where: j.show_id == ^show_id and j.status in ^@active
       ),
       do: Repo.rollback("This show already has an active detail fetch.")

    case EnrichmentPlan.build(show, scope, kinds) do
      {:error, message} -> Repo.rollback(message)
      {:ok, plan} -> insert_job(show, scope, kinds, plan)
    end
  end

  defp insert_job(show, scope, kinds, plan) do
    ids = Enum.map(plan.items, & &1.contestant_id)
    nominations = Map.new(Repo.all(from n in Nomination, where: n.id in ^ids), &{&1.id, &1})
    overrides = Map.new(nominations, fn {id, nomination} -> {id, nomination.overrides} end)

    job =
      Repo.insert!(%EnrichmentJob{
        show_id: show.id,
        status: if(plan.items == [], do: "completed", else: "running"),
        options: %{"kinds" => kinds, "scope" => encode_scope(scope), "overrides" => overrides},
        warnings: plan.warnings,
        snapshot: encode(show)
      })

    insert_items(job, show, kinds, plan.items, nominations)
    complete_if_finished(job)
    Repo.get!(EnrichmentJob, job.id)
  end

  defp insert_items(job, show, kinds, items, nominations) do
    entries =
      items
      |> Enum.with_index()
      |> Enum.map(fn {entry, index} ->
        nomination = Map.fetch!(nominations, entry.contestant_id)

        {index,
         %{entry | fields: Enum.reject(entry.fields, &suppressed?(nomination.overrides, &1))}}
      end)
      |> Enum.reject(fn {_index, entry} -> entry.fields == [] end)
      |> Enum.group_by(fn {_index, entry} ->
        {Map.fetch!(nominations, entry.contestant_id).entity_id, entry.source}
      end)
      |> Enum.sort_by(fn {_key, entries} -> entries |> hd() |> elem(0) end)

    entity_ids = Enum.map(entries, fn {{id, _}, _} -> id end) |> Enum.uniq()
    entities = Map.new(Repo.all(from e in Entity, where: e.id in ^entity_ids), &{&1.id, &1})

    game_ids =
      for {{entity_id, _}, [{_, entry} | _]} <- entries,
          kinds[entry.category_id] == "game" and Map.fetch!(entities, entity_id).kind == "unknown",
          uniq: true,
          do: entity_id

    if game_ids != [] do
      Repo.update_all(from(e in Entity, where: e.id in ^game_ids and e.kind == "unknown"),
        set: [kind: "game", updated_at: DateTime.utc_now()]
      )
    end

    contestants =
      Map.new(
        for category <- show.categories,
            contestant <- category.contestants,
            do: {contestant.id, contestant}
      )

    entries
    |> Enum.with_index()
    |> Enum.map(&item_attrs(&1, job.id, nominations, contestants, entities, game_ids))
    |> Enum.chunk_every(250)
    |> Enum.each(&Repo.insert_all(EnrichmentItem, &1))
  end

  defp item_attrs(
         {{{entity_id, _}, grouped}, index},
         job_id,
         nominations,
         contestants,
         entities,
         game_ids
       ) do
    [{_, entry} | _] = grouped
    nomination = Map.fetch!(nominations, entry.contestant_id)
    entity = Map.fetch!(entities, entity_id)
    kind = if entity_id in game_ids, do: "game", else: entity.kind
    contestant = Map.fetch!(contestants, entry.contestant_id)
    mismatch = entry.source in ["igdb-games", "game-trailers"] and kind not in ["unknown", "game"]
    time = DateTime.add(DateTime.utc_now(), index, :microsecond)

    %{
      id: Ecto.UUID.generate(),
      job_id: job_id,
      source: entry.source,
      category_id: entry.category_id,
      contestant_id: entry.contestant_id,
      entity_id: entity_id,
      base_revision_id: nomination.entity_revision_id,
      targets: Enum.map(grouped, fn {_, item} -> item.contestant_id end),
      fields: grouped |> Enum.flat_map(fn {_, item} -> item.fields end) |> Enum.uniq(),
      status: item_status(mismatch, entry.source, contestant.wiki_url),
      error:
        if(mismatch,
          do:
            "This game search does not match the confirmed #{kind} identity; correct the category type or identity."
        ),
      inserted_at: time,
      updated_at: time
    }
  end

  defp item_status(true, _source, _wiki_url), do: "skipped"
  defp item_status(false, "wikidata-awards", wiki_url) when wiki_url in [nil, ""], do: "waiting"

  defp item_status(false, "wikidata-awards", wiki_url) do
    if blank?(wiki_url), do: "waiting", else: "pending"
  end

  defp item_status(false, _source, _wiki_url), do: "pending"

  defp suppressed?(overrides, "image"),
    do: Map.has_key?(overrides, "image_url") and is_nil(overrides["image_url"])

  defp suppressed?(overrides, "achievements"),
    do:
      Map.has_key?(overrides, "sourced_achievements") and
        is_nil(overrides["sourced_achievements"])

  defp suppressed?(overrides, field),
    do: Map.has_key?(overrides, field) and is_nil(overrides[field])

  def latest(show_id) do
    Repo.one(
      from j in EnrichmentJob,
        where: j.show_id == ^show_id,
        order_by: [desc: j.inserted_at],
        limit: 1
    )
    |> load_items()
  end

  def history(show_id) do
    Repo.all(
      from j in EnrichmentJob, where: j.show_id == ^show_id, order_by: [desc: j.inserted_at]
    )
  end

  def get(show_id, job_id) do
    Repo.one(from j in EnrichmentJob, where: j.show_id == ^show_id and j.id == ^job_id)
    |> load_items()
  end

  def item(show_id, item_id) do
    case Ecto.UUID.cast(item_id) do
      {:ok, id} ->
        Repo.one(
          from i in EnrichmentItem,
            join: j in EnrichmentJob,
            on: i.job_id == j.id,
            where: i.id == ^id and j.show_id == ^show_id,
            select: {j, i}
        )

      :error ->
        nil
    end
  end

  def transition(show_id, job_id, action) when action in ~w(pause resume cancel retry discard) do
    result =
      Repo.transaction(fn ->
        show = ShowTable.lock(show_id)
        if show == :not_found, do: Repo.rollback("The show no longer exists.")

        job =
          Repo.one(
            from j in EnrichmentJob,
              where: j.id == ^job_id and j.show_id == ^show_id,
              lock: "FOR UPDATE"
          )

        if is_nil(job), do: Repo.rollback("The detail fetch no longer exists.")
        change_status(job, action)
      end)

    case result do
      {:ok, job} ->
        notify(show_id)
        {:ok, job}

      {:error, message} ->
        {:error, message}
    end
  end

  def transition(_, _, _), do: {:error, "Invalid detail fetch action."}

  defp change_status(%{status: "running"} = job, "pause"),
    do: Repo.update!(change(job, status: "paused"))

  defp change_status(%{status: "paused"} = job, "resume"),
    do: Repo.update!(change(job, status: "running"))

  defp change_status(%{status: status} = job, "cancel") when status in @active do
    Repo.update_all(
      from(i in EnrichmentItem,
        where: i.job_id == ^job.id and i.status in ["pending", "waiting"]
      ),
      set: [status: "skipped", error: "Cancelled by administrator."]
    )

    Repo.update!(change(job, status: "cancelled"))
  end

  defp change_status(job, "retry") when job.status in ["running", "paused", "completed"] do
    if job.status == "completed" and
         Repo.exists?(
           from j in EnrichmentJob, where: j.show_id == ^job.show_id and j.status in ^@active
         ),
       do: Repo.rollback("Another detail fetch is already active for this show.")

    failed =
      Repo.all(from i in EnrichmentItem, where: i.job_id == ^job.id and i.status == "failed")

    {count, _} =
      Repo.update_all(
        from(i in EnrichmentItem, where: i.job_id == ^job.id and i.status == "failed"),
        set: [status: "pending", attempts: 0, next_attempt_at: nil, error: nil]
      )

    if count == 0, do: Repo.rollback("There are no failed searches to retry.")

    for item <- failed, provider <- providers(item) do
      Repo.query!("DELETE FROM enrichment_provider_locks WHERE provider = $1", [
        "cooldown:" <> provider
      ])
    end

    Repo.update!(change(job, status: "running"))
  end

  defp change_status(job, "discard") when job.status in ["completed", "cancelled"] do
    if Repo.exists?(
         from i in EnrichmentItem, where: i.job_id == ^job.id and i.status == "running"
       ),
       do: Repo.rollback("Wait for the current request to finish before discarding this fetch.")

    Repo.delete!(job)
    :deleted
  end

  defp change_status(_, _),
    do: Repo.rollback("This action is not available for the current fetch.")

  def claim do
    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["awardsvoter-enrichment-claim"])
      now = DateTime.utc_now()
      recover_expired(now)

      if worker_busy?(now), do: nil, else: claim_next(now)
    end)
    |> case do
      {:ok, nil} ->
        nil

      {:ok, item} ->
        job = Repo.get!(EnrichmentJob, item.job_id)
        notify(job.show_id)
        item

      {:error, reason} ->
        raise "Could not claim enrichment work: #{inspect(reason)}"
    end
  end

  defp recover_expired(now) do
    Repo.update_all(
      from(i in EnrichmentItem,
        join: j in EnrichmentJob,
        on: j.id == i.job_id,
        where: i.status == "running" and i.lease_until < ^now and j.status in ^@active
      ),
      set: [status: "pending", lease_token: nil, lease_until: nil]
    )

    Repo.update_all(
      from(i in EnrichmentItem,
        join: j in EnrichmentJob,
        on: j.id == i.job_id,
        where: i.status == "running" and i.lease_until < ^now and j.status not in ^@active
      ),
      set: [
        status: "skipped",
        error: "Fetch stopped before this request completed.",
        lease_token: nil,
        lease_until: nil
      ]
    )
  end

  defp worker_busy?(now) do
    interval_ms = Application.get_env(:awards_voter, :enrichment_interval_ms, 3_000)
    earliest = DateTime.add(now, -interval_ms, :millisecond)

    recently_finished =
      interval_ms > 0 and
        Repo.exists?(
          from i in EnrichmentItem,
            where:
              i.status in ["done", "reviewed", "failed", "skipped"] and
                i.attempts > 0 and i.updated_at > ^earliest
        )

    recently_finished or Repo.exists?(from i in EnrichmentItem, where: i.status == "running")
  end

  defp claim_next(now) do
    blocked = MapSet.new(Enum.map(cooldowns(), & &1.provider))

    candidates =
      Repo.all(
        from i in EnrichmentItem,
          join: j in EnrichmentJob,
          on: j.id == i.job_id,
          where:
            i.status == "pending" and j.status == "running" and
              (is_nil(i.next_attempt_at) or i.next_attempt_at <= ^now),
          order_by: [asc: i.inserted_at, asc: i.id],
          select: {i.id, i.source, i.fields}
      )

    selected =
      Enum.find(candidates, fn {_id, source, fields} ->
        Enum.all?(
          providers(%{source: source, fields: fields}),
          &(not MapSet.member?(blocked, &1))
        )
      end)

    claim_candidate(selected, now)
  end

  defp claim_candidate(nil, _now), do: nil

  defp claim_candidate({id, _, _}, now) do
    next =
      Repo.one(
        from i in EnrichmentItem,
          where: i.id == ^id and i.status == "pending",
          lock: "FOR UPDATE SKIP LOCKED"
      )

    if next do
      Repo.update!(
        change(next,
          status: "running",
          lease_token: Ecto.UUID.generate(),
          lease_until: DateTime.add(now, @lease_seconds, :second),
          attempts: next.attempts + 1
        )
      )
    end
  end

  def renew(item) do
    {count, _} =
      Repo.update_all(
        from(i in EnrichmentItem,
          where: i.id == ^item.id and i.status == "running" and i.lease_token == ^item.lease_token
        ),
        set: [lease_until: DateTime.add(DateTime.utc_now(), @lease_seconds, :second)]
      )

    count == 1
  end

  def perform(item) do
    job = Repo.get!(EnrichmentJob, item.job_id)
    original = decode(job.snapshot)
    show = Admin.get_show_by_id(job.show_id)
    show = if match?(%Show{}, show), do: shared_subject(show, item), else: show

    with %Show{} <- show,
         :ok <- unchanged_identity(original, show, item),
         {:ok, plan} <-
           EnrichmentPlan.build(
             show,
             {:contestant, item.category_id, item.contestant_id},
             job.options["kinds"]
           ) do
      entry = Enum.find(plan.items, &(&1.source == item.source))
      fields = if entry, do: Enum.filter(entry.fields, &(&1 in item.fields)), else: []

      cond do
        fields == [] ->
          {:skipped, "The requested details are already populated or no longer applicable."}

        item.source == "wikidata-awards" and
            blank?(find_contestant(show, item.category_id, item.contestant_id).wiki_url) ->
          {:waiting, "Save an English Wikipedia link before fetching awards."}

        true ->
          fetch_item(item, show, fields, job.options["kinds"])
      end
    else
      :not_found -> {:skipped, "The show no longer exists."}
      {:error, message} -> {:skipped, message}
    end
  end

  defp fetch_item(item, show, fields, category_kinds) do
    Process.put(:durable_enrichment_cache, true)
    show = shared_subject(show, item)

    try do
      case ShowEnrichment.fetch(
             show,
             Admin.get_all_shows(),
             item.source,
             {:contestant, item.category_id, item.contestant_id},
             fn _, _ -> :ok end,
             durable_cache: true,
             only_missing: true,
             fields: fields,
             category_kinds: category_kinds
           ) do
        {:ok, preview} ->
          case preview_error(preview) do
            nil ->
              {:ok, show, preview, fields}

            message ->
              if ShowEnrichment.background_choices(preview, fields) == [] do
                {:error, message, retry_delay(preview)}
              else
                {:partial, show, preview, fields, message, retry_delay(preview)}
              end
          end

        {:error, %{message: message, retry_after: seconds}} ->
          {:error, message, seconds}

        {:error, message} ->
          {:error, message, nil}
      end
    after
      Process.delete(:durable_enrichment_cache)
    end
  end

  defp shared_subject(show, %{base_revision_id: nil}), do: show

  defp shared_subject(show, item) do
    nomination = Entities.nomination(item.contestant_id)

    revision =
      Repo.get!(AwardsVoter.Context.Records.EntityRevision, nomination.entity_revision_id)

    categories =
      Enum.map(show.categories, fn category ->
        contestants =
          Enum.map(category.contestants, fn contestant ->
            shared_contestant(contestant, item, revision)
          end)

        %{category | contestants: contestants}
      end)

    %{show | categories: categories}
  end

  defp shared_contestant(contestant, item, revision) do
    if contestant.id == item.contestant_id,
      do: struct(contestant, Entities.details(revision)),
      else: contestant
  end

  def finish(item, outcome) do
    result =
      Repo.transaction(fn ->
        job = Repo.one(from j in EnrichmentJob, where: j.id == ^item.job_id, lock: "FOR UPDATE")

        current =
          Repo.one(from i in EnrichmentItem, where: i.id == ^item.id, lock: "FOR UPDATE")

        if is_nil(job) or is_nil(current) or current.status != "running" or
             current.lease_token != item.lease_token do
          :stale
        else
          attrs = outcome_attrs(outcome, current, job)
          set_cooldown(current, outcome)
          Repo.update!(change(current, attrs))
          complete_if_finished(job)
          job.show_id
        end
      end)

    case result do
      {:ok, :stale} ->
        :stale

      {:ok, show_id} ->
        notify(show_id)
        :ok

      {:error, reason} ->
        raise "Could not checkpoint enrichment work: #{inspect(reason)}"
    end
  end

  defp outcome_attrs({:ok, show, preview, fields}, item, _job) do
    result_attrs(item, show, preview, fields) ++
      [status: "done", error: nil, next_attempt_at: nil, lease_token: nil, lease_until: nil]
  end

  defp outcome_attrs({:partial, show, preview, fields, message, delay}, item, job) do
    result_attrs(item, show, preview, fields) ++
      outcome_attrs({:error, message, delay}, item, job)
  end

  defp outcome_attrs({:waiting, message}, _item, job),
    do: [
      status: if(job.status == "cancelled", do: "skipped", else: "waiting"),
      error: message,
      lease_token: nil,
      lease_until: nil
    ]

  defp outcome_attrs({:skipped, message}, _item, _job),
    do: [status: "skipped", error: message, lease_token: nil, lease_until: nil]

  defp outcome_attrs({:error, message, delay}, item, job) do
    retry = job.status in @active and item.attempts < @max_attempts and retryable?(message)
    seconds = max(delay || 0, 15 * Integer.pow(2, item.attempts - 1))

    [
      status: if(retry, do: "pending", else: "failed"),
      error: message,
      next_attempt_at: if(retry, do: DateTime.add(DateTime.utc_now(), seconds, :second)),
      lease_token: nil,
      lease_until: nil
    ]
  end

  defp result_attrs(%{result: nil} = item, show, preview, fields),
    do: [
      snapshot: encode(show),
      result: encode(preview),
      fields: fields,
      draft: Map.delete(item.draft, "reviewed")
    ]

  defp result_attrs(item, _show, preview, fields) do
    old = decode(item.result)

    [
      snapshot: item.snapshot,
      result: encode(merge_preview(old, preview)),
      fields: Enum.uniq(item.fields ++ fields),
      draft: Map.delete(item.draft, "reviewed")
    ]
  end

  defp merge_preview(old, new) do
    [old_category] = old.categories
    [new_category] = new.categories
    [old_nominee] = old_category.contestants
    [new_nominee] = new_category.contestants

    nominee =
      old_nominee
      |> Map.merge(new_nominee)
      |> Map.put(:contestant, old_nominee.contestant)
      |> Map.put(:wiki_url, old_nominee.wiki_url || new_nominee.wiki_url)
      |> Map.put(:music, merge_candidates(old_nominee.music, new_nominee.music))
      |> merge_optional_candidates(:trailers, old_nominee, new_nominee)
      |> merge_achievements(old_nominee, new_nominee)

    category = %{new_category | category: old_category.category, contestants: [nominee]}
    %{new | categories: [category]}
  end

  defp merge_optional_candidates(result, key, old, new) do
    if Map.has_key?(old, key) or Map.has_key?(new, key),
      do: Map.put(result, key, merge_candidates(Map.get(old, key, []), Map.get(new, key, []))),
      else: result
  end

  defp merge_candidates(old, new), do: Enum.uniq_by(old ++ new, & &1.url)

  defp merge_achievements(result, old, new) do
    old_candidates = Map.get(old, :achievement) || []
    new_candidates = Map.get(new, :achievement) || []

    existing_facts =
      MapSet.new(for candidate <- old_candidates, fact <- candidate.facts, do: fact["source_id"])

    existing_images =
      MapSet.new(
        for candidate <- old_candidates,
            is_binary(Map.get(candidate, :image_url)),
            do: candidate.image_url
      )

    additional =
      Enum.flat_map(new_candidates, &new_achievement_parts(&1, existing_facts, existing_images))

    put_merged_achievements(result, old, new, old_candidates ++ additional)
  end

  defp new_achievement_parts(candidate, existing_facts, existing_images) do
    facts = Enum.reject(candidate.facts, &MapSet.member?(existing_facts, &1["source_id"]))
    image = Map.get(candidate, :image_url)
    keep_image = is_binary(image) and not MapSet.member?(existing_images, image)

    if facts != [] or keep_image do
      [
        candidate
        |> Map.put(:facts, facts)
        |> Map.put(:image_url, if(keep_image, do: image))
        |> Map.put(:image_source, if(keep_image, do: Map.get(candidate, :image_source)))
      ]
    else
      []
    end
  end

  defp put_merged_achievements(result, old, new, candidates) do
    if Map.has_key?(old, :achievement) or Map.has_key?(new, :achievement),
      do: Map.put(result, :achievement, if(candidates == [], do: nil, else: candidates)),
      else: result
  end

  defp preview_error(preview) do
    error =
      Enum.find_value(preview.categories, fn category ->
        Enum.find_value(category.contestants, & &1.error)
      end)

    if error in [
         nil,
         "No candidates found.",
         "No unique matching nominee was found on the source page."
       ],
       do: nil,
       else: error
  end

  defp retry_delay(%{achievement_state: %{retry_after: value}}) when is_integer(value), do: value
  defp retry_delay(%{trailer_state: %{retry_after: value}}) when is_integer(value), do: value

  defp retry_delay(%{music_state: %{blocked_until: value}}) when is_integer(value),
    do: max(div(value - System.monotonic_time(:millisecond) + 999, 1000), 0)

  defp retry_delay(_), do: nil

  defp retryable?(message) when is_binary(message) do
    lower = String.downcase(message)

    String.contains?(lower, [
      "http 429",
      "http 500",
      "http 502",
      "http 503",
      "http 504",
      "maxlag",
      "failed",
      "timeout",
      "timed out",
      "asked us to pause"
    ])
  end

  defp retryable?(_), do: false

  def cooldowns do
    Repo.query!(
      "SELECT provider, expires_at FROM enrichment_provider_locks WHERE provider LIKE 'cooldown:%' AND expires_at > now()",
      []
    ).rows
    |> Enum.map(fn [provider, expires_at] ->
      %{provider: String.replace_prefix(provider, "cooldown:", ""), expires_at: expires_at}
    end)
  end

  defp providers(%{source: "game-trailers"}), do: ["youtube"]
  defp providers(%{source: "igdb-games"}), do: ["igdb"]
  defp providers(%{source: "wikidata-awards"}), do: ["wikidata"]

  defp providers(%{source: "grammys-2027", fields: fields}),
    do: if("music" in fields, do: ["wikipedia", "apple"], else: ["wikipedia"])

  defp providers(_), do: ["wikipedia"]

  defp set_cooldown(item, {:partial, _, _, _, message, delay}),
    do: set_cooldown(item, {:error, message, delay})

  defp set_cooldown(item, {:error, message, delay}) when is_binary(message) do
    lower = String.downcase(message)

    seconds =
      cond do
        String.contains?(lower, [
          "not configured",
          "are required",
          "http 400",
          "http 401",
          "http 403",
          "http 404"
        ]) ->
          86_400

        String.contains?(lower, [
          "http 429",
          "http 500",
          "http 502",
          "http 503",
          "http 504",
          "maxlag",
          "request failed",
          "search failed"
        ]) ->
          max(delay || 0, 15 * Integer.pow(2, item.attempts - 1))

        true ->
          nil
      end

    if seconds do
      provider =
        cond do
          String.contains?(lower, "apple") -> "apple"
          String.contains?(lower, "wikipedia") -> "wikipedia"
          true -> hd(providers(item))
        end

      Repo.query!(
        """
        INSERT INTO enrichment_provider_locks (provider, token, expires_at)
        VALUES ($1, $2, now() + $3 * interval '1 second')
        ON CONFLICT (provider) DO UPDATE SET
          expires_at = GREATEST(enrichment_provider_locks.expires_at, EXCLUDED.expires_at)
        """,
        ["cooldown:" <> provider, Ecto.UUID.bingenerate(), seconds]
      )
    end
  end

  defp set_cooldown(_item, _outcome), do: :ok

  defp unchanged_identity(original, current, item) do
    with true <- same_show?(original, current),
         %{entity_id: entity_id} <- Entities.nomination(item.contestant_id),
         true <- entity_id == item.entity_id,
         old_category when not is_nil(old_category) <-
           Enum.find(original.categories, &(&1.id == item.category_id)),
         new_category when not is_nil(new_category) <-
           Enum.find(current.categories, &(&1.id == item.category_id)),
         old_nominee when not is_nil(old_nominee) <-
           find_contestant(original, item.category_id, item.contestant_id),
         new_nominee when not is_nil(new_nominee) <-
           find_contestant(current, item.category_id, item.contestant_id),
         true <- old_category.name == new_category.name and old_nominee.name == new_nominee.name do
      :ok
    else
      _ -> {:error, "The show, category or nominee changed; review and start a new fetch."}
    end
  end

  defp same_show?(old, new),
    do: old.name == new.name and old.family == new.family and old.subject_tags == new.subject_tags

  defp complete_if_finished(job) do
    outstanding =
      Repo.exists?(
        from i in EnrichmentItem,
          where: i.job_id == ^job.id and i.status in ["pending", "running", "waiting"]
      )

    if not outstanding and job.status in @active,
      do: Repo.update!(change(job, status: "completed"))
  end

  def wake_waiters(show_id) do
    show = Admin.get_show_by_id(show_id)

    if match?(%Show{}, show) do
      jobs =
        Repo.all(
          from j in EnrichmentJob,
            join: i in EnrichmentItem,
            on: i.job_id == j.id,
            where: j.show_id == ^show_id and j.status in ^@active and i.status == "waiting",
            distinct: true,
            select: j
        )

      Enum.each(jobs, &wake_job_waiters(&1, show))
    end

    notify(show_id)
  end

  defp wake_job_waiters(job, show) do
    original = decode(job.snapshot)

    waiting =
      Repo.all(from i in EnrichmentItem, where: i.job_id == ^job.id and i.status == "waiting")

    Enum.each(waiting, &wake_item(&1, original, show))

    {:ok, _} =
      Repo.transaction(fn ->
        current = Repo.one(from j in EnrichmentJob, where: j.id == ^job.id, lock: "FOR UPDATE")
        if current, do: complete_if_finished(current)
      end)
  end

  defp wake_item(item, original, show) do
    case unchanged_identity(original, show, item) do
      {:error, message} ->
        update_waiting(item, "skipped", message)

      :ok ->
        contestant = find_contestant(show, item.category_id, item.contestant_id)
        if not blank?(contestant.wiki_url), do: update_waiting(item, "pending", nil)
    end
  end

  defp update_waiting(item, status, message) do
    Repo.update_all(
      from(i in EnrichmentItem, where: i.id == ^item.id and i.status == "waiting"),
      set: [status: status, error: message]
    )
  end

  def wake_all_waiters do
    Repo.all(
      from j in EnrichmentJob,
        join: i in EnrichmentItem,
        on: i.job_id == j.id,
        where: j.status == "running" and i.status == "waiting",
        distinct: true,
        select: j.show_id
    )
    |> Enum.each(&wake_waiters/1)
  end

  def save_draft(show_id, item_id, selections, descriptions)
      when is_map(selections) and is_map(descriptions) do
    case item(show_id, item_id) do
      {_job, %{result: result} = item} when not is_nil(result) ->
        Repo.update!(
          change(item, draft: %{"selections" => selections, "descriptions" => descriptions})
        )

        :ok

      _ ->
        {:error, "This suggestion is no longer available."}
    end
  end

  def save_draft(_, _, _, _), do: {:error, "Invalid review draft."}

  def save_review(show_id, item_id, selections) when is_map(selections) do
    selections = Map.reject(selections, fn {_key, value} -> value == "" end)

    case item(show_id, item_id) do
      {_job, %{result: result} = item} when not is_nil(result) ->
        save_item_review(show_id, item, selections)

      _ ->
        {:error, "This suggestion is no longer available."}
    end
  end

  def save_review(_, _, _), do: {:error, "Invalid review selections."}

  defp save_item_review(show_id, item, selections) do
    case Repo.transaction(fn -> save_item_review_locked(item, selections) end) do
      {:ok, show} ->
        AwardsVoter.Context.Catalog.notify(show_id)
        wake_waiters(show_id)
        {:ok, show}

      {:error, message} ->
        {:error, message}
    end
  end

  defp save_item_review_locked(item, selections) do
    original = decode(item.snapshot)

    if ShowTable.lock(original.id) == :not_found,
      do: Repo.rollback("The show no longer exists.")

    case ShowEnrichment.shared_selection_details(
           original,
           decode(item.result),
           selections,
           item.fields
         ) do
      {:ok, attrs} ->
        check_override_conflicts!(item, attrs)

        case Entities.approve(original.id, item.contestant_id, attrs, item.base_revision_id) do
          {:ok, _} -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end

        current = Repo.one(from i in EnrichmentItem, where: i.id == ^item.id, lock: "FOR UPDATE")

        if is_nil(current) or current.result != item.result,
          do: Repo.rollback("This suggestion is no longer available.")

        status = if current.status == "done", do: "reviewed", else: current.status
        Repo.update!(change(current, status: status, draft: %{"reviewed" => true}))
        Admin.get_show_by_id(original.id)

      {:error, message} ->
        Repo.rollback(message)
    end
  end

  defp check_override_conflicts!(item, attrs) do
    job = Repo.get!(EnrichmentJob, item.job_id)
    baseline = decode(job.snapshot)

    case unchanged_identity(baseline, Admin.get_show_by_id(job.show_id), item) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end

    original_overrides = Map.fetch!(job.options["overrides"], item.contestant_id)
    nomination = Entities.nomination(item.contestant_id)

    if is_nil(nomination) or nomination.entity_id != item.entity_id,
      do: Repo.rollback("The linked nominee changed since fetching; review again.")

    Enum.each(attrs, fn {field, _value} ->
      key = Atom.to_string(field)

      if Map.fetch(nomination.overrides, key) != Map.fetch(original_overrides, key),
        do: Repo.rollback("The selected field changed since fetching; review again.")
    end)
  end

  def mark_reviewed(show_id, item_id) do
    case item(show_id, item_id) do
      {_job, %{result: result} = item} when not is_nil(result) ->
        mark_item_reviewed(show_id, item)

      _ ->
        {:error, "This suggestion is no longer available."}
    end
  end

  defp mark_item_reviewed(show_id, item) do
    case Repo.transaction(fn -> mark_reviewed_locked(item) end) do
      {:ok, _} ->
        notify(show_id)
        :ok

      {:error, message} ->
        {:error, message}
    end
  end

  defp mark_reviewed_locked(item) do
    current = Repo.one(from i in EnrichmentItem, where: i.id == ^item.id, lock: "FOR UPDATE")

    if is_nil(current) or current.result != item.result,
      do: Repo.rollback("This suggestion changed; review it again.")

    status = if current.status == "done", do: "reviewed", else: current.status
    Repo.update!(change(current, status: status, draft: Map.put(current.draft, "reviewed", true)))
  end

  defdelegate decode(value), to: AwardsVoter.Context.EnrichmentPayload
  defp encode(value), do: AwardsVoter.Context.EnrichmentPayload.encode(value)
  defp blank?(value), do: is_nil(value) or (is_binary(value) and String.trim(value) == "")

  defp find_contestant(show, category_id, contestant_id) do
    with category when not is_nil(category) <- Enum.find(show.categories, &(&1.id == category_id)) do
      Enum.find(category.contestants, &(&1.id == contestant_id))
    end
  end

  defp encode_scope(:show), do: "show"
  defp encode_scope({:category, id}), do: "category:" <> id

  defp encode_scope({:contestant, category_id, contestant_id}),
    do: "contestant:" <> category_id <> ":" <> contestant_id

  defp load_items(nil), do: nil

  defp load_items(job) do
    %{
      job
      | items:
          Repo.all(
            from i in EnrichmentItem,
              where: i.job_id == ^job.id,
              order_by: [asc: i.inserted_at, asc: i.id]
          )
    }
  end

  defp notify(show_id),
    do: Phoenix.PubSub.broadcast(AwardsVoter.PubSub, "enrichment:#{show_id}", :enrichment_changed)
end
