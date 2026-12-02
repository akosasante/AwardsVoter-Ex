defmodule AwardsVoter.Web.LiveUpgradeTest do
  use AwardsVoter.Web.ConnCase, async: false

  import AwardsVoter.Factory
  import Phoenix.LiveViewTest

  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Context.Tables.BallotTable

  setup do
    {:ok, _} = Application.ensure_all_started(:awards_voter)
    show = build(:show, air_datetime: nil)
    :ok = ShowTable.save([{show.id, show}])

    on_exit(fn ->
      for ballot <- BallotTable.all_ballots_for_show(show.id), do: BallotTable.delete(ballot.id)
      ShowTable.delete(show.id)
    end)

    %{show: show}
  end

  test "renders the show and its nested components", %{conn: conn, show: show} do
    {:ok, _view, html} = live(conn, "/admin/shows/#{show.id}")
    assert html =~ show.name
    assert html =~ hd(show.categories).name
    assert html =~ hd(hd(show.categories).contestants).name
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
