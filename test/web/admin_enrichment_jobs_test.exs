defmodule AwardsVoter.Web.AdminEnrichmentJobsTest do
  use AwardsVoter.Web.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AwardsVoter.Factory

  alias AwardsVoter.Context.{EnrichmentJobs, Tables.ShowTable}

  defmodule YouTube do
    def search(_title, :game) do
      {:ok,
       [
         %{
           title: "Trailer",
           channel: "Studio",
           url: "https://www.youtube.com/watch?v=abcdefghijk"
         }
       ]}
    end
  end

  defmodule EmptyYouTube do
    def search(_, :game), do: {:ok, []}
  end

  setup %{conn: conn} do
    Application.put_env(:awards_voter, :youtube_search, YouTube)
    on_exit(fn -> Application.delete_env(:awards_voter, :youtube_search) end)

    nominee = build(:contestant, name: "Game", youtube_url: nil, wiki_url: nil)
    category = %{build(:category) | name: "Game of the Year", contestants: [nominee]}

    show =
      build(:show,
        name: "Custom Awards",
        family: "Game Awards",
        subject_tags: ["Video Games"],
        categories: [category]
      )

    :ok = ShowTable.save([{show.id, show}])

    conn =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    %{conn: conn, show: show, category: category, nominee: nominee}
  end

  test "starts background work, reconnects to a draft and saves the reviewed result", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    path = "/admin/shows/#{show.id}/details/automatic"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#background-fetch button[phx-disable-with='Preparing searches…']")
    assert has_element?(view, "select[name='kinds[#{category.id}]'] option[value='game']:checked")

    view
    |> form("#background-fetch", %{"scope" => "show", "kinds" => %{category.id => "game"}})
    |> render_submit()

    job = EnrichmentJobs.latest(show.id)
    assert job.status == "running"
    item = EnrichmentJobs.claim()
    assert item.source == "game-trailers"
    assert :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))

    review_path = "#{path}?job=#{job.id}&item=#{item.id}"
    {:ok, review, _} = live(conn, review_path)
    selection = %{"contestant:#{nominee.id}:youtube_url" => "0"}
    render_change(review, "save_draft", %{"selection" => selection})

    {:ok, reconnected, _} = live(conn, review_path)

    assert has_element?(
             reconnected,
             ~s(input[name="selection[contestant:#{nominee.id}:youtube_url]"][value="0"]:checked)
           )

    reconnected |> form("#background-review-form", %{"selection" => selection}) |> render_submit()

    assert hd(hd(ShowTable.get(show.id).categories).contestants).youtube_url ==
             "https://www.youtube.com/watch?v=abcdefghijk"

    assert EnrichmentJobs.get(show.id, job.id).items
           |> Enum.find(&(&1.id == item.id))
           |> Map.fetch!(:status) == "reviewed"

    refute has_element?(reconnected, "#search-#{item.id}")
    assert has_element?(reconnected, "#search-filters", "Show reviewed searches (1)")
  end

  test "empty successful searches need no review, including existing deep links", %{
    conn: conn,
    show: show,
    category: category
  } do
    Application.put_env(:awards_voter, :youtube_search, EmptyYouTube)
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))
    path = "/admin/shows/#{show.id}/details/automatic?job=#{job.id}"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#search-#{item.id}", "No new details found — no action needed.")
    refute has_element?(view, "#search-#{item.id} a", "Review suggestions")
    assert has_element?(view, "#background-progress", "0 awaiting review, 1 need no action")

    {:ok, deep_link, _} = live(conn, "#{path}&item=#{item.id}")

    assert has_element?(
             deep_link,
             "#background-review",
             "No new details found — no action needed."
           )

    refute has_element?(deep_link, "#background-review-form")
    refute has_element?(deep_link, "#background-review", "Approval updates shared details")
    refute has_element?(deep_link, "#background-review button", "Mark reviewed without saving")
    assert has_element?(deep_link, "#background-review a", "Close review")
  end

  test "partial results still offer review and surface the fetch failure", %{
    conn: conn,
    show: show,
    category: category
  } do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    {:ok, snapshot, preview, fields} = EnrichmentJobs.perform(item)

    :ok =
      EnrichmentJobs.finish(
        item,
        {:partial, snapshot, preview, fields, "Provider request failed.", nil}
      )

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details/automatic?job=#{job.id}")
    assert has_element?(view, "#search-#{item.id}", "Provider request failed.")
    assert has_element?(view, "#search-#{item.id} a", "Review suggestions")
    refute has_element?(view, "#search-#{item.id}", "no action needed")
    assert has_element?(view, "#background-progress", "1 awaiting review, 0 need no action")
  end

  test "failed empty results do not claim no action is needed", %{
    conn: conn,
    show: show,
    category: category
  } do
    Application.put_env(:awards_voter, :youtube_search, EmptyYouTube)
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    {:ok, snapshot, preview, fields} = EnrichmentJobs.perform(item)

    :ok =
      EnrichmentJobs.finish(
        item,
        {:partial, snapshot, preview, fields, "Provider authorization denied.", nil}
      )

    {:ok, view, _} =
      live(conn, "/admin/shows/#{show.id}/details/automatic?job=#{job.id}&item=#{item.id}")

    assert has_element?(view, "#search-#{item.id}", "Provider authorization denied.")
    refute has_element?(view, "#search-#{item.id}", "no action needed")
    refute has_element?(view, "#search-#{item.id} a", "Review suggestions")
    refute has_element?(view, "#background-review", "no action needed")
    assert has_element?(view, "button", "Retry failed searches")
    assert has_element?(view, "#background-progress", "0 awaiting review, 0 need no action")
  end

  test "offers a single fallback type for uncertain or mixed nominees", %{
    conn: conn,
    show: show,
    category: category
  } do
    show = %{show | categories: [%{category | name: "Best Performance"}]}
    :ok = ShowTable.save([{show.id, show}])
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/details/automatic")
    select = "select[name='kinds[#{category.id}]']"
    assert has_element?(view, "#{select} option[value='other']:checked", "Other / mixed")
    refute has_element?(view, "#{select} option[value='unsure']")
  end

  test "opens and closes suggestions inline using live patches", %{
    conn: conn,
    show: show,
    category: category
  } do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))
    path = "/admin/shows/#{show.id}/details/automatic?job=#{job.id}"
    {:ok, view, _} = live(conn, path)

    view |> element("#search-#{item.id} a", "Review suggestions") |> render_click()
    assert_patch(view, "#{path}&item=#{item.id}")
    assert has_element?(view, "#search-#{item.id} #background-review")

    view |> element("#background-review a", "Close review") |> render_click()
    assert_patch(view, path)
    refute has_element?(view, "#background-review")
    assert has_element?(view, "#search-#{item.id}")
  end

  test "hides reviewed searches by default and can reveal them after live updates", %{
    conn: conn,
    show: show,
    category: category
  } do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))
    path = "/admin/shows/#{show.id}/details/automatic?job=#{job.id}"
    {:ok, view, _} = live(conn, path)
    view |> element("#search-#{item.id} a", "Review suggestions") |> render_click()
    view |> element("#background-review button", "Mark reviewed without saving") |> render_click()
    assert_patch(view, path)
    refute has_element?(view, "#search-#{item.id}")

    view |> form("#search-filters", %{"show_reviewed" => "true"}) |> render_change()
    assert has_element?(view, "#search-#{item.id} span", "Reviewed")
    assert has_element?(view, "#search-#{item.id} a", "View reviewed suggestions")
    send(view.pid, :enrichment_changed)
    assert has_element?(view, "#search-#{item.id}")

    view |> element("#search-#{item.id} a", "View reviewed suggestions") |> render_click()
    assert has_element?(view, "#search-#{item.id} #background-review")
    view |> element("#background-review a", "Close review") |> render_click()
    assert has_element?(view, "#search-#{item.id}")

    view |> form("#search-filters", %{"show_reviewed" => "false"}) |> render_change()
    refute has_element?(view, "#search-#{item.id}")

    {:ok, reconnected, _} = live(conn, path)
    refute has_element?(reconnected, "#search-#{item.id}")

    {:ok, deep_link, _} = live(conn, "#{path}&item=#{item.id}")
    assert has_element?(deep_link, "#search-#{item.id} #background-review")
  end

  test "rejects a selected field changed since fetching", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))

    changed = %{nominee | youtube_url: "https://www.youtube.com/watch?v=zzzzzzzzzzz"}

    :ok =
      ShowTable.save([{show.id, %{show | categories: [%{category | contestants: [changed]}]}}])

    {:ok, view, _} =
      live(conn, "/admin/shows/#{show.id}/details/automatic?job=#{job.id}&item=#{item.id}")

    view
    |> form("#background-review-form", %{
      "selection" => %{"contestant:#{nominee.id}:youtube_url" => "0"}
    })
    |> render_submit()

    assert render(view) =~ "changed since fetching"

    assert hd(hd(ShowTable.get(show.id).categories).contestants).youtube_url ==
             changed.youtube_url
  end

  test "preserves unrelated edits made while suggestions are pending", %{
    conn: conn,
    show: show,
    category: category,
    nominee: nominee
  } do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    item = EnrichmentJobs.claim()
    :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))
    :ok = ShowTable.save([{show.id, %{show | description: "Updated independently"}}])

    {:ok, view, _} =
      live(conn, "/admin/shows/#{show.id}/details/automatic?job=#{job.id}&item=#{item.id}")

    view
    |> form("#background-review-form", %{
      "selection" => %{"contestant:#{nominee.id}:youtube_url" => "0"}
    })
    |> render_submit()

    updated = ShowTable.get(show.id)
    assert updated.description == "Updated independently"

    assert hd(hd(updated.categories).contestants).youtube_url ==
             "https://www.youtube.com/watch?v=abcdefghijk"
  end
end
