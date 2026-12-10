defmodule AwardsVoter.Web.AchievementReviewTest do
  use AwardsVoter.Web.ConnCase, async: false

  import AwardsVoter.Factory
  import Phoenix.LiveViewTest

  alias AwardsVoter.Context.Tables.ShowTable

  defmodule Provider do
    def fetch(_url) do
      {:ok,
       %{
         name: "Example film",
         description: "film",
         url: "https://www.wikidata.org/wiki/Q1",
         note: nil,
         facts: [
           %{
             "provider" => "Wikidata",
             "metric" => "Award received",
             "value" => "Best Film",
             "source_url" => "https://www.wikidata.org/wiki/Q1",
             "fact_url" => "https://www.wikidata.org/wiki/Q2",
             "source_id" => "Q1:P166:Q2",
             "retrieved_at" => "2026-12-07T00:00:00Z"
           }
         ]
       }}
    end
  end

  defmodule FilmProvider do
    def fetch(_title, :movie) do
      {:ok,
       for id <- [1, 2] do
         %{
           name: "Film #{id}",
           description: "2020",
           url: "https://www.themoviedb.org/movie/#{id}",
           note: nil,
           image_url: "https://image.tmdb.org/t/p/w500/poster#{id}.jpg",
           image_source: %{
             "provider" => "TMDB",
             "source_id" => "TMDB:movie:#{id}:poster",
             "source_url" => "https://www.themoviedb.org/movie/#{id}",
             "image_url" => "https://image.tmdb.org/t/p/w500/poster#{id}.jpg",
             "retrieved_at" => "2026-12-07T00:00:00Z",
             "attribution" => "TMDB poster"
           },
           facts: [
             %{
               "provider" => "TMDB",
               "metric" => "TMDB user rating",
               "value" => "#{id}/10",
               "source_url" => "https://www.themoviedb.org/movie/#{id}",
               "source_id" => "TMDB:movie:#{id}:rating",
               "retrieved_at" => "2026-12-07T00:00:00Z"
             }
           ]
         }
       end}
    end
  end

  defmodule WikiBoxProvider do
    def fetch(_url) do
      {:ok,
       %{
         name: "Example film",
         description: "Wikipedia article, revision 456",
         url: "https://en.wikipedia.org/w/index.php?oldid=456",
         note: "Wikipedia fallback. Verify this is the same film.",
         facts: [
           %{
             "provider" => "Wikipedia",
             "metric" => "Box office",
             "value" => "$2 million",
             "source_url" => "https://en.wikipedia.org/w/index.php?oldid=456",
             "source_id" => "Wikipedia:box-office:12",
             "retrieved_at" => "2026-12-07T00:00:00Z"
           }
         ]
       }}
    end
  end

  defmodule FilmWithRevenue do
    def fetch(_title, :movie) do
      {:ok,
       [
         %{
           name: "Film",
           url: "https://www.themoviedb.org/movie/1",
           description: nil,
           note: nil,
           facts: [%{"provider" => "TMDB", "metric" => "Reported revenue"}]
         }
       ]}
    end
  end

  defmodule FilmUnavailable do
    def fetch(_, :movie), do: {:error, "TMDB is unavailable."}
  end

  defmodule NoWikipedia do
    def fetch(_), do: {:error, "Wikipedia is unavailable."}
  end

  defmodule GameProvider do
    def fetch(_title) do
      {:ok,
       [
         %{
           name: "Example game",
           description: "2020 - PC",
           url: "https://www.igdb.com/games/example-game",
           note: "IGDB critic ratings are not Metacritic scores.",
           facts: [
             %{
               "provider" => "IGDB",
               "metric" => "IGDB critic rating",
               "value" => "90/100 (5 ratings)",
               "source_url" => "https://www.igdb.com/games/example-game",
               "source_id" => "IGDB:game:7:aggregated_rating",
               "retrieved_at" => "2026-12-07T00:00:00Z"
             }
           ]
         }
       ]}
    end
  end

  setup %{conn: conn} do
    Application.put_env(:awards_voter, :wikidata_achievements, Provider)
    Application.put_env(:awards_voter, :wikipedia_box_office, WikiBoxProvider)

    on_exit(fn ->
      Application.delete_env(:awards_voter, :wikidata_achievements)
      Application.delete_env(:awards_voter, :wikipedia_box_office)
    end)

    nominee = build(:contestant, wiki_url: "https://en.wikipedia.org/wiki/Example_film")
    category = %{build(:category) | contestants: [nominee]}
    show = build(:show, air_datetime: nil, categories: [category])
    :ok = ShowTable.save([{show.id, show}])

    conn =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    %{conn: conn, show: show, nominee: nominee, category: category}
  end

  test "explicitly approved facts appear in preview and can be removed", %{
    conn: conn,
    show: show,
    nominee: nominee,
    category: category
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    view
    |> form("form[phx-submit='fetch']", %{source: "wikidata-awards", scope: "show"})
    |> render_submit()

    assert render_async(view) =~ "Example film"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:achievement:0]']:not(:checked)"
           )

    refute ShowTable.get(show.id) |> hd_nominee() |> Map.get(:sourced_achievements) != []

    view
    |> form("#details-review", %{
      "selection" => %{"contestant:#{nominee.id}:achievement:0" => "1"}
    })
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")

    saved = ShowTable.get(show.id) |> hd_nominee()
    assert saved.billboard_stats == nominee.billboard_stats
    assert [%{"value" => "Best Film"}] = saved.sourced_achievements

    {:ok, preview, html} = live(conn, "/admin/shows/#{show.id}/preview")
    assert html =~ "Award received: Best Film"
    assert has_element?(preview, "a[href='https://www.wikidata.org/wiki/Q1']")

    refute has_element?(
             preview,
             "[phx-click='update_vote'] a[href='https://www.wikidata.org/wiki/Q1']"
           )

    {:ok, editor, _} = live(conn, "/admin/shows/#{show.id}/edit")
    render_click(editor, "show_category", %{"category" => category.name})
    render_click(editor, "show_contestant", %{"contestant" => nominee.name})
    render_click(editor, "remove_sourced_achievement", %{"source_id" => "Q1:P166:Q2"})
    render_click(editor, "submit_save", %{})
    assert_redirect(editor, "/admin/shows/#{show.id}")
    assert ShowTable.get(show.id) |> hd_nominee() |> Map.get(:sourced_achievements) == []
  end

  test "only the selected candidate's TMDB fact is saved", %{
    conn: conn,
    show: show,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :tmdb_achievements, FilmProvider)
    on_exit(fn -> Application.delete_env(:awards_voter, :tmdb_achievements) end)

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    view
    |> form("form[phx-submit='fetch']", %{source: "tmdb-movie", scope: "show"})
    |> render_submit()

    assert render_async(view) =~ "Film 2"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:achievement:1]']:not(:checked)"
           )

    view
    |> form("#details-review", %{
      "selection" => %{"contestant:#{nominee.id}:achievement:1" => "1"}
    })
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")

    assert [%{"source_id" => "TMDB:movie:2:rating"}] =
             ShowTable.get(show.id) |> hd_nominee() |> Map.get(:sourced_achievements)

    {:ok, preview, html} = live(conn, "/admin/shows/#{show.id}/preview")
    assert html =~ "TMDB user rating: 2/10"
    assert has_element?(preview, "a[href='https://www.themoviedb.org/movie/2']")
  end

  test "an image can be approved independently and facts remain unchanged", %{
    conn: conn,
    show: show,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :tmdb_achievements, FilmProvider)
    on_exit(fn -> Application.delete_env(:awards_voter, :tmdb_achievements) end)

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    view
    |> form("form[phx-submit='fetch']", %{source: "tmdb-movie", scope: "show"})
    |> render_submit()

    assert render_async(view) =~ "Keep current image"

    view
    |> form("#details-review", %{"selection" => %{"contestant:#{nominee.id}:image" => "1"}})
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")
    saved = ShowTable.get(show.id) |> hd_nominee()
    assert saved.image_url == "https://image.tmdb.org/t/p/w500/poster2.jpg"
    assert saved.sourced_image["source_id"] == "TMDB:movie:2:poster"
    assert saved.sourced_achievements == nominee.sourced_achievements

    {:ok, preview, html} = live(conn, "/admin/shows/#{show.id}/preview")
    assert html =~ "https://image.tmdb.org/t/p/w500/poster2.jpg"
    assert has_element?(preview, "a[href='https://www.themoviedb.org/movie/2']")
  end

  test "previously approved game artwork and facts can be reused independently", %{
    conn: conn,
    show: show,
    nominee: nominee,
    category: category
  } do
    Application.put_env(:awards_voter, :igdb_achievements, GameProvider)
    on_exit(fn -> Application.delete_env(:awards_voter, :igdb_achievements) end)
    :sys.replace_state(AwardsVoter.Context.MusicSearchCache, &%{&1 | entries: %{}})

    image = %{
      "provider" => "IGDB",
      "source_url" => "https://www.igdb.com/games/example-game",
      "source_id" => "IGDB:game:7:cover",
      "retrieved_at" => "2026-12-07T00:00:00Z",
      "image_url" => "https://images.igdb.com/igdb/image/upload/t_cover_big/co123.jpg",
      "attribution" => "IGDB game cover"
    }

    {:ok, game} = GameProvider.fetch(nominee.name)

    saved = %{
      nominee
      | id: Ecto.UUID.generate(),
        image_url: image["image_url"],
        sourced_image: image,
        sourced_achievements: hd(game).facts
    }

    other = %{build(:category) | name: "Other award", contestants: [saved]}
    show = %{show | categories: [category, other]}
    :ok = ShowTable.save([{show.id, show}])

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    view
    |> form("#details-fetch", %{source: "igdb-games", scope: "category:#{category.id}"})
    |> render_change()

    assert has_element?(view, "input[name='refresh_achievements']")
    refute has_element?(view, "input[name='search_saved_trailers']")

    view
    |> form("#details-fetch", %{source: "igdb-games", scope: "category:#{category.id}"})
    |> render_submit()

    html = render_async(view)
    assert html =~ "Previously approved in Other award"
    assert html =~ "0 new lookups"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:image]'][value='']:checked"
           )

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:achievement:0]']:not(:checked)"
           )

    assert ShowTable.get(show.id) == show

    assert render_submit(view, "save", %{
             "selection" => %{"contestant:#{nominee.id}:image" => "999"}
           }) =~ "Invalid selection"

    assert ShowTable.get(show.id) == show

    view
    |> form("#details-review", %{
      "selection" => %{
        "contestant:#{nominee.id}:image" => "0",
        "contestant:#{nominee.id}:achievement:0" => "1"
      }
    })
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")
    updated = ShowTable.get(show.id) |> hd_nominee()
    assert updated.image_url == image["image_url"]
    assert updated.sourced_image == image
    assert updated.sourced_achievements == hd(game).facts
    assert updated.billboard_stats == nominee.billboard_stats
  end

  test "missing TMDB revenue offers an independently approved Wikipedia fallback", %{
    conn: conn,
    show: show,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :tmdb_achievements, FilmProvider)
    on_exit(fn -> Application.delete_env(:awards_voter, :tmdb_achievements) end)

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    view
    |> form("form[phx-submit='fetch']", %{source: "tmdb-movie", scope: "show"})
    |> render_submit()

    assert render_async(view) =~ "Wikipedia fallback"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:achievement:2]']:not(:checked)"
           )

    view
    |> form("#details-review", %{
      "selection" => %{"contestant:#{nominee.id}:achievement:2" => "1"}
    })
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")

    {:ok, preview, html} = live(conn, "/admin/shows/#{show.id}/preview")
    assert html =~ "Box office: $2 million"
    assert has_element?(preview, "a[href='https://en.wikipedia.org/w/index.php?oldid=456']")
    assert has_element?(preview, "a[href='https://creativecommons.org/licenses/by-sa/4.0/']")
  end

  test "fallback preserves the TMDB error and is not fetched when revenue is available", %{
    show: show
  } do
    alias AwardsVoter.Context.ShowEnrichment

    Application.put_env(:awards_voter, :tmdb_achievements, FilmWithRevenue)
    Application.put_env(:awards_voter, :wikipedia_box_office, NoWikipedia)
    on_exit(fn -> Application.delete_env(:awards_voter, :tmdb_achievements) end)
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "tmdb-movie", :show)
    assert [%{achievement: [%{name: "Film", note: nil}]}] = hd(preview.categories).contestants

    Application.put_env(:awards_voter, :tmdb_achievements, FilmUnavailable)
    Application.put_env(:awards_voter, :wikipedia_box_office, WikiBoxProvider)
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "tmdb-movie", :show)
    assert [%{achievement: [%{note: note}]}] = hd(preview.categories).contestants
    assert note =~ "TMDB is unavailable"

    Application.put_env(:awards_voter, :wikipedia_box_office, NoWikipedia)
    assert {:ok, preview} = ShowEnrichment.fetch(show, [], "tmdb-movie", :show)
    assert [%{error: message}] = hd(preview.categories).contestants
    assert message =~ "TMDB is unavailable"
    assert message =~ "Wikipedia is unavailable"
  end

  test "manual Metacritic links are validated and shown in preview", %{
    conn: conn,
    show: show,
    nominee: nominee,
    category: category
  } do
    {:ok, editor, _} = live(conn, "/admin/shows/#{show.id}/edit")
    render_click(editor, "show_category", %{"category" => category.name})
    render_click(editor, "show_contestant", %{"contestant" => nominee.name})

    editor
    |> form("form[phx-submit='save_contestant_details']", %{
      "contestant" => %{"metacritic_url" => "https://evil.test/"}
    })
    |> render_submit()

    assert render(editor) =~ "Enter a valid Metacritic HTTPS URL."

    editor
    |> form("form[phx-submit='save_contestant_details']", %{
      "contestant" => %{"metacritic_url" => "https://www.metacritic.com/movie/example/"}
    })
    |> render_submit()

    render_click(editor, "submit_save", %{})
    assert_redirect(editor, "/admin/shows/#{show.id}")

    assert ShowTable.get(show.id) |> hd_nominee() |> Map.get(:metacritic_url) ==
             "https://www.metacritic.com/movie/example/"

    {:ok, preview, _} = live(conn, "/admin/shows/#{show.id}/preview")
    assert has_element?(preview, "a[href='https://www.metacritic.com/movie/example/']")
  end

  test "IGDB ratings require approval and are attributed in preview", %{
    conn: conn,
    show: show,
    nominee: nominee
  } do
    Application.put_env(:awards_voter, :igdb_achievements, GameProvider)
    on_exit(fn -> Application.delete_env(:awards_voter, :igdb_achievements) end)

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details")

    view
    |> form("form[phx-submit='fetch']", %{source: "igdb-games", scope: "show"})
    |> render_submit()

    assert render_async(view) =~ "not Metacritic"

    assert has_element?(
             view,
             "input[name='selection[contestant:#{nominee.id}:achievement:0]']:not(:checked)"
           )

    view
    |> form("#details-review", %{
      "selection" => %{"contestant:#{nominee.id}:achievement:0" => "1"}
    })
    |> render_submit()

    assert_redirect(view, "/admin/shows/#{show.id}")

    assert [%{"provider" => "IGDB"}] =
             ShowTable.get(show.id) |> hd_nominee() |> Map.get(:sourced_achievements)

    {:ok, preview, html} = live(conn, "/admin/shows/#{show.id}/preview")
    assert html =~ "IGDB critic rating: 90/100"
    assert has_element?(preview, "a[href='https://www.igdb.com/games/example-game']")
  end

  defp hd_nominee(show), do: show.categories |> hd() |> Map.fetch!(:contestants) |> hd()
end
