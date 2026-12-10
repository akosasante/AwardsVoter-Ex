defmodule AwardsVoter.Context.WikidataAchievements do
  @moduledoc """
  Finds award statements for an already-reviewed English Wikipedia article.
  """

  @endpoint "https://www.wikidata.org/w/api.php"
  @headers [{"user-agent", "AwardsVoter/1.0 (https://awards.akosua.xyz/)"}]
  @limit 50

  def fetch(wiki_url), do: fetch(wiki_url, &:hackney.request/5)

  @doc false
  def fetch(wiki_url, request) when is_function(request, 5) do
    with {:ok, title} <- article_title(wiki_url),
         {:ok, %{"entities" => entities}} when is_map(entities) <-
           query(request, %{
             action: "wbgetentities",
             sites: "enwiki",
             titles: title,
             props: "claims|labels|descriptions",
             languages: "en",
             redirects: "yes"
           }),
         {:ok, entity} <- unique_entity(entities),
         statements <- statements(entity),
         {:ok, labels} <- award_labels(statements, request) do
      selected = Enum.take(statements, @limit)
      fetched_at = DateTime.utc_now() |> DateTime.to_iso8601()
      entity_id = entity["id"]

      facts =
        Enum.flat_map(selected, fn {property, award_id} ->
          award_fact(Map.get(labels, award_id), property, award_id, entity_id, fetched_at)
        end)

      {:ok,
       %{
         name: get_in(entity, ["labels", "en", "value"]) || title,
         description: get_in(entity, ["descriptions", "en", "value"]),
         url: "https://www.wikidata.org/wiki/#{entity_id}",
         facts: facts,
         note:
           [
             if(length(statements) > @limit,
               do:
                 "Only the first #{@limit} award statements are shown; review the Wikidata page for the rest."
             ),
             if(length(facts) < length(selected),
               do: "Some statements have no English label and are not shown."
             )
           ]
           |> Enum.reject(&is_nil/1)
           |> Enum.join(" ")
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, "Wikidata returned an unexpected response."}
    end
  end

  defp award_fact(label, property, award_id, entity_id, fetched_at)
       when is_binary(label) and label != "" do
    [
      %{
        "provider" => "Wikidata",
        "metric" => if(property == "P166", do: "Award received", else: "Nominated for"),
        "value" => label,
        "source_url" => "https://www.wikidata.org/wiki/#{entity_id}",
        "fact_url" => "https://www.wikidata.org/wiki/#{award_id}",
        "source_id" => "#{entity_id}:#{property}:#{award_id}",
        "retrieved_at" => fetched_at
      }
    ]
  end

  defp award_fact(_label, _property, _award_id, _entity_id, _fetched_at), do: []

  defp article_title(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{
        scheme: "https",
        host: "en.wikipedia.org",
        port: 443,
        userinfo: nil,
        path: "/wiki/" <> title
      }
      when title != "" ->
        {:ok, URI.decode(title)}

      _ ->
        {:error, "Save an English Wikipedia article link before fetching Wikidata awards."}
    end
  end

  defp article_title(_),
    do: {:error, "Save an English Wikipedia article link before fetching Wikidata awards."}

  defp unique_entity(entities) do
    case Map.values(entities) do
      [%{"id" => id, "claims" => claims} = entity] when is_binary(id) and is_map(claims) ->
        if Regex.match?(~r/^Q[1-9]\d*$/, id),
          do: {:ok, entity},
          else: {:error, "Wikidata returned an invalid entity."}

      _ ->
        {:error, "No unique Wikidata item was found for this Wikipedia article."}
    end
  end

  defp statements(%{"claims" => claims}) do
    for property <- ["P166", "P1411"],
        statement <- Map.get(claims, property, []),
        statement["rank"] != "deprecated",
        id = get_in(statement, ["mainsnak", "datavalue", "value", "id"]),
        is_binary(id),
        Regex.match?(~r/^Q[1-9]\d*$/, id),
        uniq: true,
        do: {property, id}
  end

  defp award_labels([], _request), do: {:ok, %{}}

  defp award_labels(statements, request) do
    ids = statements |> Enum.take(@limit) |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    case query(request, %{
           action: "wbgetentities",
           ids: Enum.join(ids, "|"),
           props: "labels",
           languages: "en"
         }) do
      {:ok, %{"entities" => entities}} when is_map(entities) ->
        {:ok,
         Map.new(entities, fn {id, entity} -> {id, get_in(entity, ["labels", "en", "value"])} end)}

      {:error, _} = error ->
        error

      _ ->
        {:error, "Wikidata returned an unexpected award-label response."}
    end
  end

  defp query(request, params) do
    params = Map.merge(params, %{format: "json", formatversion: "2", maxlag: "5"})
    url = @endpoint <> "?" <> URI.encode_query(params)

    case request.(:get, url, @headers, "",
           connect_timeout: 5_000,
           recv_timeout: 15_000,
           max_body_size: 2_000_000
         ) do
      {:ok, 200, _, body} ->
        case Jason.decode(body) do
          {:ok, %{"error" => error}} ->
            {:error, "Wikidata returned an API error: #{Map.get(error, "code", "unknown")}."}

          {:ok, %{} = data} ->
            {:ok, data}

          _ ->
            {:error, "Wikidata returned invalid JSON."}
        end

      {:ok, status, headers, _} ->
        AwardsVoter.Context.ProviderRetry.error("Wikidata returned HTTP #{status}.", headers)

      {:error, reason} ->
        {:error, "Wikidata request failed: #{inspect(reason)}"}
    end
  end
end
