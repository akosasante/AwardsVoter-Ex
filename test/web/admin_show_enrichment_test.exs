defmodule AwardsVoter.Web.AdminShowEnrichmentTest do
  use AwardsVoter.Web.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AwardsVoter.Factory

  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.Tables.ShowTable

  defmodule Fetcher do
    def fetch("grammys-2027") do
      {:ok,
       %{
         source: AwardsVoter.Context.NominationImport.sources()["grammys-2027"],
         categories: [
           %{
             name: "Record of the Year",
             contestants: [
               %{
                 name: "\"Man I Need\" – Olivia Dean",
                 links: [
                   %{name: "Man I Need", url: "https://en.wikipedia.org/wiki/Man_I_Need"},
                   %{name: "Olivia Dean", url: "https://en.wikipedia.org/wiki/Olivia_Dean"}
                 ]
               }
             ]
           },
           %{
             name: "Song of the Year",
             contestants: [
               %{
                 name: "\"Man I Need\"",
                 description:
                   "Olivia Dean, Tobias Jesso Jr. & Zach Nahome, songwriters (Olivia Dean)",
                 links: [%{name: "Man I Need", url: "https://en.wikipedia.org/wiki/Man_I_Need"}]
               }
             ]
           }
         ]
       }}
    end
  end

  defmodule Music do
    def search("Man I Need", "Olivia Dean", :song) do
      {:ok,
       [
         %{
           title: "Man I Need",
           artist: "Olivia Dean",
           album: "The Art of Loving",
           url: "https://music.apple.com/us/album/man-i-need/1817609404?i=1817609509"
         }
       ]}
    end

    def search("Song " <> _ = title, "Artist", :song) do
      {:ok, [%{title: title, artist: "Artist", album: nil, url: "https://music.apple.com/test"}]}
    end
  end

  defmodule RetryFetcher do
    def fetch("grammys-2027") do
      {:ok, result} = Fetcher.fetch("grammys-2027")
      [category | rest] = result.categories
      more = for n <- 1..11, do: %{name: "\"Song #{n}\" – Artist", links: []}

      {:ok,
       %{result | categories: [%{category | contestants: category.contestants ++ more} | rest]}}
    end
  end

  defmodule ProgressMusic do
    def search("Song 10", "Artist", :song) do
      send(Application.fetch_env!(:awards_voter, :progress_test_pid), {:search_started, self()})

      receive do
        :continue -> Music.search("Song 10", "Artist", :song)
      end
    end

    def search(title, artist, kind), do: Music.search(title, artist, kind)
  end

  defmodule Trailers do
    def search(_title, :movie) do
      {:ok,
       [
         %{
           title: "Official Trailer",
           channel: "Studio",
           url: "https://www.youtube.com/watch?v=abcdefghijk"
         }
       ]}
    end
  end

  setup %{conn: conn} do
    :sys.replace_state(AwardsVoter.Context.MusicSearchCache, &%{&1 | entries: %{}})
    Application.put_env(:awards_voter, :nomination_fetcher, Fetcher)
    Application.put_env(:awards_voter, :music_search, Music)
    Application.put_env(:awards_voter, :music_search_interval_ms, 0)

    on_exit(fn ->
      Application.delete_env(:awards_voter, :nomination_fetcher)
      Application.delete_env(:awards_voter, :music_search)
      Application.delete_env(:awards_voter, :music_search_interval_ms)
      Application.delete_env(:awards_voter, :progress_test_pid)
      Application.delete_env(:awards_voter, :youtube_search)
    end)

    nominee =
      build(:contestant, name: "\"Man I Need\" – Olivia Dean", wiki_url: nil, music_url: nil)

    category = %{
      build(:category)
      | name: "Record of the Year",
        description: nil,
        contestants: [nominee],
        winner: nominee
    }

    show =
      build(:show,
        name: "69th Annual Grammy Awards",
        family: "Grammy",
        categories: [category],
        air_datetime: nil
      )

    previous_nominee = %{nominee | id: Ecto.UUID.generate()}

    previous_category = %{
      category
      | id: Ecto.UUID.generate(),
        description: "An earlier description.",
        contestants: [previous_nominee],
        winner: previous_nominee
    }

    previous = build(:show, family: "Grammy", categories: [previous_category])
    :ok = ShowTable.save([{show.id, show}, {previous.id, previous}])

    conn =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    %{conn: conn, show: show, category: category, nominee: nominee}
  end

  test "reviews and saves movie trailers independently of Wikipedia", %{
    conn: conn,
    show: show,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :youtube_search, Trailers)
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "movie-trailers", "scope" => "show"})
    assert render_async(view) =~ "Official Trailer"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:youtube_url]'][value='']:checked"
           )

    assert ShowTable.get(show.id) == show

    view
    |> form("#details-review", %{"selection" => %{"contestant:#{nominee.id}:youtube_url" => "0"}})
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")
    saved = ShowTable.get(show.id) |> Map.fetch!(:categories) |> hd()
    assert hd(saved.contestants).youtube_url == "https://www.youtube.com/watch?v=abcdefghijk"
    assert saved.winner.id == hd(show.categories).winner.id
  end

  test "fetch options follow the selected source without losing the scope", %{
    conn: conn,
    show: show,
    category: category
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    refute has_element?(view, "input[name='search_saved_trailers']")
    refute has_element?(view, "input[name='refresh_achievements']")

    view
    |> form("#details-fetch", %{source: "game-trailers", scope: "category:#{category.id}"})
    |> render_change()

    assert has_element?(view, "input[name='search_saved_trailers']")
    refute has_element?(view, "input[name='refresh_achievements']")
    assert has_element?(view, "option[value='category:#{category.id}'][selected]")

    view
    |> form("#details-fetch", %{source: "igdb-games", scope: "category:#{category.id}"})
    |> render_change()

    assert has_element?(view, "input[name='refresh_achievements']")
    refute has_element?(view, "input[name='search_saved_trailers']")
  end

  test "reviews a video saved for the same nominee in another category", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    saved_nominee = %{
      nominee
      | id: Ecto.UUID.generate(),
        youtube_url: "https://youtu.be/abcdefghijk"
    }

    other = %{build(:category) | name: "Other category", contestants: [saved_nominee]}
    show = %{show | categories: [category, other]}
    :ok = ShowTable.save([{show.id, show}])

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    render_submit(view, "fetch", %{
      "source" => "movie-trailers",
      "scope" => "category:#{category.id}"
    })

    assert render_async(view) =~ "Previously saved"
    assert render(view) =~ "0 new YouTube searches"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:youtube_url]'][value='']:checked"
           )

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:youtube_url]'][value='0']:not(:checked)"
           )

    view
    |> form("#details-review", %{"selection" => %{"contestant:#{nominee.id}:youtube_url" => "0"}})
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")

    assert hd(hd(ShowTable.get(show.id).categories).contestants).youtube_url ==
             "https://youtu.be/abcdefghijk"
  end

  test "retry shows live request progress beside its button", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :nomination_fetcher, RetryFetcher)
    Application.put_env(:awards_voter, :music_search, ProgressMusic)
    Application.put_env(:awards_voter, :progress_test_pid, self())
    extra = for n <- 1..11, do: build(:contestant, name: "\"Song #{n}\" – Artist", music_url: nil)

    :ok =
      ShowTable.save([
        {show.id, %{show | categories: [%{category | contestants: [nominee | extra]}]}}
      ])

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    assert render_async(view) =~ "Retry skipped Apple searches (2)"
    assert render(view) =~ "Latest fetch or retry: 0 cache hits, 10 new Apple searches."
    assert has_element?(view, "button[name=action]:not([disabled])")

    view |> form("#details-review") |> put_submitter("button[name=action]") |> render_submit()
    assert_receive {:search_started, task}
    assert has_element?(view, "fieldset[disabled] button[name=action][disabled]")
    assert render(view) =~ "Retrying Apple searches: 0 completed"
    assert render(view) =~ "Searching: &quot;Song 10&quot;"

    assert render_submit(view, "save", %{"action" => "retry_skipped"}) =~
             "Wait for the current fetch to finish."

    refute_receive {:search_started, _}
    send(task, :continue)
    assert render_async(view) =~ "Latest fetch or retry: 0 cache hits, 2 new Apple searches."

    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    assert render_async(view) =~ "Latest fetch or retry: 12 cache hits, 0 new Apple searches."
  end

  test "retrying skipped searches keeps selected choices and edited descriptions", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :nomination_fetcher, RetryFetcher)
    extra = for n <- 1..11, do: build(:contestant, name: "\"Song #{n}\" – Artist", music_url: nil)
    category = %{category | contestants: [nominee | extra]}
    :ok = ShowTable.save([{show.id, %{show | categories: [category]}}])
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    assert render_async(view) =~ "Retry skipped Apple searches (2)"

    view
    |> form("#details-review", %{
      "selection" => %{
        "contestant:#{nominee.id}:music_url" => "0",
        "contestant:#{nominee.id}:embed_url" => "0"
      },
      "descriptions" => %{"#{category.id}:0" => "Edited during review"}
    })
    |> put_submitter("button[name=action]")
    |> render_submit()

    html = render_async(view)
    refute html =~ "Retry skipped Apple searches"
    assert html =~ "Edited during review"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:music_url]'][value='0']:checked"
           )

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:embed_url]'][value='0']:checked"
           )

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:wiki_url]']:checked"
           )

    assert html =~ "Song 11"
    assert ShowTable.get(show.id) == %{show | categories: [category]}
  end

  test "reviews source matches and saves only selected values", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    {:ok, view, _} =
      live(
        conn,
        "/admin/shows/#{show.id}/details?category=#{category.id}&contestant=#{nominee.id}"
      )

    view
    |> form("form[phx-submit='fetch']",
      source: "grammys-2027",
      scope: "contestant:#{category.id}:#{nominee.id}"
    )
    |> render_submit()

    html = render_async(view)
    assert html =~ "Olivia Dean"
    assert html =~ "The Art of Loving"
    assert html =~ "An earlier description."
    assert ShowTable.get(show.id) == show

    selections = %{
      "category:#{category.id}:description" => "",
      "contestant:#{nominee.id}:wiki_url" => "0",
      "contestant:#{nominee.id}:embed_url" => "0"
    }

    assert html =~ "Use Apple player"
    view |> form("#details-review", %{"selection" => selections}) |> render_submit()
    assert_redirect(view, "/admin/shows/#{show.id}")
    saved = ShowTable.get(show.id)
    saved_nominee = hd(hd(saved.categories).contestants)
    assert saved_nominee.wiki_url == "https://en.wikipedia.org/wiki/Man_I_Need"
    assert saved_nominee.music_url == nil
    assert saved_nominee.embed_url =~ "music.apple.com"
    assert saved_nominee.spotify_url == nominee.spotify_url
    assert hd(saved.categories).description == nil
    assert saved_nominee.name == nominee.name
    assert hd(saved.categories).winner.id == nominee.id
  end

  test "preserves existing values by default and saves an edited description", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    existing_nominee = %{nominee | wiki_url: "https://en.wikipedia.org/wiki/Olivia_Dean"}

    existing_category = %{
      category
      | description: "Current description",
        contestants: [existing_nominee]
    }

    existing_show = %{show | categories: [existing_category]}
    :ok = ShowTable.save([{show.id, existing_show}])

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    render_async(view)

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:wiki_url]']:not(:checked)"
           )

    assert has_element?(
             view,
             "input[name='selection[category:#{category.id}:description]'][value='']:checked"
           )

    render_submit(view, "save", %{
      "selection" => %{"category:#{category.id}:description" => "0"},
      "descriptions" => %{"#{category.id}:0" => "Edited description"}
    })

    assert_redirect(view, "/admin/shows/#{show.id}")
    saved = ShowTable.get(show.id) |> Map.fetch!(:categories) |> hd()
    assert saved.description == "Edited description"
    assert hd(saved.contestants).wiki_url == existing_nominee.wiki_url
    assert saved.winner.id == nominee.id
  end

  test "rejects stale previews and invalid choices without changing the show", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    render_async(view)

    assert render_submit(view, "save", %{
             "selection" => %{"contestant:#{nominee.id}:music_url" => "99"}
           }) =~ "Invalid selection"

    {:ok, concurrent} = Show.update(show, %{"description" => "Changed elsewhere"})
    :ok = ShowTable.save([{show.id, concurrent}])

    assert render_submit(view, "save", %{
             "selection" => %{"category:#{category.id}:description" => "0"},
             "descriptions" => %{"#{category.id}:0" => "A reviewed description"}
           }) =~ "changed since fetching"

    assert ShowTable.get(show.id) == concurrent
  end

  test "reports a deleted show without saving", %{
    conn: conn,
    show: show,
    nominee: nominee
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    render_async(view)
    ShowTable.delete(show.id)

    assert render_submit(view, "save", %{
             "selection" => %{"contestant:#{nominee.id}:wiki_url" => "0"}
           }) =~ "no longer exists"

    assert ShowTable.get(show.id) == :not_found
  end

  test "uses the source credits to search when a song name has no artist", %{
    conn: conn,
    show: show
  } do
    nominee = build(:contestant, name: "\"Man I Need\"", wiki_url: nil)
    category = %{build(:category) | name: "Song of the Year", contestants: [nominee]}
    :ok = ShowTable.save([{show.id, %{show | categories: [category]}}])
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")
    render_submit(view, "fetch", %{"source" => "grammys-2027", "scope" => "show"})
    html = render_async(view)
    assert html =~ "https://en.wikipedia.org/wiki/Man_I_Need"
    assert html =~ "Man I Need — Olivia Dean"
  end

  test "the detail review requires admin authentication", %{show: show} do
    conn = Phoenix.ConnTest.build_conn() |> get("/admin/shows/#{show.id}/details")
    assert conn.status == 401
  end
end
