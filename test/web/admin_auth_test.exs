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
