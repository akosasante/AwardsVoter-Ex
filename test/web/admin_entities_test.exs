defmodule AwardsVoter.Web.AdminEntitiesTest do
  use AwardsVoter.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import AwardsVoter.Factory
  alias AwardsVoter.Context.Entities
  alias AwardsVoter.Context.Tables.ShowTable

  setup %{conn: conn} do
    first = build(:contestant, name: "Repeated game", image_url: nil)
    second = %{first | id: Ecto.UUID.generate()}
    a = %{build(:category) | name: "Narrative", contestants: [first]}
    b = %{build(:category) | name: "Direction", contestants: [second]}
    show = build(:show, categories: [a, b])
    :ok = ShowTable.save([{show.id, show}])

    conn =
      put_req_header(
        conn,
        "authorization",
        Plug.BasicAuth.encode_basic_auth("test-admin", "test-password")
      )

    %{conn: conn, show: show, first: first, second: second}
  end

  test "links repeated appearances and approves their shared image once", context do
    path = "/admin/shows/#{context.show.id}/entities?nomination=#{context.first.id}"
    {:ok, view, _} = live(context.conn, path)
    entity_id = Entities.nomination(context.first.id).entity_id
    assert entity_id != Entities.nomination(context.second.id).entity_id

    view
    |> form("#link-identities", %{
      "entity_id" => entity_id,
      "nominations" => [context.first.id, context.second.id]
    })
    |> render_submit()

    assert render(view) =~ "Shared changes affect these 2 nominations"

    view
    |> form("#shared-details", %{"details" => %{"image_url" => "https://example.com/shared.jpg"}})
    |> render_submit()

    assert Enum.all?(
             ShowTable.get(context.show.id).categories,
             &(hd(&1.contestants).image_url == "https://example.com/shared.jpg")
           )

    assert has_element?(view, "summary", "Compare versions and source dates")
  end

  test "invalid references and JSON are reported without crashing the editor", context do
    {:ok, invalid, _} =
      live(context.conn, "/admin/shows/#{context.show.id}/entities?nomination=invalid")

    assert has_element?(invalid, "[role='alert']", "Nomination not found.")

    {:ok, view, _} =
      live(
        context.conn,
        "/admin/shows/#{context.show.id}/entities?nomination=#{context.first.id}"
      )

    view
    |> form("#nomination-context", %{"associations" => "{invalid", "overrides" => "{}"})
    |> render_submit()

    assert has_element?(view, "[role='alert']", "Enter valid JSON")

    render_submit(view, "approve", %{
      "base_revision" => "invalid",
      "details" => %{"unrecognized_field" => "value"}
    })

    assert has_element?(view, "[role='alert']", "No shared details were changed.")
  end
end
