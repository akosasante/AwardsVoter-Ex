defmodule AwardsVoter.Context.TmdbAchievements do
  @moduledoc """
  Searches TMDB for reviewable film and television statistics.
  """

  @endpoint "https://api.themoviedb.org/3"
  @limit 3

  def fetch(title, medium) when medium in [:movie, :tv] do
    fetch(title, medium, System.get_env("TMDB_ACCESS_TOKEN"), &:hackney.request/5)
  end

  @doc false
  def fetch(title, medium, token, request)
      when is_binary(title) and medium in [:movie, :tv] and is_function(request, 5) do
    if is_binary(token) and token != "" do
      params = URI.encode_query(%{query: title, include_adult: "false", page: "1"})

      with {:ok, %{"results" => results}} when is_list(results) <-
             get(request, "/search/#{medium}?" <> params, token),
           {:ok, candidates} <- details(Enum.take(results, @limit), medium, token, request) do
        {:ok, candidates}
      else
        {:error, _} = error -> error
        _ -> {:error, "TMDB returned an unexpected search response."}
      end
    else
      {:error, "TMDB is unavailable: TMDB_ACCESS_TOKEN is not configured."}
    end
  end

  defp details(results, medium, token, request) do
    Enum.reduce_while(results, {:ok, []}, fn
      %{"id" => id}, {:ok, candidates} when is_integer(id) and id > 0 ->
        case get(request, "/#{medium}/#{id}", token) do
          {:ok, %{"id" => ^id} = details} ->
            collect_candidate(candidate(details, medium), candidates)

          {:ok, _} ->
            {:halt, {:error, "TMDB returned an unexpected details response."}}

          {:error, _} = error ->
            {:halt, error}
        end

      _, _ ->
        {:halt, {:error, "TMDB returned an invalid search candidate."}}
    end)
  end

  defp collect_candidate({:ok, candidate}, candidates),
    do: {:cont, {:ok, candidates ++ [candidate]}}

  defp collect_candidate({:error, _} = error, _candidates), do: {:halt, error}

  defp candidate(details, medium) do
    {name_key, date_key} =
      if medium == :movie, do: {"title", "release_date"}, else: {"name", "first_air_date"}

    case details[name_key] do
      name when is_binary(name) and name != "" ->
        id = details["id"]
        url = "https://www.themoviedb.org/#{medium}/#{id}"
        fetched_at = DateTime.utc_now() |> DateTime.to_iso8601()
        common = %{"provider" => "TMDB", "source_url" => url, "retrieved_at" => fetched_at}
        date = details[date_key]

        facts =
          rating(details, common, medium, id) ++
            if(medium == :movie,
              do:
                amount(details, "budget", "Reported budget", common, id) ++
                  amount(details, "revenue", "Reported revenue", common, id),
              else: []
            )

        {image_url, sourced_image, image_warning} = poster(details, common, medium, id)

        note =
          Enum.join(
            Enum.reject(
              [
                "Verify the candidate and figures; TMDB does not identify a currency or region in these API fields.",
                image_warning
              ],
              &is_nil/1
            ),
            " "
          )

        if is_nil(date) or is_binary(date) do
          {:ok,
           %{
             name: name,
             description: date,
             url: url,
             facts: facts,
             image_url: image_url,
             image_source: sourced_image,
             note: note
           }}
        else
          {:error, "TMDB returned an invalid release date."}
        end

      _ ->
        {:error, "TMDB returned a candidate without a title."}
    end
  end

  defp poster(%{"poster_path" => poster_path}, common, medium, id)
       when is_binary(poster_path) do
    if Regex.match?(~r{^/[A-Za-z0-9_.-]+\.(jpg|jpeg|png)$}u, poster_path) do
      url = "https://image.tmdb.org/t/p/w500" <> poster_path

      source =
        Map.merge(common, %{
          "source_id" => "TMDB:#{medium}:#{id}:poster",
          "image_url" => url,
          "attribution" => "TMDB poster"
        })

      {url, source, nil}
    else
      {nil, nil, "TMDB returned invalid poster metadata."}
    end
  end

  defp poster(%{"poster_path" => nil}, _common, _medium, _id), do: {nil, nil, nil}

  defp poster(%{"poster_path" => _poster_path}, _common, _medium, _id),
    do: {nil, nil, "TMDB returned invalid poster metadata."}

  defp poster(_details, _common, _medium, _id), do: {nil, nil, nil}

  defp rating(%{"vote_average" => rating, "vote_count" => count}, common, medium, id)
       when is_number(rating) and rating >= 0 and rating <= 10 and is_integer(count) and count > 0 do
    [
      Map.merge(common, %{
        "metric" => "TMDB user rating",
        "value" => "#{rating}/10 (#{count} ratings)",
        "source_id" => "TMDB:#{medium}:#{id}:rating"
      })
    ]
  end

  defp rating(_, _, _, _), do: []

  defp amount(details, key, label, common, id) do
    case details[key] do
      value when is_number(value) and value > 0 ->
        [
          Map.merge(common, %{
            "metric" => label,
            "value" => "#{value} (currency and region not specified)",
            "source_id" => "TMDB:movie:#{id}:#{key}"
          })
        ]

      _ ->
        []
    end
  end

  defp get(request, path, token) do
    case request.(:get, @endpoint <> path, [{"authorization", "Bearer " <> token}], "",
           connect_timeout: 5_000,
           recv_timeout: 15_000,
           max_body_size: 2_000_000
         ) do
      {:ok, 200, _, body} ->
        case Jason.decode(body) do
          {:ok, %{} = data} -> {:ok, data}
          _ -> {:error, "TMDB returned an unexpected response."}
        end

      {:ok, status, _, _} ->
        {:error, "TMDB returned HTTP #{status}. Check the token or quota."}

      {:error, _} ->
        {:error, "TMDB request failed. Check the connection and try again."}
    end
  end
end
