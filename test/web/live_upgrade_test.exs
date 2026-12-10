defmodule AwardsVoter.Web.LiveUpgradeTest do
  use AwardsVoter.Web.ConnCase, async: false

  import AwardsVoter.Factory
  import Phoenix.LiveViewTest

  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Context.Tables.BallotTable

  setup do
    show = build(:show, air_datetime: nil)
    :ok = ShowTable.save([{show.id, show}])

    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Conn.put_req_header(
        "authorization",
        "Basic " <> Base.encode64("test-admin:test-password")
      )

    %{show: show, conn: conn}
  end

  test "renders the show and its nested components", %{conn: conn, show: show} do
    {:ok, _view, html} = live(conn, "/admin/shows/#{show.id}")
    assert html =~ show.name
    assert html =~ hd(show.categories).name
    assert html =~ hd(hd(show.categories).contestants).name
  end

  test "renders artist and example-work links on the admin show and ballot", %{
    conn: conn,
    show: show
  } do
    [category | rest] = show.categories
    [first, second | remaining] = category.contestants
    artist_url = "https://music.apple.com/us/artist/artist/123"
    song_url = "https://music.apple.com/us/song/example/456"
    wiki_url = "https://en.wikipedia.org/wiki/Man_I_Need"
    first = %{first | music_url: artist_url, spotify_url: nil, wiki_url: wiki_url}

    second = %{
      second
      | music_url: song_url,
        music_label: "Example - Artist",
        embed_url: song_url,
        wiki_url: "javascript:alert(1)"
    }

    category = %{category | contestants: [first, second | remaining]}
    show = %{show | categories: [category | rest]}
    :ok = ShowTable.save([{show.id, show}])

    {:ok, admin, _html} = live(conn, "/admin/shows/#{show.id}")
    assert has_element?(admin, ~s(a[href="#{wiki_url}"][target="_blank"]), "Open Wikipedia")
    assert render(admin) =~ "Invalid Wikipedia URL"
    assert has_element?(admin, ~s(a[href="#{artist_url}"]), "View artist on Apple Music")
    assert has_element?(admin, ~s(a[href="https://song.link/#{song_url}"]), "Example - Artist")

    ballot = build(:ballot, show_id: show.id, votes: [])
    :ok = BallotTable.save([{ballot.id, ballot}])
    query = URI.encode_query(%{current_category: category.name})
    {:ok, ballot_view, _html} = live(conn, "/ballots/#{ballot.id}/edit?#{query}")

    assert has_element?(ballot_view, ~s(a[href="#{artist_url}"]), "View artist on Apple Music")

    assert has_element?(
             ballot_view,
             ~s(button[phx-value-show_modal_type="wikipedia"][phx-value-show_modal_content="#{wiki_url}"])
           )

    refute has_element?(ballot_view, ~s([phx-click="update_vote"] a[href="#{wiki_url}"]))
    refute has_element?(ballot_view, ~s|a[href="javascript:alert(1)"]|)

    refute has_element?(ballot_view, ~s(a[href="https://song.link/#{song_url}"]))

    refute has_element?(ballot_view, ~s([phx-click="update_vote"] a[href="#{artist_url}"]))
    refute has_element?(ballot_view, ~s([phx-click="update_vote"] button))

    ballot_view
    |> element(
      ~s(button[phx-value-show_modal_content="https://embed.music.apple.com/us/song/example/456"])
    )
    |> render_click()

    assert has_element?(
             ballot_view,
             ~s(iframe[src="https://embed.music.apple.com/us/song/example/456"])
           )

    assert has_element?(
             ballot_view,
             ~s(a[href="https://song.link/#{song_url}"]),
             "Example - Artist"
           )
  end

  test "updates category and contestant forms when selecting different items", %{
    conn: conn,
    show: show
  } do
    {:ok, view, _html} = live(conn, "/admin/shows/#{show.id}/edit")
    [first, second | _] = show.categories
    [first_contestant, second_contestant | _] = first.contestants

    render_click(view, "show_category", %{"category" => first.name})
    assert has_element?(view, ~s(input[name="category[name]"][value="#{first.name}"]))
    render_click(view, "show_contestant", %{"contestant" => first_contestant.name})

    assert has_element?(
             view,
             ~s(input[name="contestant[name]"][value="#{first_contestant.name}"])
           )

    render_click(view, "show_contestant", %{"contestant" => second_contestant.name})

    assert has_element?(
             view,
             ~s(input[name="contestant[name]"][value="#{second_contestant.name}"])
           )

    render_click(view, "show_category", %{"category" => second.name})
    assert has_element?(view, ~s(input[name="category[name]"][value="#{second.name}"]))
  end

  test "edits and clears legacy Spotify players without losing other nominee details", %{
    conn: conn,
    show: show
  } do
    category = hd(show.categories)
    nominee = hd(category.contestants)
    assert nominee.spotify_url
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")
    render_click(view, "show_category", %{"category" => category.name})
    render_click(view, "show_contestant", %{"contestant" => nominee.name})

    assert has_element?(
             view,
             ~s(input[name="contestant[embed_url]"][value="#{nominee.spotify_url}"])
           )

    render_submit(view, "save_contestant_details", %{
      "contestant" => %{"name" => nominee.name, "embed_url" => "https://evil.example/player"}
    })

    assert render(view) =~ "Enter a valid Apple Music"

    spotify_url = "https://open.spotify.com/embed/track/ABC123"

    render_submit(view, "save_contestant_details", %{
      "contestant" => %{"name" => nominee.name, "embed_url" => spotify_url}
    })

    render_click(view, "submit_save")

    saved =
      ShowTable.get(show.id)
      |> Map.fetch!(:categories)
      |> hd()
      |> Map.fetch!(:contestants)
      |> hd()

    assert saved.embed_url == spotify_url
    assert saved.spotify_url == nil

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")
    render_click(view, "show_category", %{"category" => category.name})
    render_click(view, "show_contestant", %{"contestant" => nominee.name})

    render_submit(view, "save_contestant_details", %{
      "contestant" => %{"name" => nominee.name, "embed_url" => ""}
    })

    render_click(view, "submit_save")

    saved =
      ShowTable.get(show.id)
      |> Map.fetch!(:categories)
      |> hd()
      |> Map.fetch!(:contestants)
      |> hd()

    assert saved.spotify_url == nil
    assert saved.embed_url == nil
    assert saved.description == nominee.description
  end

  test "legacy Spotify players remain available on a ballot", %{conn: conn, show: show} do
    category = hd(show.categories)
    nominee = hd(category.contestants)
    ballot = build(:ballot, show_id: show.id, votes: [])
    :ok = BallotTable.save([{ballot.id, ballot}])
    query = URI.encode_query(%{current_category: category.name})
    {:ok, view, _} = live(conn, "/ballots/#{ballot.id}/edit?#{query}")
    {:ok, url} = AwardsVoter.Context.MusicSearch.player_url(nominee.spotify_url)

    assert has_element?(view, ~s(button[phx-value-show_modal_content="#{url}"]))
    render_click(view, "show_modal", %{"show_modal_type" => "music", "show_modal_content" => url})
    refute has_element?(view, "iframe[title='Media player']")

    render_click(view, "show_modal", %{
      "show_modal_type" => "music",
      "show_modal_content" => url,
      "contestant_id" => Ecto.UUID.generate()
    })

    refute has_element?(view, "iframe[title='Media player']")

    render_click(view, "show_modal", %{
      "show_modal_type" => "music",
      "show_modal_content" => url,
      "contestant_id" => nominee.id
    })

    assert has_element?(view, ~s(iframe[src="#{url}"]))

    assert has_element?(
             view,
             "a[href='https://song.link/https://open.spotify.com/track/6s64FyS9n0XYbGMLH3LOWU']"
           )

    refute render(view) =~ "bg-yellow-200"
  end

  test "new ballots navigate to the requested view or edit page", %{conn: conn, show: show} do
    for {view_only?, voter} <- [{true, "viewer"}, {false, "editor"}] do
      {:ok, view, _html} = live(conn, "/ballots/#{show.id}/new")

      render_hook(view, "submit_new_ballot", %{
        "ballot_voter" => "",
        "userId" => voter,
        "go_to_view" => view_only?,
        "email" => "#{voter}@example.com"
      })

      ballot = BallotTable.get_by_voter_and_show(voter, show.id)
      suffix = if view_only?, do: "", else: "/edit"
      assert_redirect(view, "/ballots/#{ballot.id}#{suffix}")
      assert ballot.ballot_name == "#{voter}@example.com"
    end
  end
end
