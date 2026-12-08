defmodule AwardsVoter.Context.ShowEnrichment do
  @moduledoc """
  Generates reviewable suggestions and saves only explicitly approved fields.
  """

  import Ecto.Query
  import Ecto.Changeset

  alias AwardsVoter.Context.{
    IgdbAchievements,
    MusicSearch,
    MusicSearchCache,
    NominationImport,
    TmdbAchievements,
    WikidataAchievements,
    WikipediaBoxOffice,
    YouTubeSearch
  }

  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Repo

  @music_request_limit 10
  @music_interval_ms 3_000
  @trailer_request_limit 10
  @achievement_nominee_limit 10

  def achievement_sources do
    %{
      "wikidata-awards" => %{
        name: "Awards and nominations (Wikidata)",
        url: "https://www.wikidata.org",
        type: :achievement,
        provider: :wikidata
      },
      "tmdb-movie" => %{
        name: "Film statistics (TMDB)",
        url: "https://www.themoviedb.org",
        type: :achievement,
        provider: :tmdb_movie
      },
      "tmdb-tv" => %{
        name: "TV statistics (TMDB)",
        url: "https://www.themoviedb.org",
        type: :achievement,
        provider: :tmdb_tv
      },
      "igdb-games" => %{
        name: "Game ratings (IGDB)",
        url: "https://www.igdb.com",
        type: :achievement,
        provider: :igdb
      }
    }
  end

  def trailer_sources do
    %{
      "movie-trailers" => %{
        name: "Movie trailers (YouTube)",
        medium: :movie,
        url: "https://www.youtube.com",
        type: :trailer
      },
      "game-trailers" => %{
        name: "Game trailers (YouTube)",
        medium: :game,
        url: "https://www.youtube.com",
        type: :trailer
      }
    }
  end

  def fetch(show, shows, source_key, scope, progress \\ fn _, _ -> :ok end, opts \\ [])

  def fetch(show, _shows, source_key, scope, progress, _opts)
      when source_key in ["wikidata-awards", "tmdb-movie", "tmdb-tv", "igdb-games"] do
    with {:ok, categories} <- scope_categories(show, scope) do
      total = length(categories)

      {results, count} =
        categories
        |> Enum.with_index(1)
        |> Enum.map_reduce(0, fn {category, index}, count ->
          progress.(index, total)

          {nominees, count} = achievement_nominees(category, scope, count, source_key)

          {%{category: category, descriptions: [], source_missing: false, contestants: nominees},
           count}
        end)

      {:ok,
       %{
         source: Map.fetch!(achievement_sources(), source_key),
         categories: results,
         music_state: initial_state(),
         achievement_count: count
       }}
    end
  end

  def fetch(show, _shows, source_key, scope, progress, opts)
      when source_key in ["movie-trailers", "game-trailers"] do
    with {:ok, categories} <- scope_categories(show, scope) do
      source = Map.fetch!(trailer_sources(), source_key)
      total = length(categories)

      {results, state} =
        categories
        |> Enum.with_index(1)
        |> Enum.map_reduce(
          %{
            requests: 0,
            cache_hits: 0,
            saved_hits: 0,
            error: nil,
            skipped: 0,
            search_saved: Keyword.get(opts, :search_saved_trailers, false)
          },
          fn {category, index}, state ->
            progress.(index, total)

            trailer_category(show, category, scope, source.medium, state)
          end
        )

      {:ok,
       %{source: source, categories: results, music_state: initial_state(), trailer_state: state}}
    end
  end

  def fetch(show, shows, source_key, scope, progress, _opts) do
    with {:ok, categories} <- scope_categories(show, scope),
         {:ok, nominations} <- fetcher().fetch(source_key) do
      total = length(categories)

      {results, state} =
        categories
        |> Enum.with_index(1)
        |> Enum.map_reduce(initial_state(), fn {category, index}, state ->
          progress.(index, total)
          source_category = unique_named(nominations.categories, category.name)

          category_result(
            category,
            source_category,
            show,
            shows,
            nominations.source,
            scope,
            state
          )
        end)

      {:ok, %{source: nominations.source, categories: results, music_state: state}}
    end
  end

  defp achievement_nominee(contestant, count, source_key) do
    base = %{
      contestant: contestant,
      wiki_url: nil,
      music: [],
      music_note: nil,
      pending_searches: [],
      error: nil,
      achievement: nil
    }

    cond do
      source_key == "wikidata-awards" and
          (is_nil(contestant.wiki_url) or contestant.wiki_url == "") ->
        {%{
           base
           | error: "Save an English Wikipedia article link before fetching Wikidata awards."
         }, count}

      count >= @achievement_nominee_limit ->
        {%{
           base
           | error:
               "Skipped: this fetch reached the 10-nominee limit. Fetch a smaller scope to continue."
         }, count}

      true ->
        case fetch_achievements(contestant, source_key) do
          {:ok, []} -> {%{base | error: "No candidates found."}, count + 1}
          {:ok, achievements} -> {%{base | achievement: achievements}, count + 1}
          {:error, message} -> {%{base | error: message}, count + 1}
        end
    end
  end

  defp fetch_achievements(contestant, "wikidata-awards") do
    provider = Application.get_env(:awards_voter, :wikidata_achievements, WikidataAchievements)

    case provider.fetch(contestant.wiki_url) do
      {:ok, achievement} -> {:ok, [achievement]}
      error -> error
    end
  end

  defp fetch_achievements(contestant, "tmdb-movie") do
    provider = Application.get_env(:awards_voter, :tmdb_achievements, TmdbAchievements)

    case provider.fetch(contestant.name, :movie) do
      {:ok, candidates} ->
        if candidates == [] or Enum.any?(candidates, &(not has_revenue?(&1))) do
          wikipedia_fallback(contestant, candidates, nil)
        else
          {:ok, candidates}
        end

      {:error, message} ->
        wikipedia_fallback(contestant, [], message)
    end
  end

  defp fetch_achievements(contestant, "tmdb-tv") do
    provider = Application.get_env(:awards_voter, :tmdb_achievements, TmdbAchievements)
    provider.fetch(contestant.name, :tv)
  end

  defp fetch_achievements(contestant, "igdb-games") do
    provider = Application.get_env(:awards_voter, :igdb_achievements, IgdbAchievements)
    provider.fetch(contestant.name)
  end

  defp has_revenue?(candidate) do
    Enum.any?(candidate.facts, &(&1["provider"] == "TMDB" and &1["metric"] == "Reported revenue"))
  end

  defp wikipedia_fallback(contestant, candidates, tmdb_error) do
    provider = Application.get_env(:awards_voter, :wikipedia_box_office, WikipediaBoxOffice)
    reason = tmdb_error || if(candidates == [], do: "TMDB found no candidates.", else: nil)

    case provider.fetch(contestant.wiki_url) do
      {:ok, candidate} ->
        note = Enum.join(Enum.reject([reason, candidate.note], &is_nil/1), " ")
        {:ok, candidates ++ [%{candidate | note: note}]}

      {:error, message} when candidates == [] ->
        {:error, Enum.join(Enum.reject([reason, message], &is_nil/1), " ")}

      {:error, message} ->
        {:ok,
         Enum.map(candidates, fn candidate ->
           if has_revenue?(candidate) do
             candidate
           else
             %{
               candidate
               | note: Enum.join(Enum.reject([candidate.note, message], &is_nil/1), " ")
             }
           end
         end)}
    end
  end

  defp scoped_contestants(category, {:contestant, _, id}),
    do: Enum.filter(category.contestants, &(&1.id == id))

  defp scoped_contestants(category, _scope), do: category.contestants

  defp trailer_category(show, category, scope, medium, state) do
    {nominees, state} =
      category
      |> scoped_contestants(scope)
      |> Enum.map_reduce(state, &trailer_nominee(show, category, &1, medium, &2))

    {%{category: category, descriptions: [], source_missing: false, contestants: nominees}, state}
  end

  defp trailer_nominee(show, category, contestant, medium, state) do
    saved = saved_trailers(show, category, contestant)
    state = if saved == [], do: state, else: %{state | saved_hits: state.saved_hits + 1}

    {searched, error, state} =
      if saved != [] and not state.search_saved do
        {[], nil, state}
      else
        trailer_search(contestant.name, medium, state)
      end

    trailers =
      Enum.uniq_by(saved ++ searched, fn candidate ->
        YouTubeSearch.embed_url(candidate.url)
      end)

    {%{
       contestant: contestant,
       wiki_url: nil,
       music: [],
       music_note: nil,
       pending_searches: [],
       error: error,
       trailers: trailers
     }, state}
  end

  defp saved_trailers(show, category, contestant) do
    show.categories
    |> Enum.reject(&(&1.id == category.id))
    |> Enum.flat_map(fn other_category ->
      other_category.contestants
      |> Enum.filter(fn other ->
        String.downcase(String.trim(other.name)) == String.downcase(String.trim(contestant.name)) and
          match?({:ok, _}, YouTubeSearch.embed_url(other.youtube_url))
      end)
      |> Enum.map(fn other ->
        %{
          title: "Previously saved for #{other.name}",
          channel: "Category: #{other_category.name}",
          url: other.youtube_url
        }
      end)
    end)
  end

  defp trailer_search(title, medium, state) do
    search = Application.get_env(:awards_voter, :youtube_search, YouTubeSearch)
    key = {search, title, medium}

    case MusicSearchCache.get(key) do
      {:ok, candidates} ->
        {candidates, nil, %{state | cache_hits: state.cache_hits + 1}}

      :miss when not is_nil(state.error) ->
        {[], "YouTube search skipped after an earlier error.",
         %{state | skipped: state.skipped + 1}}

      :miss when state.requests >= @trailer_request_limit ->
        {[], "YouTube search skipped: this fetch reached the 10-search limit.",
         %{state | skipped: state.skipped + 1}}

      :miss ->
        state = %{state | requests: state.requests + 1}

        case search.search(title, medium) do
          {:ok, candidates} ->
            :ok = MusicSearchCache.put(key, candidates)
            {candidates, nil, state}

          {:error, message} ->
            {[], message, %{state | error: message}}
        end
    end
  end

  def retry_skipped(preview, progress \\ fn _, _, _ -> :ok end) do
    state = %{
      preview.music_state
      | requests: 0,
        cache_hits: 0,
        stopped: false,
        provider_message: nil
    }

    remaining = cooldown_remaining(state)

    if remaining > 0 do
      {:error, "Apple requested a delay. Retry after #{remaining} seconds."}
    else
      {categories, state} =
        Enum.map_reduce(preview.categories, state, &retry_category(&1, &2, progress))

      {:ok, %{preview | categories: categories, music_state: state}}
    end
  end

  defp retry_category(category, state, progress) do
    {contestants, state} =
      Enum.map_reduce(category.contestants, state, &retry_nominee(&1, &2, progress))

    {%{category | contestants: contestants}, state}
  end

  defp retry_nominee(%{pending_searches: []} = nominee, state, _progress), do: {nominee, state}

  defp retry_nominee(nominee, state, progress) do
    {music, note, error, pending, state} =
      run_searches(nominee.pending_searches, state, fn phase, count ->
        progress.(phase, count, nominee.contestant.name)
      end)

    {%{nominee | music: music, music_note: note, error: error, pending_searches: pending}, state}
  end

  def skipped_count(preview) do
    Enum.reduce(preview.categories, 0, fn category, count ->
      count + Enum.count(category.contestants, &(&1.pending_searches != []))
    end)
  end

  defp initial_state,
    do: %{
      requests: 0,
      cache_hits: 0,
      last_request: nil,
      blocked_until: nil,
      stopped: false,
      provider_message: nil
    }

  defp cooldown_remaining(%{blocked_until: nil}), do: 0

  defp cooldown_remaining(%{blocked_until: deadline}),
    do: max(div(deadline - System.monotonic_time(:millisecond) + 999, 1000), 0)

  defp fetcher, do: Application.get_env(:awards_voter, :nomination_fetcher, NominationImport)
  defp music_search, do: Application.get_env(:awards_voter, :music_search, MusicSearch)

  defp scope_categories(%Show{categories: categories}, :show), do: {:ok, categories}

  defp scope_categories(%Show{categories: categories}, {:category, id}) do
    case Enum.filter(categories, &(&1.id == id)) do
      [category] -> {:ok, [category]}
      _ -> {:error, "The selected category no longer exists."}
    end
  end

  defp scope_categories(show, {:contestant, category_id, contestant_id}) do
    with {:ok, [category]} <- scope_categories(show, {:category, category_id}),
         true <- Enum.any?(category.contestants, &(&1.id == contestant_id)) do
      {:ok, [category]}
    else
      _ -> {:error, "The selected nominee no longer exists."}
    end
  end

  defp scope_categories(_, _), do: {:error, "Invalid fetch scope."}

  defp category_result(category, source_category, show, shows, source, scope, state) do
    descriptions =
      if show.family && show.family == source.family do
        for previous <- shows,
            previous.id != show.id and previous.family == show.family,
            past_category <- previous.categories,
            past_category.name == category.name,
            is_binary(past_category.description),
            String.trim(past_category.description) != "" do
          %{value: past_category.description, source: previous.name}
        end
        |> Enum.uniq_by(& &1.value)
      else
        []
      end

    contestants = scoped_contestants(category, scope)

    {results, state} =
      Enum.map_reduce(contestants, state, fn contestant, state ->
        source_nominee =
          if source_category, do: unique_named(source_category.contestants, contestant.name)

        nominee_result(contestant, source_nominee, category.name, source, state)
      end)

    {%{
       category: category,
       descriptions: descriptions,
       source_missing: is_nil(source_category),
       contestants: results
     }, state}
  end

  defp unique_named(items, name) do
    case Enum.filter(items, &(&1.name == name)) do
      [item] -> item
      _ -> nil
    end
  end

  defp nominee_result(contestant, nil, _category, _source, state) do
    {%{
       contestant: contestant,
       wiki_url: nil,
       music: [],
       music_note: nil,
       pending_searches: [],
       error: "No unique matching nominee was found on the source page."
     }, state}
  end

  defp nominee_result(contestant, nominee, category, source, state) do
    links = Map.get(nominee, :links, [])
    {title, artist} = split_nominee(nominee.name)

    wiki =
      matching_link(links, title) || matching_link(links, artist) ||
        matching_link(links, nominee.name)

    credit_artist =
      if source.family == "Grammy", do: performer_from_credits(Map.get(nominee, :description))

    searches =
      music_searches(nominee, category, source.family, title, artist, credit_artist)

    {music, music_note, error, pending_searches, state} =
      nominee_music(searches, source.family, nominee.name, artist, credit_artist, state)

    {%{
       contestant: contestant,
       wiki_url: wiki,
       music: music,
       music_note: music_note,
       error: error,
       pending_searches: pending_searches
     }, state}
  end

  defp nominee_music([], family, name, artist, credit_artist, state) do
    note =
      if family == "Grammy" and String.starts_with?(name, "\"") and
           is_nil(artist) and is_nil(credit_artist),
         do: "Apple search skipped: no unambiguous performer was found in the name or credits.",
         else: "Apple search is not available for this nominee."

    {[], note, nil, [], state}
  end

  defp nominee_music(searches, _family, _name, _artist, _credit_artist, state),
    do: run_searches(searches, state)

  defp music_searches(nominee, category, "Grammy" = family, title, artist, credit_artist) do
    category_name = String.downcase(category)

    cond do
      String.contains?(category_name, ["producer", "songwriter of the year"]) ->
        example_searches(Map.get(nominee, :description))

      String.contains?(category_name, "artist") and is_nil(artist) and
          not String.starts_with?(nominee.name, "\"") ->
        [{nominee.name, nil, :artist, :artist}]

      true ->
        kind = music_kind(nominee.name, category, family, title, artist || credit_artist)
        work_searches(kind, title, artist, credit_artist)
    end
  end

  defp music_searches(_, _, _, _, _, _), do: []

  defp example_searches(credits) do
    case example_work(credits) do
      {work, performer, kind} -> [{work, performer, kind, :example}]
      nil -> []
    end
  end

  defp work_searches(nil, _title, _artist, _credit_artist), do: []

  defp work_searches(kind, title, artist, credit_artist) do
    [{artist, :name}, {credit_artist, :credits}]
    |> Enum.reject(fn {name, _} -> is_nil(name) end)
    |> Enum.uniq_by(fn {name, _} -> String.downcase(name) end)
    |> Enum.map(fn {name, origin} -> {title, name, kind, origin} end)
  end

  defp example_work(credits) when is_binary(credits) do
    credits
    |> String.split("\n")
    |> Enum.find_value(&parse_example_work/1)
  end

  defp example_work(_), do: nil

  defp parse_example_work(line) do
    case Regex.run(~r/^\s*(.+?)\s+\(([^()]+)\)\s+\((album|single|track)\)\s*$/iu, line) do
      [_, title, artist, type] ->
        title = title |> String.trim() |> String.trim("\"")
        artist = String.trim(artist)
        kind = if String.downcase(type) == "album", do: :album, else: :song
        if title != "" and artist != "", do: {title, artist, kind}

      _ ->
        nil
    end
  end

  defp run_searches(searches, state, progress \\ fn _, _ -> :ok end)

  defp run_searches([], state, _progress),
    do: {[], "No Apple Music candidates found.", nil, [], state}

  defp run_searches([{title, artist, kind, origin} | rest] = searches, state, progress) do
    key = {music_search(), title, artist, kind}

    case MusicSearchCache.get(key) do
      {:ok, candidates} ->
        state = %{state | cache_hits: state.cache_hits + 1}
        search_result({:ok, candidates}, rest, searches, origin, title, artist, state, progress)

      :miss ->
        request_search(key, searches, state, progress)
    end
  end

  defp request_search(_key, searches, %{requests: requests} = state, _progress)
       when requests >= @music_request_limit do
    {[], nil, "This fetch reached the app's 10-search limit. Retry skipped searches.", searches,
     state}
  end

  defp request_search(_key, searches, %{stopped: true} = state, _progress) do
    {[], nil, "Apple asked us to pause; this search was skipped.", searches, state}
  end

  defp request_search(key, [{title, artist, kind, origin} | rest] = searches, state, progress) do
    progress.(:started, state.requests)
    interval = Application.get_env(:awards_voter, :music_search_interval_ms, @music_interval_ms)

    if state.last_request do
      delay = interval - (System.monotonic_time(:millisecond) - state.last_request)
      if delay > 0, do: Process.sleep(delay)
    end

    state = %{
      state
      | requests: state.requests + 1,
        last_request: System.monotonic_time(:millisecond)
    }

    response = music_search().search(title, artist, kind)
    progress.(:completed, state.requests)

    if match?({:ok, _}, response) do
      {:ok, candidates} = response
      :ok = MusicSearchCache.put(key, candidates)
    end

    search_result(response, rest, searches, origin, title, artist, state, progress)
  end

  defp search_result(response, rest, searches, origin, title, artist, state, progress) do
    case response do
      {:ok, []} ->
        run_searches(rest, state, progress)

      {:ok, candidates} ->
        note = search_note(origin, title, artist)

        candidates =
          if origin == :example,
            do: Enum.map(candidates, &Map.put(&1, :example, true)),
            else: candidates

        {candidates, note, nil, [], state}

      {:error, %{message: message, retry_after: seconds}} ->
        deadline =
          if is_integer(seconds), do: System.monotonic_time(:millisecond) + seconds * 1000

        {[], nil, message, searches,
         %{state | stopped: true, blocked_until: deadline, provider_message: message}}

      {:error, message} ->
        {[], nil, message, [], state}
    end
  end

  defp search_note(:credits, _title, artist),
    do: "Searched using performer from Wikipedia credits: #{artist}. Verify the match."

  defp search_note(:example, title, artist),
    do: "Example credited work: #{title} — #{artist}. Verify the match."

  defp search_note(_, _, _), do: nil

  defp split_nominee(name) do
    case String.split(name, " – ", parts: 2) do
      [title, artist] ->
        {String.trim(title, "\""), artist}

      [title] ->
        case Regex.run(~r/^"([^"]+)"/u, title) do
          [_, song] -> {song, nil}
          _ -> {title, nil}
        end
    end
  end

  defp performer_from_credits(credits) when is_binary(credits) do
    case Regex.scan(~r/\bsongwriters?\s*\(([^()\r\n]+)\)\s*$/imu, credits,
           capture: :all_but_first
         ) do
      [[performer]] ->
        case String.trim(performer) do
          "" -> nil
          name -> name
        end

      _ ->
        nil
    end
  end

  defp performer_from_credits(_), do: nil

  defp music_kind(name, category, "Grammy", title, artist)
       when is_binary(title) and is_binary(artist) do
    cond do
      String.contains?(String.downcase(category), "album") -> :album
      String.starts_with?(name, "\"") -> :song
      true -> nil
    end
  end

  defp music_kind(_, _, _, _, _), do: nil

  defp matching_link(_links, nil), do: nil

  defp matching_link(links, name) do
    case Enum.filter(links, &(String.downcase(&1.name) == String.downcase(name))) do
      [%{url: url}] -> url
      _ -> nil
    end
  end

  def save(original, preview, selections, descriptions)
      when is_map(selections) and is_map(descriptions) do
    with {:ok, updated} <- apply_selections(original, preview, selections, descriptions) do
      Repo.transaction(fn -> save_locked(original, updated) end)
      |> case do
        {:ok, _} ->
          {:ok, updated}

        {:error, :stale} ->
          {:error,
           "This show changed since fetching. Reload and review again; nothing was saved."}

        {:error, :missing} ->
          {:error, "This show no longer exists; nothing was saved."}

        {:error, :invalid} ->
          {:error,
           "The show could not be validated; nothing was saved. Check its existing details."}
      end
    end
  end

  def save(_, _, _, _), do: {:error, "Invalid selections; nothing was saved."}

  defp save_locked(original, updated) do
    record =
      Repo.one(from show in ShowTable, where: show.id == ^original.id, lock: "FOR UPDATE")

    cond do
      is_nil(record) -> Repo.rollback(:missing)
      record.data != original -> Repo.rollback(:stale)
      true -> update_record(record, updated)
    end
  end

  defp update_record(record, updated) do
    case record
         |> change()
         |> put_embed(:data, Show.changeset(record.data, Show.to_map(updated)))
         |> Repo.update() do
      {:ok, saved} -> saved
      {:error, _changeset} -> Repo.rollback(:invalid)
    end
  end

  defp apply_selections(show, preview, selections, descriptions) do
    available =
      Enum.flat_map(preview.categories, fn result ->
        category_choices(result, descriptions) ++
          Enum.flat_map(result.contestants, &contestant_choices(result.category, &1))
      end)

    selected =
      Enum.flat_map(selections, fn {key, value} ->
        Enum.filter(available, &(&1.key == key and &1.choice == value))
      end)

    if map_size(selections) == 0 do
      {:error, "Select at least one suggestion to save."}
    else
      apply_valid_selections(show, selected, selections)
    end
  end

  defp apply_valid_selections(show, selected, selections) do
    if length(selected) != map_size(selections) or Enum.any?(selected, &is_nil(&1.value)) do
      {:error, "Invalid selection or description; nothing was saved."}
    else
      categories =
        Enum.map(show.categories, &apply_category_suggestions(&1, selected))

      {:ok, %{show | categories: categories}}
    end
  end

  defp apply_category_suggestions(category, selected),
    do: Enum.reduce(selected, category, &apply_suggestion(&2, &1))

  defp category_choices(result, descriptions) do
    key = "category:#{result.category.id}:description"

    result.descriptions
    |> Enum.with_index()
    |> Enum.map(fn {_description, index} ->
      choice = Integer.to_string(index)
      value = Map.get(descriptions, "#{result.category.id}:#{choice}")

      value =
        if is_binary(value) and String.trim(value) != "" and String.length(value) <= 2_000,
          do: value

      %{
        key: key,
        choice: choice,
        category_id: result.category.id,
        contestant_id: nil,
        field: :description,
        value: value
      }
    end)
  end

  defp contestant_choices(category, result) do
    id = result.contestant.id

    wiki =
      if result.wiki_url do
        [
          %{
            key: "contestant:#{id}:wiki_url",
            choice: "0",
            category_id: category.id,
            contestant_id: id,
            field: :wiki_url,
            value: result.wiki_url
          }
        ]
      else
        []
      end

    music =
      result.music
      |> Enum.with_index()
      |> Enum.map(fn {candidate, index} ->
        %{
          key: "contestant:#{id}:music_url",
          choice: Integer.to_string(index),
          category_id: category.id,
          contestant_id: id,
          field: :music_url,
          value: candidate.url,
          music_label:
            if(Map.get(candidate, :example),
              do: "Example work: #{candidate.title} — #{candidate.artist}"
            )
        }
      end)

    players =
      result.music
      |> Enum.with_index()
      |> Enum.flat_map(fn {candidate, index} ->
        case MusicSearch.player_url(candidate.url) do
          {:ok, _url} ->
            [
              %{
                key: "contestant:#{id}:embed_url",
                choice: Integer.to_string(index),
                category_id: category.id,
                contestant_id: id,
                field: :embed_url,
                value: candidate.url
              }
            ]

          {:error, _} ->
            []
        end
      end)

    trailers =
      result
      |> Map.get(:trailers, [])
      |> Enum.with_index()
      |> Enum.map(fn {candidate, index} ->
        %{
          key: "contestant:#{id}:youtube_url",
          choice: Integer.to_string(index),
          category_id: category.id,
          contestant_id: id,
          field: :youtube_url,
          value: candidate.url
        }
      end)

    achievements = achievement_choices(result, category, id)
    images = image_choices(result, category, id)

    wiki ++ music ++ players ++ trailers ++ achievements ++ images
  end

  defp achievement_choices(result, category, id) do
    case Map.get(result, :achievement) do
      achievements when is_list(achievements) ->
        achievements
        |> Enum.flat_map(& &1.facts)
        |> Enum.with_index()
        |> Enum.map(fn {fact, index} ->
          %{
            key: "contestant:#{id}:achievement:#{index}",
            choice: "1",
            category_id: category.id,
            contestant_id: id,
            field: :sourced_achievement,
            value: fact
          }
        end)

      _ ->
        []
    end
  end

  defp image_choices(result, category, id) do
    case Map.get(result, :achievement) do
      achievements when is_list(achievements) ->
        achievements
        |> Enum.with_index()
        |> Enum.flat_map(&image_choice(&1, category, id))

      _ ->
        []
    end
  end

  defp image_choice({candidate, index}, category, id) do
    url = Map.get(candidate, :image_url)
    source = Map.get(candidate, :image_source)

    if is_binary(url) and is_map(source) do
      [
        %{
          key: "contestant:#{id}:image",
          choice: Integer.to_string(index),
          category_id: category.id,
          contestant_id: id,
          field: :sourced_image,
          value: %{image_url: url, sourced_image: source}
        }
      ]
    else
      []
    end
  end

  defp apply_suggestion(category, %{category_id: id}) when category.id != id, do: category

  defp apply_suggestion(category, %{contestant_id: nil, field: field, value: value}),
    do: Map.put(category, field, value)

  defp apply_suggestion(category, %{
         contestant_id: id,
         field: :sourced_achievement,
         value: fact
       }) do
    contestants =
      Enum.map(category.contestants, fn contestant ->
        if contestant.id == id do
          append_achievement(contestant, fact)
        else
          contestant
        end
      end)

    %{category | contestants: contestants}
  end

  defp apply_suggestion(category, %{
         contestant_id: id,
         field: :music_url,
         value: value,
         music_label: label
       }) do
    contestants =
      Enum.map(category.contestants, fn contestant ->
        if contestant.id == id,
          do: %{contestant | music_url: value, music_label: label},
          else: contestant
      end)

    %{category | contestants: contestants}
  end

  defp apply_suggestion(category, %{
         contestant_id: id,
         field: :sourced_image,
         value: %{image_url: image_url, sourced_image: source}
       }) do
    contestants =
      Enum.map(category.contestants, fn contestant ->
        if contestant.id == id,
          do: %{contestant | image_url: image_url, sourced_image: source},
          else: contestant
      end)

    %{category | contestants: contestants}
  end

  defp apply_suggestion(category, %{contestant_id: id, field: field, value: value}) do
    contestants =
      Enum.map(category.contestants, fn contestant ->
        if contestant.id == id, do: Map.put(contestant, field, value), else: contestant
      end)

    %{category | contestants: contestants}
  end

  defp append_achievement(contestant, fact) do
    current = contestant.sourced_achievements || []

    if Enum.any?(current, &(&1["source_id"] == fact["source_id"])) do
      contestant
    else
      %{contestant | sourced_achievements: current ++ [fact]}
    end
  end

  defp achievement_nominees(category, scope, count, source_key) do
    category
    |> scoped_contestants(scope)
    |> Enum.map_reduce(count, fn contestant, count ->
      achievement_nominee(contestant, count, source_key)
    end)
  end
end
