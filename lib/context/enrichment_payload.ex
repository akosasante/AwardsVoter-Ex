defmodule AwardsVoter.Context.EnrichmentPayload do
  @moduledoc false
  alias AwardsVoter.Context.Models.{Show, Category, Contestant}

  @states ~w(music_state achievement_state trailer_state)a
  @counts ~w(requests cache_hits saved_hits skipped retry_after)a
  @nominee ~w(wiki_url music_note error)a
  @candidates ~w(music trailers achievement)a
  @candidate_fields ~w(title artist album url example channel name facts image_url image_source note)a

  def encode(%Show{} = show),
    do: Jason.encode!(%{version: 1, type: "show", data: Show.to_map(show)})

  def encode(preview) do
    categories =
      Enum.map(preview.categories, fn category ->
        %{
          category: Category.to_map(category.category),
          source_missing: category.source_missing,
          descriptions: [],
          contestants: Enum.map(category.contestants, &encode_nominee/1)
        }
      end)

    states = Map.new(@states, fn key -> {key, Map.take(Map.get(preview, key, %{}), @counts)} end)
    Jason.encode!(%{version: 1, type: "preview", data: Map.put(states, :categories, categories)})
  end

  def decode(nil), do: nil

  def decode(value) do
    case Jason.decode!(value) do
      %{"version" => 1, "type" => "show", "data" => data} ->
        Ecto.embedded_load(Show, data, :json)

      %{"version" => 1, "type" => "preview", "data" => data} ->
        categories =
          Enum.map(data["categories"], fn category ->
            %{
              category: Ecto.embedded_load(Category, category["category"], :json),
              source_missing: category["source_missing"],
              descriptions: [],
              contestants: Enum.map(category["contestants"], &decode_nominee/1)
            }
          end)

        states =
          Map.new(@states, fn key -> {key, atom_keys(data[Atom.to_string(key)], @counts)} end)

        Map.put(states, :categories, categories)

      _ ->
        raise ArgumentError, "Unsupported enrichment payload version"
    end
  end

  defp encode_nominee(nominee) do
    candidates =
      Map.take(nominee, @candidates)
      |> Map.new(fn {key, values} ->
        {key, if(values, do: Enum.map(values, &Map.take(&1, @candidate_fields)))}
      end)

    nominee
    |> Map.take(@nominee)
    |> Map.merge(candidates)
    |> Map.put(:contestant, Map.from_struct(nominee.contestant))
  end

  defp decode_nominee(nominee) do
    candidates =
      atom_keys(nominee, @candidates)
      |> Map.new(fn {key, values} ->
        {key, if(values, do: Enum.map(values, &atom_keys(&1, @candidate_fields)))}
      end)

    nominee
    |> atom_keys(@nominee)
    |> Map.merge(candidates)
    |> Map.put(:pending_searches, [])
    |> Map.put(:contestant, Ecto.embedded_load(Contestant, nominee["contestant"], :json))
  end

  defp atom_keys(map, fields) do
    for field <- fields,
        Map.has_key?(map, Atom.to_string(field)),
        into: %{},
        do: {field, Map.fetch!(map, Atom.to_string(field))}
  end
end
