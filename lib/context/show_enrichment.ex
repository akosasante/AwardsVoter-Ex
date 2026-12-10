defmodule AwardsVoter.Context.ShowEnrichment do
  @moduledoc """
  Generates reviewable suggestions and saves only explicitly approved fields.
  """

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

  alias AwardsVoter.Context.Models.{Contestant, Show}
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

  def fetch(show, _shows, source_key, scope, progress, opts)
      when source_key in ["wikidata-awards", "tmdb-movie", "tmdb-tv", "igdb-games"] do
    with {:ok, categories} <- scope_categories(show, scope) do
      total = length(categories)

      initial = %{
        requests: 0,
        cache_hits: 0,
        saved_hits: 0,
        fetched: %{},
        retry_after: nil,
        refresh: Keyword.get(opts, :refresh_achievements, false),
        only_missing: Keyword.get(opts, :only_missing, false),
        fields: Keyword.get(opts, :fields, [])
      }

      {results, state} =
        categories
        |> Enum.with_index(1)
        |> Enum.map_reduce(initial, fn {category, index}, state ->
          progress.(index, total)

          {nominees, state} =
            achievement_nominees(show, category, scope, state, source_key)

          {%{category: category, descriptions: [], source_missing: false, contestants: nominees},
           state}
        end)

      {:ok,
       %{
         source: Map.fetch!(achievement_sources(), source_key),
         categories: results,
         music_state: initial_state(),
         achievement_count: state.requests,
         achievement_state:
           Map.take(state, [:requests, :cache_hits, :saved_hits])
           |> maybe_retry_after(state.retry_after)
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
            retry_after: nil,
            skipped: 0,
            search_saved: Keyword.get(opts, :search_saved_trailers, false),
            category_kinds: Keyword.get(opts, :category_kinds)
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

  def fetch(show, shows, source_key, scope, progress, opts) do
    with {:ok, categories} <- scope_categories(show, scope),
         {:ok, nominations} <- fetch_nominations(source_key, opts) do
      total = length(categories)

      {results, state} =
        categories
        |> Enum.with_index(1)
        |> Enum.map_reduce(
          Map.merge(initial_state(), %{
            only_missing: opts[:only_missing] == true,
            fields: opts[:fields] || []
          }),
          fn {category, index}, state ->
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
          end
        )

      {:ok, %{source: nominations.source, categories: results, music_state: state}}
    end
  end

  defp achievement_nominee(show, category, contestant, state, source_key) do
    base = %{
      contestant: contestant,
      wiki_url: nil,
      music: [],
      music_note: nil,
      pending_searches: [],
      error: nil,
      achievement: nil
    }

    saved = saved_achievements(show, category, contestant, source_key)
    state = if saved == [], do: state, else: %{state | saved_hits: state.saved_hits + 1}

    {results, error, state} = achievement_results(contestant, source_key, saved, state)
    candidates = saved ++ results
    error = if candidates == [] and is_nil(error), do: "No candidates found.", else: error
    {%{base | achievement: if(candidates == [], do: nil, else: candidates), error: error}, state}
  end

  defp achievement_results(%{wiki_url: wiki_url}, "wikidata-awards", _saved, state)
       when wiki_url in [nil, ""] do
    {[], "Save an English Wikipedia article link before fetching Wikidata awards.", state}
  end

  defp achievement_results(contestant, source_key, saved, state) do
    key = achievement_cache_key(contestant, source_key)
    cached = Map.get(state.fetched, key) || if(not state.refresh, do: MusicSearchCache.get(key))

    cond do
      match?({:ok, _}, cached) ->
        {:ok, candidates} = cached
        {candidates, nil, %{state | cache_hits: state.cache_hits + 1}}

      saved != [] and not state.refresh and
          reusable_complete?(saved, contestant, source_key, state) ->
        {[], nil, state}

      state.requests >= @achievement_nominee_limit ->
        {[],
         "Skipped: this fetch reached the 10-nominee limit. Fetch a smaller scope to continue.",
         state}

      true ->
        request_achievements(contestant, source_key, key, state)
    end
  end

  defp reusable_complete?(_saved, _contestant, _source, %{only_missing: false}), do: true

  defp reusable_complete?(saved, contestant, source, state) do
    image_complete =
      "image" not in state.fields or
        Enum.any?(saved, &is_binary(Map.get(&1, :image_url)))

    required =
      case source do
        "igdb-games" -> ["IGDB user rating", "IGDB critic rating"]
        "wikidata-awards" -> ["Award received", "Nominated for"]
        _ -> []
      end

    facts = (contestant.sourced_achievements || []) ++ Enum.flat_map(saved, & &1.facts)
    metrics = Enum.map(facts, & &1["metric"])
    facts_complete = "achievements" not in state.fields or Enum.all?(required, &(&1 in metrics))
    image_complete and facts_complete
  end

  defp request_achievements(contestant, source_key, key, state) do
    state = %{state | requests: state.requests + 1}

    case fetch_achievements(contestant, source_key, state.refresh) do
      {:ok, candidates, true} ->
        :ok = MusicSearchCache.put(key, candidates)
        {candidates, nil, %{state | fetched: Map.put(state.fetched, key, {:ok, candidates})}}

      {:ok, candidates, false} ->
        {candidates, nil, %{state | fetched: Map.put(state.fetched, key, {:ok, candidates})}}

      {:error, %{message: message, retry_after: seconds}} ->
        {[], message, %{state | retry_after: seconds}}

      {:error, message} ->
        {[], message, state}
    end
  end

  defp maybe_retry_after(state, nil), do: state
  defp maybe_retry_after(state, seconds), do: Map.put(state, :retry_after, seconds)

  defp achievement_cache_key(contestant, source_key) do
    case source_key do
      "wikidata-awards" ->
        {source_key,
         Application.get_env(:awards_voter, :wikidata_achievements, WikidataAchievements),
         contestant.wiki_url}

      "igdb-games" ->
        {source_key, Application.get_env(:awards_voter, :igdb_achievements, IgdbAchievements),
         cache_text(contestant.name)}

      "tmdb-tv" ->
        {source_key, Application.get_env(:awards_voter, :tmdb_achievements, TmdbAchievements),
         contestant.name}

      "tmdb-movie" ->
        {source_key, Application.get_env(:awards_voter, :tmdb_achievements, TmdbAchievements),
         Application.get_env(:awards_voter, :wikipedia_box_office, WikipediaBoxOffice),
         contestant.name, contestant.wiki_url}
    end
  end

  defp saved_achievements(show, category, contestant, source_key) do
    show.categories
    |> Enum.reject(&(&1.id == category.id))
    |> Enum.flat_map(fn other_category ->
      other_category.contestants
      |> Enum.filter(&same_nominee?(&1, contestant))
      |> Enum.flat_map(&saved_candidates(&1, other_category, contestant, source_key))
    end)
  end

  defp same_nominee?(%{name: left}, %{name: right}) when is_binary(left) and is_binary(right),
    do: String.downcase(String.trim(left)) == String.downcase(String.trim(right))

  defp same_nominee?(_, _), do: false

  defp saved_candidates(other, category, contestant, source_key) do
    facts =
      (other.sourced_achievements || [])
      |> Enum.filter(&reusable_fact?(&1, other, contestant, source_key))

    image = reusable_image(other, contestant, source_key)

    urls =
      (Enum.map(facts, & &1["source_url"]) ++ if(image, do: [image["source_url"]], else: []))
      |> Enum.uniq()

    Enum.map(urls, fn url ->
      source = if image && image["source_url"] == url, do: image

      %{
        name: other.name,
        description: nil,
        url: url,
        note: "Previously approved in #{category.name}. Verify this is the same nominee.",
        facts: Enum.filter(facts, &(&1["source_url"] == url)),
        image_url: if(source, do: source["image_url"]),
        image_source: source
      }
    end)
  end

  defp reusable_fact?(fact, other, contestant, source_key) when is_map(fact) do
    Contestant.changeset(%Contestant{}, %{name: other.name, sourced_achievements: [fact]}).valid? and
      saved_source?(fact["provider"], fact["source_url"], source_key, other, contestant)
  end

  defp reusable_fact?(_, _, _, _), do: false

  defp reusable_image(other, contestant, source_key) do
    image = other.sourced_image

    if is_map(image) and Contestant.valid_sourced_image?(image) and
         image["image_url"] == other.image_url and
         saved_source?(image["provider"], image["source_url"], source_key, other, contestant),
       do: image
  end

  defp saved_source?("IGDB", "https://www.igdb.com/games/" <> _, "igdb-games", _, _),
    do: true

  defp saved_source?("TMDB", "https://www.themoviedb.org/movie/" <> _, "tmdb-movie", _, _),
    do: true

  defp saved_source?("TMDB", "https://www.themoviedb.org/tv/" <> _, "tmdb-tv", _, _),
    do: true

  defp saved_source?(provider, _url, source_key, other, contestant)
       when {provider, source_key} in [
              {"Wikidata", "wikidata-awards"},
              {"Wikipedia", "tmdb-movie"}
            ] do
    is_binary(contestant.wiki_url) and contestant.wiki_url != "" and
      contestant.wiki_url == other.wiki_url
  end

  defp saved_source?(_, _, _, _, _), do: false

  defp fetch_achievements(contestant, "wikidata-awards", _refresh) do
    provider = Application.get_env(:awards_voter, :wikidata_achievements, WikidataAchievements)

    case provider.fetch(contestant.wiki_url) do
      {:ok, achievement} -> {:ok, [achievement], true}
      error -> error
    end
  end

  defp fetch_achievements(contestant, "tmdb-movie", refresh) do
    provider = Application.get_env(:awards_voter, :tmdb_achievements, TmdbAchievements)
    result = tmdb_movie_candidates(provider, contestant.name, refresh)

    case result do
      {:ok, candidates} ->
        if candidates == [] or Enum.any?(candidates, &(not has_revenue?(&1))) do
          wikipedia_fallback(contestant, candidates, nil, refresh)
        else
          {:ok, candidates, true}
        end

      {:error, message} ->
        wikipedia_fallback(contestant, [], message, refresh)
    end
  end

  defp fetch_achievements(contestant, "tmdb-tv", _refresh) do
    provider = Application.get_env(:awards_voter, :tmdb_achievements, TmdbAchievements)
    cacheable_result(provider.fetch(contestant.name, :tv))
  end

  defp fetch_achievements(contestant, "igdb-games", _refresh) do
    provider = Application.get_env(:awards_voter, :igdb_achievements, IgdbAchievements)
    cacheable_result(provider.fetch(contestant.name))
  end

  defp tmdb_movie_candidates(provider, name, refresh) do
    cached_provider_result({:tmdb_movie_candidates, provider, name}, refresh, fn ->
      provider.fetch(name, :movie)
    end)
  end

  defp cached_provider_result(key, refresh, fetch) do
    cached = if not refresh, do: MusicSearchCache.get(key)

    case cached do
      {:ok, candidates} ->
        {:ok, candidates}

      _ ->
        case fetch.() do
          {:ok, value} = result ->
            :ok = MusicSearchCache.put(key, value)
            result

          error ->
            error
        end
    end
  end

  defp cacheable_result({:ok, candidates}), do: {:ok, candidates, true}
  defp cacheable_result(error), do: error

  defp has_revenue?(candidate) do
    Enum.any?(candidate.facts, &(&1["provider"] == "TMDB" and &1["metric"] == "Reported revenue"))
  end

  defp wikipedia_fallback(contestant, candidates, tmdb_error, refresh) do
    provider = Application.get_env(:awards_voter, :wikipedia_box_office, WikipediaBoxOffice)
    reason = tmdb_error || if(candidates == [], do: "TMDB found no candidates.", else: nil)
    key = {:wikipedia_box_office, provider, contestant.wiki_url}

    result = cached_provider_result(key, refresh, fn -> provider.fetch(contestant.wiki_url) end)

    case result do
      {:ok, candidate} ->
        note = Enum.join(Enum.reject([reason, candidate.note], &is_nil/1), " ")
        {:ok, candidates ++ [%{candidate | note: note}], is_nil(tmdb_error)}

      {:error, message} when candidates == [] ->
        {:error, Enum.join(Enum.reject([reason, message], &is_nil/1), " ")}

      {:error, message} ->
        {:ok, Enum.map(candidates, &fallback_warning(&1, message)), false}
    end
  end

  defp fallback_warning(candidate, message) do
    if has_revenue?(candidate) do
      candidate
    else
      %{candidate | note: Enum.join(Enum.reject([candidate.note, message], &is_nil/1), " ")}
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
    saved = saved_trailers(show, category, contestant, state.category_kinds)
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

  defp saved_trailers(show, category, contestant, category_kinds) do
    show.categories
    |> Enum.reject(fn other ->
      other.id == category.id or
        (is_map(category_kinds) and Map.get(category_kinds, other.id) != "game")
    end)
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
    key = {search, cache_text(title), medium}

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

          {:error, %{message: message, retry_after: seconds}} ->
            {[], message, %{state | error: message, retry_after: seconds}}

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
  defp blank?(value), do: is_nil(value) or (is_binary(value) and String.trim(value) == "")

  defp cache_text(value) when is_binary(value) do
    if Process.get(:durable_enrichment_cache),
      do: value |> String.trim() |> String.downcase(),
      else: value
  end

  defp cache_text(value), do: value

  defp fetch_nominations(source_key, opts) do
    if opts[:durable_cache] do
      key = {:nominations, fetcher(), source_key}

      case MusicSearchCache.get(key) do
        {:ok, nominations} ->
          {:ok, nominations}

        :miss ->
          fetch_and_cache_nominations(source_key, key)
      end
    else
      fetcher().fetch(source_key)
    end
  end

  defp fetch_and_cache_nominations(source_key, key) do
    case fetcher().fetch(source_key) do
      {:ok, nominations} = result ->
        :ok = MusicSearchCache.put(key, nominations)
        result

      error ->
        error
    end
  end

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
      if Map.get(state, :only_missing, false) and
           ("music" not in state.fields or
              (not blank?(contestant.music_url) and
                 (not blank?(contestant.embed_url) or not blank?(contestant.spotify_url)))) do
        []
      else
        music_searches(nominee, category, source.family, title, artist, credit_artist)
      end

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
    key = {music_search(), cache_text(title), cache_text(artist), kind}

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
        {:ok, saved} ->
          AwardsVoter.Context.Catalog.notify(saved.id)
          {:ok, saved}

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

  def background_choices(preview, fields) do
    for result <- preview.categories,
        nominee <- result.contestants,
        choice <- contestant_choices(result.category, nominee),
        background_choice?(choice, nominee.contestant, fields),
        do: choice
  end

  defp background_choice?(%{field: :wiki_url}, contestant, fields),
    do: "wiki_url" in fields and blank?(contestant.wiki_url)

  defp background_choice?(%{field: :youtube_url}, contestant, fields),
    do: "youtube_url" in fields and blank?(contestant.youtube_url)

  defp background_choice?(%{field: :music_url}, contestant, fields),
    do: "music" in fields and blank?(contestant.music_url)

  defp background_choice?(%{field: :embed_url}, contestant, fields),
    do: "music" in fields and blank?(contestant.embed_url) and blank?(contestant.spotify_url)

  defp background_choice?(%{field: :sourced_image}, contestant, fields),
    do: "image" in fields and blank?(contestant.image_url)

  defp background_choice?(%{field: :sourced_achievement, value: selected}, contestant, fields) do
    "achievements" in fields and
      not Enum.any?(contestant.sourced_achievements || [], fn fact ->
        fact["provider"] == selected["provider"] and fact["metric"] == selected["metric"]
      end)
  end

  defp background_choice?(_, _, _), do: false

  def save_background(original, preview, selections, fields) when is_map(selections) do
    available = background_choices(preview, fields)

    selected =
      Enum.flat_map(selections, fn {key, value} ->
        Enum.filter(available, &(&1.key == key and &1.choice == value))
      end)

    cond do
      map_size(selections) == 0 ->
        {:error, "Select at least one suggestion to save."}

      length(selected) != map_size(selections) ->
        {:error, "Invalid or already populated selection; nothing was saved."}

      true ->
        save_background_transaction(original, selected, selections)
    end
  end

  def save_background(_, _, _, _), do: {:error, "Invalid selections; nothing was saved."}

  def shared_selection_details(original, preview, selections, fields) do
    available = background_choices(preview, fields)

    selected =
      Enum.flat_map(selections, fn {key, value} ->
        Enum.filter(available, &(&1.key == key and &1.choice == value))
      end)

    if map_size(selections) == 0 or length(selected) != map_size(selections) do
      {:error, "Select valid suggestions before saving."}
    else
      case apply_valid_selections(original, selected, selections) do
        {:ok, updated} ->
          {:ok, selected_details(original, updated, hd(selected))}

        error ->
          error
      end
    end
  end

  defp save_background_transaction(original, selected, selections) do
    Repo.transaction(fn -> save_background_locked(original, selected, selections) end)
    |> case do
      {:ok, show} ->
        {:ok, show}

      {:error, :missing} ->
        {:error, "This show no longer exists; nothing was saved."}

      {:error, :stale} ->
        {:error, "The selected nominee or fields changed since fetching; nothing was saved."}

      {:error, :invalid} ->
        {:error, "The show could not be validated; nothing was saved."}
    end
  end

  defp selected_details(original, updated, choice) do
    old = selected_nominee(original, choice)
    new = selected_nominee(updated, choice)

    for field <- AwardsVoter.Context.Entities.fields(),
        Map.get(old, field) != Map.get(new, field),
        into: %{},
        do: {field, Map.get(new, field)}
  end

  defp selected_nominee(show, choice) do
    show.categories
    |> Enum.find(&(&1.id == choice.category_id))
    |> Map.fetch!(:contestants)
    |> Enum.find(&(&1.id == choice.contestant_id))
  end

  defp save_background_locked(original, selected, selections) do
    current = ShowTable.lock(original.id)
    if current == :not_found, do: Repo.rollback(:missing)
    if not background_unchanged?(original, current, selected), do: Repo.rollback(:stale)

    case apply_valid_selections(current, selected, selections) do
      {:ok, updated} -> update_record(current, updated)
      {:error, _} -> Repo.rollback(:invalid)
    end
  end

  defp background_unchanged?(original, current, selected) do
    original.name == current.name and original.family == current.family and
      original.subject_tags == current.subject_tags and
      Enum.all?(selected, &background_nominee_unchanged?(original, current, &1))
  end

  defp background_nominee_unchanged?(original, current, choice) do
    with old_category when not is_nil(old_category) <-
           Enum.find(original.categories, &(&1.id == choice.category_id)),
         new_category when not is_nil(new_category) <-
           Enum.find(current.categories, &(&1.id == choice.category_id)),
         old when not is_nil(old) <-
           Enum.find(old_category.contestants, &(&1.id == choice.contestant_id)),
         new when not is_nil(new) <-
           Enum.find(new_category.contestants, &(&1.id == choice.contestant_id)) do
      old_category.name == new_category.name and old.name == new.name and
        background_field_value(old, choice) == background_field_value(new, choice)
    else
      _ -> false
    end
  end

  defp background_field_value(contestant, %{field: :sourced_image}),
    do: {contestant.image_url, contestant.sourced_image}

  defp background_field_value(contestant, %{field: :music_url}),
    do: {contestant.music_url, contestant.music_label}

  defp background_field_value(contestant, %{field: :embed_url}),
    do: {contestant.embed_url, contestant.spotify_url}

  defp background_field_value(contestant, %{field: :sourced_achievement, value: selected}) do
    Enum.filter(contestant.sourced_achievements || [], fn fact ->
      fact["provider"] == selected["provider"] and fact["metric"] == selected["metric"]
    end)
  end

  defp background_field_value(contestant, choice), do: Map.fetch!(contestant, choice.field)

  defp save_locked(original, updated) do
    current = ShowTable.lock(original.id)

    cond do
      current == :not_found -> Repo.rollback(:missing)
      current != original -> Repo.rollback(:stale)
      true -> update_record(current, updated)
    end
  end

  defp update_record(current, updated) do
    alias AwardsVoter.Context.Entities

    previous =
      Map.new(
        for category <- current.categories,
            nominee <- category.contestants,
            do: {nominee.id, nominee}
      )

    changes =
      for category <- updated.categories,
          nominee <- category.contestants,
          old = Map.fetch!(previous, nominee.id),
          attrs =
            Map.reject(Entities.details(nominee), fn {field, value} ->
              Map.get(old, field) == value
            end),
          attrs != %{} do
        {Entities.nomination(nominee.id), attrs}
      end

    changes
    |> Enum.group_by(fn {n, _attrs} -> n.entity_id end)
    |> Enum.each(fn {_entity, entries} ->
      {nomination, _} = hd(entries)

      attrs = Enum.reduce(entries, %{}, &merge_detail_entry/2)

      case Entities.approve(current.id, nomination.id, attrs, nomination.entity_revision_id) do
        {:ok, _} -> :ok
        {:error, _} -> Repo.rollback(:invalid)
      end
    end)

    shared = ShowTable.get(current.id)

    categories =
      Enum.map(shared.categories, fn category ->
        edited = Enum.find(updated.categories, &(&1.id == category.id))
        %{category | description: edited.description}
      end)

    AwardsVoter.Context.Catalog.persist_show(%{shared | categories: categories})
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

  defp merge_detail_entry({_n, attrs}, acc),
    do: Map.merge(acc, attrs, &merge_detail_field/3)

  defp merge_detail_field(:sourced_achievements, left, right), do: Enum.uniq(left ++ right)
  defp merge_detail_field(_field, same, same), do: same
  defp merge_detail_field(_field, _left, _right), do: Repo.rollback(:invalid)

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
            label: "Wikipedia article",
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
          label:
            "#{candidate.title} — #{candidate.artist}#{if Map.get(candidate, :album), do: " (#{candidate.album})", else: ""}",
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
                label: "#{candidate.title} — #{candidate.artist}",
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
          label: "#{candidate.title} — #{candidate.channel}",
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
        |> Enum.flat_map(fn candidate -> Enum.map(candidate.facts, &{candidate, &1}) end)
        |> Enum.with_index()
        |> Enum.map(fn {{candidate, fact}, index} ->
          %{
            key: "contestant:#{id}:achievement:#{index}",
            choice: "1",
            category_id: category.id,
            contestant_id: id,
            field: :sourced_achievement,
            label:
              "#{candidate.name} — #{fact["provider"]} — #{fact["metric"]}: #{fact["value"]}",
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
          label: "#{candidate.name} — image from #{source["provider"]}",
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

  defp achievement_nominees(show, category, scope, state, source_key) do
    category
    |> scoped_contestants(scope)
    |> Enum.map_reduce(state, fn contestant, state ->
      achievement_nominee(show, category, contestant, state, source_key)
    end)
  end
end
