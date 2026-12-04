defmodule AwardsVoter.Context.Tables.ShowTableTest do
  use AwardsVoter.DataCase, async: false

  alias AwardsVoter.Context.Tables.ShowTable
  alias AwardsVoter.Context.Models.Show

  test "all/0 should return all the shows in the table" do
    show = build(:show)
    assert [] == ShowTable.all()
    ShowTable.save([{show.id, show}])
    assert [show] == ShowTable.all()
  end

  test "get/1 should return :not_found if show not found in table" do
    assert :not_found == ShowTable.get("some-random-key")
  end

  test "get/1 should return a show if found in the table" do
    show = build(:show)
    assert :not_found == ShowTable.get(show.id)
    ShowTable.save([{show.id, show}])
    assert show == ShowTable.get(show.id)
  end

  test "save/1 should insert and return new show if not already in table" do
    show = build(:show)

    assert :ok = ShowTable.save([{show.id, show}])
    assert [show] == ShowTable.all()
  end

  test "save/1 inserts or updates based on show id" do
    show_1 = build(:show)
    :ok = ShowTable.save([{show_1.id, show_1}])
    assert [show_1] == ShowTable.all()

    show_2 = build(:show)
    new_show = %{show_1 | name: "Updated show", categories: []}

    assert show_1.id == new_show.id
    assert :ok = ShowTable.save([{new_show.id, new_show}, {show_2.id, show_2}])
    assert MapSet.new([new_show, show_2]) == MapSet.new(ShowTable.all())
  end

  test "persists multiple nested categories and contestants created from JSON" do
    {:ok, show} =
      Show.create(%{
        "name" => "Awards",
        "categories" => [
          %{"name" => "First", "contestants" => [%{"name" => "A"}, %{"name" => "B"}]},
          %{"name" => "Second", "contestants" => [%{"name" => "C"}, %{"name" => "D"}]}
        ]
      })

    show = Show.add_id(show)
    assert :ok = ShowTable.save([{show.id, show}])
    stored = ShowTable.get(show.id)
    assert Enum.map(stored.categories, & &1.name) == ["First", "Second"]

    assert Enum.map(stored.categories, fn category ->
             Enum.map(category.contestants, & &1.name)
           end) == [["A", "B"], ["C", "D"]]
  end

  test "delete/1 should return :ok if it successfully deleted show from table" do
    show = build(:show)
    :ok = ShowTable.save([{show.id, show}])
    assert [show] == ShowTable.all()

    assert :ok = ShowTable.delete(show.id)
    assert [] == ShowTable.all()
  end
end
