defmodule AwardsVoter.Context.IgdbAchievements do
  @moduledoc """
  Searches IGDB for reviewable game ratings.
  """

  alias AwardsVoter.Context.Models.Contestant
  alias AwardsVoter.Repo

  @token_endpoint "https://id.twitch.tv/oauth2/token"
  @revoke_endpoint "https://id.twitch.tv/oauth2/revoke"
  @games_endpoint "https://api.igdb.com/v4/games"
  @headers [{"accept", "application/json"}]
  @interval_ms 350

  def fetch(title) do
    fetch(
      title,
      System.get_env("IGDB_CLIENT_ID"),
      System.get_env("IGDB_CLIENT_SECRET"),
      &:hackney.request/5,
      &limited_request/1
    )
  end

  @doc false
  def fetch(title, client_id, secret, request, limit)
      when is_binary(title) and is_function(request, 5) and is_function(limit, 1) do
    with true <- present?(client_id) and present?(secret),
         {:ok, token} <- token(client_id, secret, request),
         result = search_candidates(title, client_id, token, request, limit),
         :ok <- revoke(client_id, token, request) do
      result
    else
      false ->
        {:error, "IGDB is unavailable: IGDB_CLIENT_ID and IGDB_CLIENT_SECRET are required."}

      {:error, _} = error ->
        error
    end
  end

  defp present?(value), do: is_binary(value) and value != ""

  defp search_candidates(title, client_id, token, request, limit) do
    with {:ok, results} <- search(title, client_id, token, request, limit) do
      fallback = fallback_title(title)

      if results == [] and fallback != title do
        fallback_candidates(fallback, client_id, token, request, limit)
      else
        candidates(results)
      end
    end
  end

  defp fallback_candidates(title, client_id, token, request, limit) do
    with {:ok, results} <- search(title, client_id, token, request, limit),
         {:ok, candidates} <- candidates(results) do
      {:ok, Enum.map(candidates, &fallback_note(&1, title))}
    end
  end

  defp fallback_note(candidate, title) do
    %{
      candidate
      | note: "No matches for the full nominee name; searched \"#{title}\". " <> candidate.note
    }
  end

  defp fallback_title(title) do
    case String.split(title, ~r/\s+[–—-]\s+/u, parts: 2) do
      [name, credits] when name != "" and credits != "" ->
        if String.contains?(name, " as "), do: credits, else: name

      _ ->
        title
    end
  end

  defp token(client_id, secret, request) do
    body =
      URI.encode_query(%{
        client_id: client_id,
        client_secret: secret,
        grant_type: "client_credentials"
      })

    headers = [{"content-type", "application/x-www-form-urlencoded"} | @headers]

    case request.(:post, @token_endpoint, headers, body, request_options()) do
      {:ok, 200, _, body} ->
        case Jason.decode(body) do
          {:ok, %{"access_token" => token}} when is_binary(token) and token != "" -> {:ok, token}
          _ -> {:error, "Twitch returned an unexpected authentication response."}
        end

      {:ok, status, headers, _} ->
        AwardsVoter.Context.ProviderRetry.error(
          "Twitch authentication returned HTTP #{status}.",
          headers
        )

      {:error, _} ->
        {:error, "Twitch authentication failed. Check the connection and credentials."}
    end
  end

  defp revoke(client_id, token, request) do
    body = URI.encode_query(%{client_id: client_id, token: token})
    headers = [{"content-type", "application/x-www-form-urlencoded"} | @headers]

    case request.(:post, @revoke_endpoint, headers, body, request_options()) do
      {:ok, 200, _, _} ->
        :ok

      {:ok, status, headers, _} ->
        AwardsVoter.Context.ProviderRetry.error(
          "Twitch token revocation returned HTTP #{status}.",
          headers
        )

      {:error, _} ->
        {:error, "Twitch token revocation failed. Check the connection and try again."}
    end
  end

  defp search(title, client_id, token, request, limit) do
    body =
      "search #{Jason.encode!(title)}; " <>
        "fields name,url,first_release_date,platforms.name,rating,rating_count," <>
        "aggregated_rating,aggregated_rating_count,cover.image_id; limit 5;"

    headers = [{"client-id", client_id}, {"authorization", "Bearer " <> token} | @headers]

    response =
      limit.(fn -> request.(:post, @games_endpoint, headers, body, request_options()) end)

    case response do
      {:ok, 200, _, body} ->
        case Jason.decode(body) do
          {:ok, results} when is_list(results) and length(results) <= 5 -> {:ok, results}
          _ -> {:error, "IGDB returned an unexpected search response."}
        end

      {:ok, status, headers, _} ->
        AwardsVoter.Context.ProviderRetry.error(
          "IGDB returned HTTP #{status}. Check the credentials or quota.",
          headers
        )

      {:error, _} ->
        {:error, "IGDB request failed. Check the connection and try again."}
    end
  end

  defp request_options,
    do: [connect_timeout: 5_000, recv_timeout: 15_000, max_body_size: 2_000_000]

  @doc false
  def limited_request(request) do
    token = Ecto.UUID.bingenerate()

    case acquire_lock(token, System.monotonic_time(:millisecond) + 45_000) do
      :ok ->
        try do
          result = request.()
          Process.sleep(@interval_ms)
          result
        after
          Repo.query!(
            "DELETE FROM enrichment_provider_locks WHERE provider = $1 AND token = $2",
            [
              "igdb",
              token
            ]
          )
        end

      :timeout ->
        {:error, :rate_limiter_busy}
    end
  end

  defp acquire_lock(token, deadline) do
    result =
      Repo.query!(
        """
        INSERT INTO enrichment_provider_locks (provider, token, expires_at)
        VALUES ('igdb', $1, now() + interval '60 seconds')
        ON CONFLICT (provider) DO UPDATE SET token = EXCLUDED.token, expires_at = EXCLUDED.expires_at
        WHERE enrichment_provider_locks.expires_at <= now()
        RETURNING token
        """,
        [token]
      )

    cond do
      result.num_rows == 1 ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        :timeout

      true ->
        Process.sleep(100)
        acquire_lock(token, deadline)
    end
  end

  defp candidates(results) do
    Enum.reduce_while(results, {:ok, []}, fn game, {:ok, candidates} ->
      case candidate(game) do
        {:ok, candidate} -> {:cont, {:ok, [candidate | candidates]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, candidates} -> {:ok, Enum.reverse(candidates)}
      error -> error
    end
  end

  defp candidate(%{"id" => id, "name" => name, "url" => url} = game)
       when is_integer(id) and id > 0 and is_binary(name) and name != "" and is_binary(url) do
    with ^url <- Contestant.achievement_url(url),
         {:ok, description} <- description(game) do
      common = %{
        "provider" => "IGDB",
        "source_url" => url,
        "retrieved_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }

      facts =
        rating(game, "rating", "rating_count", "IGDB user rating", common, id) ++
          rating(
            game,
            "aggregated_rating",
            "aggregated_rating_count",
            "IGDB critic rating",
            common,
            id
          )

      {image_url, sourced_image, image_warning} = cover(game, common, id)

      note =
        Enum.join(
          Enum.reject(
            [
              "Verify the game and edition. IGDB critic ratings are not Metacritic scores.",
              image_warning
            ],
            &is_nil/1
          ),
          " "
        )

      {:ok,
       %{
         name: name,
         description: description,
         url: url,
         facts: facts,
         image_url: image_url,
         image_source: sourced_image,
         note: note
       }}
    else
      _ -> {:error, "IGDB returned an invalid game URL or identity details."}
    end
  end

  defp candidate(_), do: {:error, "IGDB returned an invalid game candidate."}

  defp cover(%{"cover" => %{"image_id" => image_id}}, common, id)
       when is_binary(image_id) do
    if Regex.match?(~r/^[a-zA-Z0-9_]+$/u, image_id) do
      url = "https://images.igdb.com/igdb/image/upload/t_cover_big/#{image_id}.jpg"

      source =
        Map.merge(common, %{
          "source_id" => "IGDB:game:#{id}:cover",
          "image_url" => url,
          "attribution" => "IGDB game cover"
        })

      {url, source, nil}
    else
      {nil, nil, "IGDB returned invalid cover metadata."}
    end
  end

  defp cover(%{"cover" => nil}, _common, _id), do: {nil, nil, nil}

  defp cover(%{"cover" => _cover}, _common, _id),
    do: {nil, nil, "IGDB returned invalid cover metadata."}

  defp cover(_game, _common, _id), do: {nil, nil, nil}

  defp description(game) do
    with {:ok, date} <- release_date(game["first_release_date"]),
         {:ok, platforms} <- platforms(game["platforms"]) do
      {:ok, Enum.join(Enum.reject([date, platforms], &is_nil/1), " · ")}
    end
  end

  defp release_date(nil), do: {:ok, nil}

  defp release_date(seconds) when is_integer(seconds) do
    case DateTime.from_unix(seconds) do
      {:ok, date} -> {:ok, Date.to_iso8601(DateTime.to_date(date))}
      _ -> :error
    end
  end

  defp release_date(_), do: :error

  defp platforms(nil), do: {:ok, nil}

  defp platforms(platforms) when is_list(platforms) do
    if Enum.all?(platforms, &(is_map(&1) and is_binary(&1["name"]))) do
      {:ok, Enum.map_join(platforms, ", ", & &1["name"])}
    else
      :error
    end
  end

  defp platforms(_), do: :error

  defp rating(game, value_key, count_key, label, common, id) do
    case {game[value_key], game[count_key]} do
      {value, count}
      when is_number(value) and value >= 0 and value <= 100 and is_integer(count) and count > 0 ->
        [
          Map.merge(common, %{
            "metric" => label,
            "value" => "#{Float.round(value / 1, 1)}/100 (#{count} ratings)",
            "source_id" => "IGDB:game:#{id}:#{value_key}"
          })
        ]

      _ ->
        []
    end
  end
end
