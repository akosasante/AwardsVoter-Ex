defmodule AwardsVoter.Context.EnrichmentPlanTest do
  use AwardsVoter.DataCase, async: true

  alias AwardsVoter.Context.EnrichmentPlan
  import AwardsVoter.Factory

  test "plans only missing compatible details for a confirmed game" do
    nominee =
      build(:contestant,
        name: "Game",
        image_url: "https://example.com/image.jpg",
        youtube_url: nil,
        wiki_url: nil,
        sourced_achievements: []
      )

    category = %{build(:category) | name: "Game of the Year", contestants: [nominee]}

    show =
      build(:show,
        name: "The Game Awards 2026",
        family: "Game Awards",
        subject_tags: ["Video Games"],
        categories: [category]
      )

    assert {:ok, plan} = EnrichmentPlan.build(show, :show, %{category.id => "game"})

    assert Enum.map(plan.items, & &1.source) == [
             "game-awards-2026",
             "wikidata-awards",
             "game-trailers",
             "igdb-games"
           ]

    assert Enum.find(plan.items, &(&1.source == "igdb-games")).fields == ["achievements"]
    assert EnrichmentPlan.suggested_kind(show, category) == "game"
  end

  test "does not infer game searches for mixed categories or another ceremony" do
    nominee =
      build(:contestant,
        name: "Performer",
        youtube_url: nil,
        wiki_url: nil,
        sourced_achievements: []
      )

    category = %{build(:category) | name: "Best Performance", contestants: [nominee]}

    show =
      build(:show,
        name: "Custom Awards",
        family: "Game Awards",
        subject_tags: ["Video Games", "Books"],
        categories: [category]
      )

    assert EnrichmentPlan.suggested_kind(show, category) == "other"

    assert {:ok, %{items: [%{source: "wikidata-awards"}], warnings: warnings}} =
             EnrichmentPlan.build(show, :show, %{category.id => "other"})

    assert length(warnings) == 3
    assert Enum.any?(warnings, &String.contains?(&1, "type-specific searches were skipped"))

    assert EnrichmentPlan.build(show, :show, %{category.id => "unsure"}) ==
             EnrichmentPlan.build(show, :show, %{category.id => "other"})
  end

  test "requires a supported tag and a valid type for each scoped category" do
    category = %{build(:category) | contestants: [build(:contestant)]}
    show = build(:show, subject_tags: ["Film"], categories: [category])
    assert {:error, _} = EnrichmentPlan.build(show, :show, %{category.id => "game"})
    assert {:error, _} = EnrichmentPlan.build(%{show | subject_tags: ["Music"]}, :show, %{})
    assert {:error, _} = EnrichmentPlan.build(show, {:category, "missing"}, %{})
  end
end
