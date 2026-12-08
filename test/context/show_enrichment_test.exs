defmodule AwardsVoter.Context.ShowEnrichmentTest do
  use AwardsVoter.DataCase, async: false

  import AwardsVoter.Factory

  alias AwardsVoter.Context.{MusicSearchCache, NominationImport, ShowEnrichment}
  alias AwardsVoter.Context.Tables.ShowTable

  defmodule Fetcher do
    def fetch("grammys-2027") do
      nominees =
        for n <- 1..11 do
          %{name: "\"Song #{n}\" – Artist", links: []}
        end

      {:ok,
       %{
         source: NominationImport.sources()["grammys-2027"],
         categories: [%{name: "Record of the Year", contestants: nominees}]
       }}
    end
  end

  defmodule Music do
    def search("Song 2", "Artist", :song), do: {:error, "Apple temporarily unavailable"}
    def search(_, _, :song), do: {:ok, []}
  end

  defmodule CreditsFetcher do
    def fetch("grammys-2027") do
      {:ok,
       %{
         source: NominationImport.sources()["grammys-2027"],
         categories: [
           %{
             name: "Song of the Year",
             contestants: [
               %{
                 name: "\"The Cure\"",
                 description: "Dan Nigro & Olivia Rodrigo, songwriters (Olivia Rodrigo)",
                 links: []
               },
               %{
                 name: "\"Other\" – Wrong Artist",
                 description: "A & B, songwriters (Correct Artist)",
                 links: []
               },
               %{
                 name: "\"Ambiguous\"",
                 description: "A, songwriters (First)\nB, songwriters (Second)",
                 links: []
               }
             ]
           }
         ]
       }}
    end
  end

  defmodule CreditsMusic do
    def search(title, artist, :song) do
      send(self(), {:searched, title, artist})

      if artist == "Wrong Artist",
        do: {:ok, []},
        else:
          {:ok,
           [%{title: title, artist: artist, album: nil, url: "https://music.apple.com/test"}]}
    end
  end

  defmodule ThrottledMusic do
    def search(_, _, _) do
      send(self(), :throttled_request)
      {:error, %{message: "Apple returned HTTP 429. Retry after 60 seconds.", retry_after: 60}}
    end
  end

  defmodule CountingMusic do
    def search(title, artist, kind) do
      send(self(), {:apple_request, title, artist, kind})
      if title == "Song 2", do: {:error, "Unavailable"}, else: {:ok, []}
    end
  end

  defmodule Trailers do
    def search(title, medium) do
      send(self(), {:trailer_search, title, medium})

      {:ok,
       [
         %{
           title: "#{title} trailer",
           channel: "Studio",
           url: "https://www.youtube.com/watch?v=abcdefghijk"
         }
       ]}
    end
  end

  defmodule FailedTrailers do
    def search(title, medium) do
      send(self(), {:trailer_error, title, medium})
      {:error, "YouTube unavailable"}
    end
  end

  defmodule FallbackFetcher do
    def fetch("grammys-2027") do
      first = for n <- 1..9, do: %{name: "\"Song #{n}\" – Artist", links: []}

      fallback = %{
        name: "\"Other\" – Wrong Artist",
        description: "A & B, songwriters (Correct Artist)",
        links: []
      }

      {:ok,
       %{
         source: NominationImport.sources()["grammys-2027"],
         categories: [%{name: "Song of the Year", contestants: first ++ [fallback]}]
       }}
    end
  end

  defmodule PeopleFetcher do
    def fetch("grammys-2027") do
      {:ok,
       %{
         source: NominationImport.sources()["grammys-2027"],
         categories: [
           %{name: "Best New Artist", contestants: [%{name: "Taylor Swift", links: []}]},
           %{
             name: "Producer of the Year, Non-Classical",
             contestants: [
               %{
                 name: "A Producer",
                 links: [],
                 description:
                   "Incomplete entry\n\"Homewrecker\" (Sombr) (single)\nAnother (Other Artist) (album)"
               },
               %{name: "Other Producer", links: [], description: "No usable work"}
             ]
           }
         ]
       }}
    end
  end

  defmodule PeopleMusic do
    def search("Taylor Swift", nil, :artist) do
      {:ok,
       [
         %{
           title: "Taylor Swift",
           artist: "Taylor Swift",
           album: nil,
           kind: :artist,
           url: "https://music.apple.com/us/artist/taylor-swift/159260351"
         }
       ]}
    end

    def search("Homewrecker", "Sombr", :song) do
      {:ok,
       [
         %{
           title: "Homewrecker",
           artist: "Sombr",
           album: nil,
           kind: :song,
           url: "https://music.apple.com/us/album/homewrecker/123?i=456"
         }
       ]}
    end
  end

  setup do
    :sys.replace_state(MusicSearchCache, &%{&1 | entries: %{}})
    Application.put_env(:awards_voter, :nomination_fetcher, Fetcher)
    Application.put_env(:awards_voter, :music_search, Music)
    Application.put_env(:awards_voter, :music_search_interval_ms, 0)

    on_exit(fn ->
      Application.delete_env(:awards_voter, :nomination_fetcher)
      Application.delete_env(:awards_voter, :music_search)
      Application.delete_env(:awards_voter, :music_search_interval_ms)
      Application.delete_env(:awards_voter, :youtube_search)
    end)

    :ok
  end

  test "trailer searches are scoped, cached, capped and saved only when approved" do
    Application.put_env(:awards_voter, :youtube_search, Trailers)
    nominees = for n <- 1..11, do: build(:contestant, name: "Game #{n}", youtube_url: nil)
    category = %{build(:category) | contestants: nominees, winner: hd(nominees)}
    show = build(:show, categories: [category])
    :ok = ShowTable.save([{show.id, show}])

    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "game-trailers", :show)
    assert preview.trailer_state.requests == 10
    assert preview.trailer_state.skipped == 1
    assert List.last(hd(preview.categories).contestants).error =~ "10-search limit"
    assert_received {:trailer_search, "Game 1", :game}

    assert {:ok, again} = ShowEnrichment.fetch(show, [], "game-trailers", :show)
    assert again.trailer_state.cache_hits == 10
    assert again.trailer_state.requests == 1
    assert again.trailer_state.skipped == 0
    assert_received {:trailer_search, "Game 11", :game}
    refute_received {:trailer_search, "Game 1", :game}

    selected = hd(nominees)

    assert {:ok, _} =
             ShowEnrichment.save(
               show,
               preview,
               %{"contestant:#{selected.id}:youtube_url" => "0"},
               %{}
             )

    saved = ShowTable.get(show.id) |> Map.fetch!(:categories) |> hd()
    assert hd(saved.contestants).youtube_url == "https://www.youtube.com/watch?v=abcdefghijk"
    assert List.last(saved.contestants).youtube_url == nil
    assert saved.winner == category.winner

    assert {:ok, movie_preview} =
             ShowEnrichment.fetch(
               show,
               [],
               "movie-trailers",
               {:contestant, category.id, selected.id}
             )

    assert movie_preview.trailer_state.requests == 1
    assert_received {:trailer_search, "Game 1", :movie}
  end

  test "trailer errors stop new requests and are not cached" do
    Application.put_env(:awards_voter, :youtube_search, FailedTrailers)
    nominees = Enum.map(["First", "Second"], &build(:contestant, name: &1))
    category = %{build(:category) | contestants: nominees}
    show = build(:show, categories: [category])

    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "movie-trailers", :show)
    assert preview.trailer_state.requests == 1
    assert preview.trailer_state.skipped == 1
    assert hd(hd(preview.categories).contestants).error == "YouTube unavailable"
    assert_received {:trailer_error, "First", :movie}
    refute_received {:trailer_error, "Second", :movie}

    assert {:ok, _} = ShowEnrichment.fetch(show, [], "movie-trailers", :show)
    assert_received {:trailer_error, "First", :movie}
  end

  test "offers previously saved trailers for matching nominees without a new search" do
    Application.put_env(:awards_voter, :youtube_search, Trailers)

    saved =
      build(:contestant,
        name: "Example Game – Studio",
        youtube_url: "https://youtu.be/abcdefghijk"
      )

    repeat = build(:contestant, name: "Example Game – Studio", youtube_url: nil)
    different = build(:contestant, name: "Example Game – Another Studio", youtube_url: nil)
    first = %{build(:category) | name: "First category", contestants: [saved]}
    second = %{build(:category) | name: "Second category", contestants: [repeat, different]}
    show = build(:show, categories: [first, second])
    :ok = ShowTable.save([{show.id, show}])

    assert {:ok, preview} =
             ShowEnrichment.fetch(show, [], "game-trailers", {:category, second.id})

    [result, other] = hd(preview.categories).contestants

    assert [%{url: "https://youtu.be/abcdefghijk", channel: "Category: First category"}] =
             result.trailers

    assert preview.trailer_state.saved_hits == 1
    assert preview.trailer_state.requests == 1
    assert_received {:trailer_search, "Example Game – Another Studio", :game}
    refute_received {:trailer_search, "Example Game – Studio", :game}
    assert other.trailers != []
    assert ShowTable.get(show.id) == show

    assert {:ok, _} =
             ShowEnrichment.save(
               show,
               preview,
               %{"contestant:#{repeat.id}:youtube_url" => "0"},
               %{}
             )

    saved_show = ShowTable.get(show.id)

    assert hd(Enum.at(saved_show.categories, 1).contestants).youtube_url ==
             "https://youtu.be/abcdefghijk"

    assert {:ok, searched} =
             ShowEnrichment.fetch(
               show,
               [],
               "game-trailers",
               {:category, second.id},
               fn _, _ -> :ok end,
               search_saved_trailers: true
             )

    assert searched.trailer_state.requests == 1
    assert searched.trailer_state.saved_hits == 1
    assert_received {:trailer_search, "Example Game – Studio", :game}
  end

  test "reuses successful and empty results across reviews even after the request limit" do
    Application.put_env(:awards_voter, :music_search, CountingMusic)
    nominees = for n <- 1..11, do: build(:contestant, name: "\"Song #{n}\" – Artist")
    category = %{build(:category) | name: "Record of the Year", contestants: nominees}
    show = build(:show, family: "Grammy", categories: [category])
    last = List.last(nominees)

    assert {:ok, _} =
             ShowEnrichment.fetch(show, [], "grammys-2027", {:contestant, category.id, last.id})

    assert_received {:apple_request, "Song 11", "Artist", :song}
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    assert preview.music_state.requests == 10
    assert List.last(hd(preview.categories).contestants).music_note =~ "No Apple Music"
    assert ShowEnrichment.skipped_count(preview) == 0
    refute_received {:apple_request, "Song 11", "Artist", :song}

    for n <- 1..10 do
      title = "Song #{n}"
      assert_received {:apple_request, ^title, "Artist", :song}
    end

    assert {:ok, second} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    assert second.music_state.cache_hits == 10
    assert second.music_state.requests == 1
    assert_received {:apple_request, "Song 2", "Artist", :song}
    refute_received {:apple_request, "Song 1", "Artist", :song}
  end

  test "limits searches, retains failures, and allows a smaller scope to retry" do
    nominees = for n <- 1..11, do: build(:contestant, name: "\"Song #{n}\" – Artist")
    category = %{build(:category) | name: "Record of the Year", contestants: nominees}
    show = build(:show, family: "Grammy", categories: [category])

    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    results = hd(preview.categories).contestants
    assert Enum.at(results, 1).error == "Apple temporarily unavailable"
    assert Enum.at(results, 10).error =~ "10-search limit"
    assert ShowEnrichment.skipped_count(preview) == 1
    assert {:ok, retried} = ShowEnrichment.retry_skipped(preview)
    assert ShowEnrichment.skipped_count(retried) == 0
    assert Enum.take(hd(retried.categories).contestants, 10) == Enum.take(results, 10)
    last = List.last(nominees)

    assert {:ok, retry} =
             ShowEnrichment.fetch(show, [], "grammys-2027", {:contestant, category.id, last.id})

    assert [%{contestant: ^last, error: nil}] = hd(retry.categories).contestants
  end

  test "uses unambiguous performer credits and falls back when a name search has no results" do
    Application.put_env(:awards_voter, :nomination_fetcher, CreditsFetcher)
    Application.put_env(:awards_voter, :music_search, CreditsMusic)
    names = ["\"The Cure\"", "\"Other\" – Wrong Artist", "\"Ambiguous\""]

    category = %{
      build(:category)
      | name: "Song of the Year",
        contestants: Enum.map(names, &build(:contestant, name: &1))
    }

    show = build(:show, family: "Grammy", categories: [category])
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    [first, second, third] = hd(preview.categories).contestants
    assert [%{artist: "Olivia Rodrigo"}] = first.music
    assert [%{artist: "Correct Artist"}] = second.music
    assert third.music == []
    assert third.music_note =~ "no unambiguous performer"
    assert_received {:searched, "The Cure", "Olivia Rodrigo"}
    assert_received {:searched, "Other", "Wrong Artist"}
    assert_received {:searched, "Other", "Correct Artist"}
    refute_received {:searched, "Ambiguous", _}

    assert {:ok, cached} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    [cached_first, cached_second, _] = hd(cached.categories).contestants
    assert cached_first.music == first.music
    assert cached_first.music_note == first.music_note
    assert cached_second.music == second.music
    assert cached.music_state.requests == 0
    refute_received {:searched, _, _}
  end

  test "stops on provider throttling and honors Retry-After on skipped retry" do
    Application.put_env(:awards_voter, :music_search, ThrottledMusic)
    nominees = for n <- 1..3, do: build(:contestant, name: "\"Song #{n}\" – Artist")
    category = %{build(:category) | name: "Record of the Year", contestants: nominees}
    show = build(:show, family: "Grammy", categories: [category])
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    assert ShowEnrichment.skipped_count(preview) == 3
    assert_received :throttled_request
    refute_received :throttled_request
    assert {:error, message} = ShowEnrichment.retry_skipped(preview)
    assert message =~ "Retry after"
    refute_received :throttled_request
  end

  test "retry resumes a credit fallback without repeating a completed name search" do
    Application.put_env(:awards_voter, :nomination_fetcher, FallbackFetcher)
    Application.put_env(:awards_voter, :music_search, CreditsMusic)
    names = for(n <- 1..9, do: "\"Song #{n}\" – Artist") ++ ["\"Other\" – Wrong Artist"]

    category = %{
      build(:category)
      | name: "Song of the Year",
        contestants: Enum.map(names, &build(:contestant, name: &1))
    }

    show = build(:show, family: "Grammy", categories: [category])
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    assert ShowEnrichment.skipped_count(preview) == 1
    assert_received {:searched, "Other", "Wrong Artist"}
    refute_received {:searched, "Other", "Correct Artist"}
    assert {:ok, retried} = ShowEnrichment.retry_skipped(preview)
    assert [%{artist: "Correct Artist"}] = List.last(hd(retried.categories).contestants).music
    assert_received {:searched, "Other", "Correct Artist"}
    refute_received {:searched, "Other", "Wrong Artist"}
  end

  test "only suggests descriptions from the same confirmed family" do
    category = %{build(:category) | name: "Record of the Year", contestants: []}
    show = build(:show, family: nil, categories: [category])
    previous = build(:show, family: "Grammy", categories: [%{category | description: "Prior"}])
    assert {:ok, preview} = ShowEnrichment.fetch(show, [previous], "grammys-2027", :show)
    assert hd(preview.categories).descriptions == []

    show = %{show | family: "Grammy"}
    assert {:ok, preview} = ShowEnrichment.fetch(show, [previous], "grammys-2027", :show)
    assert [%{value: "Prior"}] = hd(preview.categories).descriptions
  end

  test "offers artist pages and the first identifiable producer work as explicit choices" do
    Application.put_env(:awards_voter, :nomination_fetcher, PeopleFetcher)
    Application.put_env(:awards_voter, :music_search, PeopleMusic)
    artist = build(:contestant, name: "Taylor Swift", music_url: nil)
    producer = build(:contestant, name: "A Producer", music_url: nil)
    other = build(:contestant, name: "Other Producer", music_url: nil)
    artist_category = %{build(:category) | name: "Best New Artist", contestants: [artist]}

    producer_category = %{
      build(:category)
      | name: "Producer of the Year, Non-Classical",
        contestants: [producer, other],
        winner: producer
    }

    show = build(:show, family: "Grammy", categories: [artist_category, producer_category])
    :ok = ShowTable.save([{show.id, show}])

    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "grammys-2027", :show)
    [artist_result, producer_result] = preview.categories
    assert [%{music: [%{kind: :artist}]}] = artist_result.contestants
    assert [example, no_example] = producer_result.contestants
    assert example.music_note =~ "Example credited work: Homewrecker"
    assert [%{example: true}] = example.music
    assert no_example.music == []

    selections = %{
      "contestant:#{artist.id}:music_url" => "0",
      "contestant:#{producer.id}:music_url" => "0",
      "contestant:#{producer.id}:embed_url" => "0"
    }

    assert {:error, _} =
             ShowEnrichment.save(
               show,
               preview,
               %{"contestant:#{artist.id}:embed_url" => "0"},
               %{}
             )

    assert {:ok, _} = ShowEnrichment.save(show, preview, selections, %{})
    [saved_artist, saved_producer] = ShowTable.get(show.id).categories
    assert hd(saved_artist.contestants).music_url =~ "/artist/"
    assert hd(saved_artist.contestants).embed_url == nil
    assert hd(saved_producer.contestants).music_label == "Example work: Homewrecker — Sombr"
    assert hd(saved_producer.contestants).embed_url =~ "/album/homewrecker/"
    assert hd(saved_producer.contestants).spotify_url == producer.spotify_url
    assert saved_producer.winner == producer
  end
end
