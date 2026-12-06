defmodule AwardsVoter.Web.AdminShowNavigationTest do
  use AwardsVoter.Web.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AwardsVoter.Factory

  alias AwardsVoter.Context.Tables.ShowTable

  setup %{conn: conn} do
    category_one = %{
      build(:category)
      | name: "First category",
        contestants: [build(:contestant, name: "First nominee")]
    }

    category_two = %{
      build(:category)
      | name: "Second category",
        contestants: [build(:contestant, name: "Second nominee")]
    }

    show = build(:show, categories: [category_one, category_two], air_datetime: nil)
    :ok = ShowTable.save([{show.id, show}])

    conn =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    %{conn: conn, show: show}
  end

  test "switching categories clears the old nominee selection and preserves applied changes", %{
    conn: conn,
    show: show
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")

    view |> element("button", "First category") |> render_click()
    view |> element("button", "First nominee") |> render_click()
    assert has_element?(view, "section[aria-label='Selected nominee']")

    view
    |> form("form[phx-submit='save_contestant_details']",
      contestant: %{name: "First nominee", description: "Updated credit"}
    )
    |> render_submit()

    assert render(view) =~ "changes that have not been saved"
    view |> element("button", "Second category") |> render_click()
    refute has_element?(view, "section[aria-label='Selected nominee']")
    assert render(view) =~ "Second nominee"

    view |> element("button", "Save show") |> render_click()
    assert_redirect(view, "/admin/shows/#{show.id}")
    assert hd(hd(ShowTable.get(show.id).categories).contestants).description == "Updated credit"
  end

  test "show details renders collapsible categories and retains winner controls", %{
    conn: conn,
    show: show
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}")

    assert has_element?(
             view,
             "details[data-category-name='First category'] summary",
             "First category"
           )

    assert has_element?(view, "input[data-category-search]")

    render_click(view, "set_as_winner", %{
      "category_name" => "First category",
      "contestant_name" => "First nominee"
    })

    assert hd(ShowTable.get(show.id).categories).winner.name == "First nominee"
    assert render(view) =~ "winner: First nominee"
  end

  test "show overview links its description and displays read-only voting states", %{
    conn: conn,
    show: show
  } do
    for enabled <- [false, true] do
      updated_show = %{
        show
        | voting_enabled?: enabled,
          description:
            "Source: https://en.wikipedia.org/wiki/Test_(award). <script>unsafe</script>"
      }

      :ok = ShowTable.save([{show.id, updated_show}])
      {:ok, view, html} = live(conn, "/admin/shows/#{show.id}")

      assert has_element?(
               view,
               "#admin-show-overview #show-voting-status",
               if(enabled, do: "Voting: Enabled", else: "Voting: Disabled")
             )

      refute has_element?(view, "#show-voting-status[phx-click]")
      refute has_element?(view, "#admin-show-overview details")

      assert has_element?(
               view,
               ~s|#admin-show-overview a[href="https://en.wikipedia.org/wiki/Test_(award)"][target="_blank"][rel="noopener noreferrer"]|
             )

      assert html =~ "&lt;script&gt;unsafe&lt;/script&gt;"
      assert has_element?(view, ~s(a[href="/admin/shows/#{show.id}/edit"]), "Edit Show")
      assert ShowTable.get(show.id) == updated_show
    end
  end

  test "discarding nominee edits closes the editor without changing applied show data", %{
    conn: conn,
    show: show
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")
    view |> element("button", "First category") |> render_click()
    view |> element("button", "First nominee") |> render_click()

    assert has_element?(
             view,
             ~s(button[phx-click="discard_contestant"][data-confirm]),
             "Discard unapplied changes"
           )

    view |> element(~s(button[phx-click="discard_contestant"])) |> render_click()
    refute has_element?(view, "section[aria-label='Selected nominee']")

    assert has_element?(
             view,
             ~s(button[phx-value-contestant="First nominee"][aria-expanded="false"])
           )

    view |> element("button", "First nominee") |> render_click()

    assert has_element?(
             view,
             ~s(input[name="contestant[name]"][value="First nominee"])
           )

    assert ShowTable.get(show.id) == show
  end

  test "discarding category edits closes the category and its nominee editor", %{
    conn: conn,
    show: show
  } do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")
    view |> element("button", "First category") |> render_click()
    view |> element("button", "First nominee") |> render_click()
    assert has_element?(view, "section[aria-label='Selected nominee']")

    assert has_element?(
             view,
             ~s(button[phx-click="discard_category"][data-confirm]),
             "Discard unapplied changes"
           )

    view |> element(~s(button[phx-click="discard_category"])) |> render_click()
    refute has_element?(view, "section[aria-label='Selected category']")
    refute has_element?(view, "section[aria-label='Selected nominee']")

    assert has_element?(
             view,
             ~s(button[phx-value-category="First category"][aria-expanded="false"])
           )

    view |> element("button", "First category") |> render_click()
    refute has_element?(view, "section[aria-label='Selected nominee']")
    assert ShowTable.get(show.id) == show
  end

  test "adds a category and nominee through the editor", %{conn: conn, show: show} do
    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")

    view |> element("button", "Add category") |> render_click()

    view
    |> form("form[phx-submit='save_category_details']", new_category: %{name: "New category"})
    |> render_submit()

    view |> element("button", "Add nominee") |> render_click()

    view
    |> form("form[phx-submit='save_contestant_details']", new_contestant: %{name: "New nominee"})
    |> render_submit()

    view |> element("button", "Save show") |> render_click()
    assert_redirect(view, "/admin/shows/#{show.id}")
    category = Enum.find(ShowTable.get(show.id).categories, &(&1.name == "New category"))
    assert [%{name: "New nominee"}] = category.contestants
  end
end
