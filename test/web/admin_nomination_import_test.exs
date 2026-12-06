defmodule AwardsVoter.Web.AdminNominationImportTest do
  use AwardsVoter.Web.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AwardsVoter.Factory

  alias AwardsVoter.Context.NominationImport
  alias AwardsVoter.Context.Tables.ShowTable

  defmodule Fetcher do
    def fetch("game-awards-2026"), do: {:error, "Source unavailable"}

    def fetch("grammys-2027") do
      source = NominationImport.sources()["grammys-2027"]

      {:ok,
       %{
         source: source,
         fetched_at: ~U[2026-12-05 12:00:00Z],
         categories: [
           %{
             name: "Record of the Year",
             contestants: [%{name: "One", description: "Artist"}],
             pending: false
           },
           %{
             name: "Another Category",
             contestants: [%{name: "Two", description: ""}],
             pending: false
           }
         ]
       }}
    end
  end

  setup %{conn: conn} do
    Application.put_env(:awards_voter, :nomination_fetcher, Fetcher)
    on_exit(fn -> Application.delete_env(:awards_voter, :nomination_fetcher) end)

    {:ok,
     conn:
       put_req_header(
         conn,
         "authorization",
         Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
       )}
  end

  test "previews nominees and creates only selected categories with voting disabled", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/admin/shows/import")
    render_submit(view, "fetch", %{"source" => "grammys-2027"})
    html = render_async(view)
    assert html =~ "Record of the Year"
    assert html =~ "Artist"
    assert html =~ "Televised status is unknown"
    assert has_element?(view, ~s(input[name="selected[]"][value="Record of the Year"][checked]))
    refute has_element?(view, ~s(input[name="selected[]"][value="Another Category"][checked]))

    view
    |> form("#nomination-review",
      name: "69th Annual Grammy Awards",
      air_datetime: "2027-02-08T00:00",
      selected: ["Another Category"]
    )
    |> render_submit()

    assert {"/admin/shows/" <> id, _flash} = assert_redirect(view)
    show = ShowTable.get(id)
    assert show.family == "Grammy"
    assert show.voting_enabled? == false
    assert show.air_datetime == "2027-02-08T00:00"
    assert [%{name: "Another Category", contestants: [%{name: "Two"}]}] = show.categories
    assert show.description =~ "en.wikipedia.org/wiki/69th_Annual_Grammy_Awards"
    assert show.description =~ "2026-12-05"
  end

  test "rejects empty or invalid selections and reports source errors", %{conn: conn} do
    {:ok, view, _} = live(conn, "/admin/shows/import")
    render_submit(view, "fetch", %{"source" => "game-awards-2026"})
    assert render_async(view) =~ "Source unavailable"

    render_submit(view, "fetch", %{"source" => "grammys-2027"})
    render_async(view)

    assert render_submit(view, "create", %{"name" => "Test", "air_datetime" => ""}) =~
             "Select at least one available category"

    assert render_submit(view, "create", %{
             "name" => "Test",
             "air_datetime" => "",
             "selected" => ["Record of the Year", "Not in the source"]
           }) =~ "Invalid category selection"

    assert render_submit(view, "create", %{
             "name" => "Test",
             "air_datetime" => "not a date",
             "selected" => ["Record of the Year"]
           }) =~ "valid UTC air time"

    assert ShowTable.all() == []
  end

  test "compares existing shows without modifying or duplicating them", %{conn: conn} do
    show = build(:show, name: "2027 Grammy Awards")
    :ok = ShowTable.save([{show.id, show}])
    {:ok, view, _} = live(conn, "/admin/shows/import")
    render_submit(view, "fetch", %{"source" => "grammys-2027"})
    assert render_async(view) =~ "Possible existing show found"
    assert render_change(view, "compare", %{"show_id" => show.id}) =~ "Read-only comparison"

    html =
      render_submit(view, "create", %{
        "name" => "69th Annual Grammy Awards",
        "air_datetime" => "",
        "selected" => ["Record of the Year"]
      })

    assert html =~ "possible matching show already exists"
    assert ShowTable.get(show.id) == show
    assert length(ShowTable.all()) == 1
  end

  test "suggests categories from earlier shows and rechecks duplicates on save", %{conn: conn} do
    category = %{
      build(:category)
      | name: "Another Category",
        contestants: [build(:contestant, name: "Earlier nominee")]
    }

    previous = build(:show, name: "2020 Grammy Awards", categories: [category])
    :ok = ShowTable.save([{previous.id, previous}])
    {:ok, view, _} = live(conn, "/admin/shows/import")
    render_submit(view, "fetch", %{"source" => "grammys-2027"})
    assert render_async(view) =~ "used in a previous show"
    assert has_element?(view, ~s(input[value="Another Category"][checked]))
    html = render_change(view, "compare", %{"show_id" => previous.id})
    assert html =~ "Earlier nominee"
    assert html =~ "Two"

    concurrent_show = build(:show, name: "2027 Grammy Awards")
    :ok = ShowTable.save([{concurrent_show.id, concurrent_show}])

    assert render_submit(view, "create", %{
             "name" => "69th Annual Grammy Awards",
             "air_datetime" => "",
             "selected" => ["Record of the Year"]
           }) =~ "possible matching show already exists"

    assert length(ShowTable.all()) == 2
  end
end
