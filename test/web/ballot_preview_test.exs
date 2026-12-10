defmodule AwardsVoter.Web.BallotPreviewTest do
  use AwardsVoter.Web.ConnCase, async: false

  import AwardsVoter.Factory
  import Phoenix.LiveViewTest

  alias AwardsVoter.Context.Ballots
  alias AwardsVoter.Context.Tables.{BallotTable, ShowTable}

  setup %{conn: conn} do
    category = %{build(:category) | name: "First & best"}
    other = %{build(:category) | name: "Second"}

    show =
      build(:show,
        air_datetime: nil,
        voting_enabled?: false,
        published?: false,
        categories: [category, other]
      )

    :ok = ShowTable.save([{show.id, show}])

    admin =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    %{conn: conn, admin: admin, show: show, category: category, other: other}
  end

  test "real ballot submission persists the selected category and nomination IDs", %{
    conn: conn,
    show: show,
    category: category
  } do
    :ok = ShowTable.save([{show.id, %{show | published?: true, voting_enabled?: true}}])
    ballot = build(:ballot, show_id: show.id, votes: [])
    :ok = BallotTable.save([{ballot.id, ballot}])
    {:ok, view, _} = live(conn, "/ballots/#{ballot.id}/edit")
    nominee = hd(category.contestants)
    render_click(view, "update_vote", %{"vote" => nominee.id})
    render_click(view, "submit_ballot", %{})
    assert_redirect(view, "/ballots/#{ballot.id}")
    assert [vote] = BallotTable.get_by_id(ballot.id).votes
    assert vote.category.id == category.id
    assert vote.contestant.id == nominee.id
  end

  test "admin preview uses real ballot UI but never saves votes", %{
    conn: conn,
    admin: admin,
    show: show,
    category: category,
    other: other
  } do
    AwardsVoter.Web.Endpoint.subscribe("show:#{show.id}")
    assert get(conn, "/admin/shows/#{show.id}/preview").status == 401

    assert {:error, {:redirect, %{to: "/admin"}}} =
             live_isolated(conn, AwardsVoter.Web.BallotPreview, session: %{})

    {:ok, view, html} = live(admin, "/admin/shows/#{show.id}/preview")
    assert html =~ "Admin ballot preview"
    nominee = hd(category.contestants)
    assert html =~ nominee.billboard_stats
    refute has_element?(view, "#nominee-#{nominee.id} a[href='#{nominee.wiki_url}']")
    view |> element("button", "View Wikipedia for #{nominee.name}") |> render_click()
    assert has_element?(view, "iframe[title='Wikipedia article'][src='#{nominee.wiki_url}']")
    assert has_element?(view, "a[href='#{nominee.wiki_url}']", "Open article")
    render_click(view, "close_modal", %{})
    render_click(view, "update_vote", %{"vote" => nominee.id})
    render_click(view, "next_category", %{"category" => category.id})
    assert_patch(view, "/admin/shows/#{show.id}/preview?current_category=#{other.id}")
    assert render(view) =~ other.name
    render_click(view, "submit_ballot", %{})
    assert render(view) =~ "Preview ballot summary"
    assert render(view) =~ nominee.name
    refute_receive %Phoenix.Socket.Broadcast{event: "ballot_updated"}
    assert Ballots.fetch_ballots_for_show(show.id) == []
    assert ShowTable.get(show.id) == show
    render_click(view, "resume_preview", %{})
    render_click(view, "prev_category", %{"category" => other.id})
    assert render(view) =~ nominee.name
    render_click(view, "reset_vote", %{"category" => category.id})
    render_click(view, "submit_ballot", %{})
    assert render(view) =~ "Not selected"
    assert Ballots.fetch_ballots_for_show(show.id) == []
  end

  test "empty preview and invalid category are handled", %{admin: admin, show: show} do
    :ok = ShowTable.save([{show.id, %{show | categories: []}}])
    {:ok, _view, html} = live(admin, "/admin/shows/#{show.id}/preview?current_category=unknown")
    assert html =~ "no categories"
  end

  test "saved videos are playable without selecting a vote", %{
    admin: admin,
    show: show,
    category: category
  } do
    nominee = hd(category.contestants)
    {:ok, view, _} = live(admin, "/admin/shows/#{show.id}/preview")

    view |> element("button", "Watch video for #{nominee.name}") |> render_click()
    assert has_element?(view, "iframe[title='Media player'][src='#{nominee.youtube_url}']")
    assert has_element?(view, "a[href='#{nominee.youtube_url}']", "Open video")
    render_click(view, "close_modal", %{})
    render_click(view, "submit_ballot", %{})
    assert render(view) =~ "Not selected"
    assert ShowTable.get(show.id) == show
    assert Ballots.fetch_ballots_for_show(show.id) == []
  end

  test "compact ballot cards keep actions and source details separate from voting", %{
    conn: conn,
    admin: admin,
    show: show,
    category: category
  } do
    image = %{
      "provider" => "IGDB",
      "source_url" => "https://www.igdb.com/games/example-game",
      "source_id" => "IGDB:game:7:cover",
      "retrieved_at" => "2026-12-07T00:00:00Z",
      "image_url" => "https://images.igdb.com/igdb/image/upload/t_cover_big/co123.jpg",
      "attribution" => "IGDB game cover"
    }

    [nominee, without_image | others] = category.contestants

    nominee = %{
      nominee
      | image_url: image["image_url"],
        sourced_image: image,
        sourced_achievements: [
          %{
            "metric" => "Box office",
            "value" => "$2 million",
            "provider" => "Wikipedia",
            "source_url" => "https://en.wikipedia.org/w/index.php?oldid=456",
            "retrieved_at" => "2026-12-07T00:00:00Z"
          }
        ]
    }

    category = %{
      category
      | contestants: [
          nominee,
          %{without_image | image_url: nil, wiki_url: "http://example.org/article"} | others
        ]
    }

    [_ | remaining_categories] = show.categories

    show = %{
      show
      | published?: true,
        voting_enabled?: true,
        categories: [category | remaining_categories]
    }

    :ok = ShowTable.save([{show.id, show}])
    ballot = build(:ballot, show_id: show.id, votes: [])
    :ok = BallotTable.save([{ballot.id, ballot}])

    {:ok, view, _} = live(conn, "/ballots/#{ballot.id}/edit")
    card = "#nominee-#{nominee.id}"
    vote = "#{card} button[phx-click='update_vote']"
    assert has_element?(view, "#{vote}[aria-pressed='false']", "Select")
    assert has_element?(view, "#{card} img[src='#{image["image_url"]}']")
    refute has_element?(view, "#nominee-#{without_image.id} img")
    assert has_element?(view, "#nominee-#{without_image.id} a[href='http://example.org/article']")
    refute has_element?(view, "#{card} a[href='#{nominee.wiki_url}']")
    assert has_element?(view, "#{card} details.nominee-achievements:not([open])", "Box office")
    assert has_element?(view, "#{card} details.nominee-achievements summary", "Achievements")

    assert has_element?(
             view,
             "#{card} details.nominee-achievements a[href*='creativecommons.org']"
           )

    assert has_element?(view, "#{card} details:not([open]) a[href='#{image["source_url"]}']")
    assert has_element?(view, "#{card} button[title^='Watch video'] svg[width='20'][height='20']")
    refute has_element?(view, "#{vote} button, #{vote} a")

    view |> element("#{card} button[phx-value-show_modal_type='youtube']") |> render_click()
    assert has_element?(view, "#{vote}[aria-pressed='false']")
    render_click(view, "close_modal", %{})
    view |> element(vote) |> render_click()
    assert has_element?(view, "#{vote}[aria-pressed='true']", "Selected")

    {:ok, preview, _} = live(admin, "/admin/shows/#{show.id}/preview")
    assert has_element?(preview, "#{card} details:not([open]) a[href='#{image["source_url"]}']")
  end

  test "malformed saved video URLs do not break preview", %{admin: admin, show: show} do
    [category | rest] = show.categories
    [nominee | others] = category.contestants
    nominee = %{nominee | youtube_url: "https://example.com/watch?v=abcdefghijk"}
    category = %{category | contestants: [nominee | others]}
    :ok = ShowTable.save([{show.id, %{show | categories: [category | rest]}}])

    {:ok, view, _} = live(admin, "/admin/shows/#{show.id}/preview")
    refute has_element?(view, "button", "Watch video for #{nominee.name}")

    render_click(view, "show_modal", %{
      "show_modal_type" => "youtube",
      "show_modal_content" => "https://evil.test/"
    })

    refute has_element?(view, "iframe[title='Media player']")
  end

  test "credential rotation revokes a connected preview", %{admin: admin, show: show} do
    previous = Application.get_env(:awards_voter, :admin_credentials)
    on_exit(fn -> Application.put_env(:awards_voter, :admin_credentials, previous) end)

    {:ok, view, _} = live(admin, "/admin/shows/#{show.id}/preview")
    Application.put_env(:awards_voter, :admin_credentials, {"new-admin", "new-password"})
    assert {:error, {:redirect, %{to: "/admin"}}} = render_click(view, "submit_ballot", %{})
  end

  test "publication and voting independently control public access", %{conn: conn, show: show} do
    ballot = build(:ballot, show_id: show.id, votes: [])
    :ok = BallotTable.save([{ballot.id, ballot}])
    refute html_response(get(conn, "/"), 200) =~ show.name
    assert redirected_to(get(conn, "/ballots/#{ballot.id}")) == "/"
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/show/#{show.id}/scoreboard")

    published = %{show | published?: true}
    :ok = ShowTable.save([{show.id, published}])
    html = html_response(get(conn, "/"), 200)
    assert html =~ show.name
    assert html =~ "Voting is currently unavailable"
    assert html_response(get(conn, "/ballots/#{ballot.id}"), 200) =~ show.name
    assert {:ok, _view, _} = live(conn, "/show/#{show.id}/scoreboard")
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/ballots/#{show.id}/new")
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/ballots/#{ballot.id}/edit")

    :ok = ShowTable.save([{show.id, %{published | voting_enabled?: true}}])
    {:ok, view, _} = live(conn, "/ballots/#{ballot.id}/edit")
    :ok = ShowTable.save([{show.id, published}])
    assert_redirect(view, "/")

    assert {:error, :voting_unavailable} =
             Ballots.with_open_show(show.id, fn _ -> :should_not_run end)

    assert BallotTable.get_by_id(ballot.id) == ballot
  end

  test "unpublication disconnects a connected public scoreboard", %{conn: conn, show: show} do
    :ok = ShowTable.save([{show.id, %{show | published?: true}}])
    {:ok, view, _} = live(conn, "/show/#{show.id}/scoreboard")
    :ok = ShowTable.save([{show.id, show}])
    assert_redirect(view, "/")
  end
end
