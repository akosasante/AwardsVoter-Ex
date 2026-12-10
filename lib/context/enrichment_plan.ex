defmodule AwardsVoter.Context.EnrichmentPlan do
  @moduledoc """
  Plans missing detail searches without inferring an individual's type from a show tag.
  """

  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.NominationImport

  @game_categories [
    "Game of the Year",
    "Best Game Direction",
    "Best Narrative",
    "Best Art Direction",
    "Best Score and Music",
    "Best Audio Design",
    "Innovation in Accessibility",
    "Games for Impact",
    "Best Ongoing Game",
    "Best Community Support",
    "Best Independent Game",
    "Best Debut Indie Game",
    "Best Mobile Game",
    "Best VR / AR Game",
    "Best Action Game",
    "Best Action / Adventure Game",
    "Best RPG",
    "Best Fighting Game",
    "Best Family Game",
    "Best Sim / Strategy Game",
    "Best Sports / Racing Game",
    "Best Multiplayer Game"
  ]

  def suggested_kind(%Show{family: "Game Awards"}, %{name: name})
      when name in @game_categories,
      do: "game"

  def suggested_kind(%Show{family: "Grammy"}, _category), do: "music"
  def suggested_kind(%Show{}, _category), do: "other"

  def build(%Show{} = show, scope, kinds) when is_map(kinds) do
    with {:ok, categories} <- categories(show, scope),
         :ok <- validate_kinds(categories, kinds),
         :ok <- supported_tags(show) do
      source = nomination_source(show)

      items =
        for {category, contestants} <- categories,
            contestant <- contestants,
            item <- items_for(show, category, contestant, kinds[category.id], source),
            do: item

      warnings =
        []
        |> warn_missing_source(source)
        |> warn_unsupported_tags(show.subject_tags || [])
        |> warn_uncertain(categories, kinds)

      {:ok, %{items: items, warnings: warnings, nomination_source: source}}
    end
  end

  def build(_, _, _), do: {:error, "Invalid enrichment options."}

  defp categories(show, :show), do: {:ok, Enum.map(show.categories, &{&1, &1.contestants})}

  defp categories(show, {:category, id}) do
    case Enum.filter(show.categories, &(&1.id == id)) do
      [category] -> {:ok, [{category, category.contestants}]}
      _ -> {:error, "The selected category no longer exists."}
    end
  end

  defp categories(show, {:contestant, category_id, contestant_id}) do
    with {:ok, [{category, contestants}]} <- categories(show, {:category, category_id}),
         [contestant] <- Enum.filter(contestants, &(&1.id == contestant_id)) do
      {:ok, [{category, [contestant]}]}
    else
      _ -> {:error, "The selected nominee no longer exists."}
    end
  end

  defp categories(_, _), do: {:error, "Invalid fetch scope."}

  defp supported_tags(show) do
    if Enum.any?(show.subject_tags || [], &(&1 in ["Video Games", "Music"])),
      do: :ok,
      else: {:error, "Select Video Games or Music in the show subject tags first."}
  end

  defp validate_kinds(categories, kinds) do
    if Enum.all?(categories, fn {category, _} ->
         Map.get(kinds, category.id) in ["game", "music", "other", "unsure"]
       end),
       do: :ok,
       else: {:error, "Choose a nominee type for every category in the selected scope."}
  end

  defp nomination_source(show) do
    matches =
      Enum.filter(NominationImport.sources(), fn {_key, source} ->
        source.name == show.name and source.family == show.family
      end)

    case matches do
      [{key, _}] -> key
      _ -> nil
    end
  end

  defp items_for(show, category, contestant, kind, source) do
    tags = show.subject_tags || []

    nomination_items(category, contestant, kind, tags, source) ++
      wikidata_items(category, contestant) ++ game_items(category, contestant, kind, tags)
  end

  defp nomination_items(category, contestant, kind, tags, source) do
    music_missing =
      blank?(contestant.music_url) or
        (blank?(contestant.embed_url) and blank?(contestant.spotify_url))

    nomination_fields =
      []
      |> add_if(blank?(contestant.wiki_url), "wiki_url")
      |> add_if(kind == "music" and "Music" in tags and music_missing, "music")

    if source && nomination_fields != [],
      do: [item(category, contestant, source, nomination_fields)],
      else: []
  end

  defp wikidata_items(category, contestant) do
    if missing_metric?(contestant, "Wikidata", ["Award received", "Nominated for"]),
      do: [item(category, contestant, "wikidata-awards", ["achievements"])],
      else: []
  end

  defp game_items(category, contestant, kind, tags) do
    if kind == "game" and "Video Games" in tags do
      fields = game_fields(contestant)

      []
      |> add_item_if(blank?(contestant.youtube_url), category, contestant, "game-trailers", [
        "youtube_url"
      ])
      |> add_item_if(fields != [], category, contestant, "igdb-games", fields)
    else
      []
    end
  end

  defp game_fields(contestant) do
    []
    |> add_if(blank?(contestant.image_url), "image")
    |> add_if(
      missing_metric?(contestant, "IGDB", ["IGDB user rating", "IGDB critic rating"]),
      "achievements"
    )
  end

  defp missing_metric?(contestant, provider, metrics) do
    existing =
      for %{"provider" => ^provider, "metric" => metric} <- contestant.sourced_achievements || [],
          do: metric

    Enum.any?(metrics, &(&1 not in existing))
  end

  defp item(category, contestant, source, fields) do
    %{category_id: category.id, contestant_id: contestant.id, source: source, fields: fields}
  end

  defp add_item_if(items, true, category, contestant, source, fields),
    do: items ++ [item(category, contestant, source, fields)]

  defp add_item_if(items, false, _category, _contestant, _source, _fields), do: items
  defp add_if(items, true, value), do: items ++ [value]
  defp add_if(items, false, _value), do: items
  defp blank?(value), do: is_nil(value) or (is_binary(value) and String.trim(value) == "")

  defp warn_missing_source(warnings, nil),
    do:
      warnings ++
        [
          "No supported nomination page uniquely matches this show and family. Wikipedia and music suggestions require manual fetching."
        ]

  defp warn_missing_source(warnings, _source), do: warnings

  defp warn_unsupported_tags(warnings, tags) do
    unsupported = Enum.filter(tags, &(&1 in ["TV", "Film", "Books"]))

    if unsupported == [],
      do: warnings,
      else:
        warnings ++
          ["Automatic presets are not yet available for: #{Enum.join(unsupported, ", ")}."]
  end

  defp warn_uncertain(warnings, categories, kinds) do
    if Enum.any?(categories, fn {category, _} -> kinds[category.id] in ["other", "unsure"] end),
      do:
        warnings ++
          ["Some categories are marked other or mixed; type-specific searches were skipped."],
      else: warnings
  end
end
