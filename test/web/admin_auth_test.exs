defmodule AwardsVoter.Web.AdminAuthTest do
  use AwardsVoter.Web.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AwardsVoter.Factory

  alias AwardsVoter.Context.Tables.ShowTable

  test "admin routes reject missing and invalid credentials", %{conn: conn} do
    for authorization <- [nil, Plug.BasicAuth.encode_basic_auth("test-admin", "wrong")] do
      request =
        if authorization, do: put_req_header(conn, "authorization", authorization), else: conn

      response = get(request, "/admin/shows")
      assert response.status == 401
      assert get_resp_header(response, "www-authenticate") != []
    end
  end

  test "missing configured credentials fail closed", %{conn: conn} do
    previous = Application.get_env(:awards_voter, :admin_credentials)
    on_exit(fn -> Application.put_env(:awards_voter, :admin_credentials, previous) end)
    Application.delete_env(:awards_voter, :admin_credentials)

    conn =
      conn
      |> put_req_header(
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )
      |> get("/admin/shows")

    assert conn.status == 401
  end

  test "show cards link web addresses while escaping description text", %{conn: conn} do
    description =
      ~s|Source: https://en.wikipedia.org/wiki/Example_(film) (license: https://creativecommons.org/licenses/by-sa/4.0/). <script>alert("x")</script> javascript:alert(1) https://[|

    show = build(:show, description: description, air_datetime: nil)
    :ok = ShowTable.save([{show.id, show}])

    conn =
      conn
      |> put_req_header(
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )
      |> get("/admin/shows")

    document = Floki.parse_document!(html_response(conn, 200))
    card = Floki.find(document, "div") |> Enum.find(&(Floki.text(&1) =~ description))
    assert card

    assert Floki.attribute(card, "a[target='_blank']", "href") == [
             "https://en.wikipedia.org/wiki/Example_(film)",
             "https://creativecommons.org/licenses/by-sa/4.0/"
           ]

    assert Floki.attribute(card, "a[target='_blank']", "rel") == [
             "noopener noreferrer",
             "noopener noreferrer"
           ]

    assert Floki.find(card, "script") == []
    assert Floki.text(card) =~ ~s|<script>alert("x")</script> javascript:alert(1)|
  end

  test "an isolated admin LiveView cannot mount without an authenticated session", %{conn: conn} do
    show = build(:show)
    :ok = ShowTable.save([{show.id, show}])

    assert {:error, {:redirect, %{to: "/admin"}}} =
             live_isolated(conn, AwardsVoter.Web.AdminShowEdit, session: %{})
  end

  test "credential rotation revokes a connected admin LiveView", %{conn: conn} do
    previous = Application.get_env(:awards_voter, :admin_credentials)
    on_exit(fn -> Application.put_env(:awards_voter, :admin_credentials, previous) end)

    show = build(:show)
    :ok = ShowTable.save([{show.id, show}])

    conn =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    {:ok, view, _} = live(conn, "/admin/shows/#{show.id}/edit")

    Application.put_env(:awards_voter, :admin_credentials, {"new-admin", "new-password"})
    assert {:error, {:redirect, %{to: "/admin"}}} = render_click(view, "show_add_category", %{})
  end
end
