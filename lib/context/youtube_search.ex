defmodule AwardsVoter.Context.YouTubeSearch do
  @moduledoc """
  Searches public, embeddable YouTube videos for trailer candidates.
  """

  def search(title, medium) when is_binary(title) and medium in [:movie, :game] do
    search(title, medium, System.get_env("YOUTUBE_API_KEY"), &:hackney.request/5)
  end

  def embed_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host, port: 443, userinfo: nil, path: path, query: query}
      when host in ["youtube.com", "www.youtube.com", "m.youtube.com"] ->
        video_id =
          case path do
            "/watch" -> watch_id(query)
            "/embed/" <> id -> id
            _ -> nil
          end

        embed_id(video_id)

      %URI{scheme: "https", host: "youtu.be", port: 443, userinfo: nil, path: "/" <> id} ->
        embed_id(id)

      _ ->
        {:error, "Invalid YouTube video URL."}
    end
  end

  def embed_url(_), do: {:error, "Invalid YouTube video URL."}

  defp watch_id(query) when is_binary(query) do
    case Regex.run(~r/(?:^|&)v=([A-Za-z0-9_-]{11})(?:&|$)/, query) do
      [_, id] -> id
      _ -> nil
    end
  end

  defp watch_id(_), do: nil

  defp embed_id(id) when is_binary(id) do
    if Regex.match?(~r/^[A-Za-z0-9_-]{11}$/, id),
      do: {:ok, "https://www.youtube.com/embed/#{id}"},
      else: {:error, "Invalid YouTube video URL."}
  end

  defp embed_id(_), do: {:error, "Invalid YouTube video URL."}

  @doc false
  def search(title, medium, key, request)
      when is_binary(title) and medium in [:movie, :game] and is_function(request, 5) do
    case key do
      key when is_binary(key) and key != "" ->
        params =
          URI.encode_query(%{
            part: "snippet",
            type: "video",
            videoEmbeddable: "true",
            maxResults: "5",
            q: "#{title} #{medium} official trailer"
          })

        request.(
          :get,
          "https://www.googleapis.com/youtube/v3/search?" <> params,
          [{"x-goog-api-key", key}],
          "",
          connect_timeout: 5_000,
          recv_timeout: 15_000,
          max_body_size: 1_000_000
        )
        |> handle_response()

      _ ->
        {:error, "YouTube search is unavailable: YOUTUBE_API_KEY is not configured."}
    end
  end

  @doc false
  def handle_response({:ok, 200, _, body}) do
    case Jason.decode(body) do
      {:ok, %{"items" => items}} when is_list(items) ->
        {:ok, Enum.flat_map(items, &candidate/1)}

      _ ->
        {:error, "YouTube returned an unexpected response."}
    end
  end

  def handle_response({:ok, status, headers, _}) do
    AwardsVoter.Context.ProviderRetry.error(
      "YouTube returned HTTP #{status}. Check the API key, restrictions, and search quota.",
      headers
    )
  end

  def handle_response({:error, _}),
    do: {:error, "YouTube search failed. Check the connection and try again."}

  defp candidate(%{
         "id" => %{"videoId" => id},
         "snippet" => %{"title" => title, "channelTitle" => channel}
       })
       when is_binary(id) and is_binary(title) and is_binary(channel) do
    if Regex.match?(~r/^[a-zA-Z0-9_-]{11}$/, id) do
      [%{title: title, channel: channel, url: "https://www.youtube.com/watch?v=#{id}"}]
    else
      []
    end
  end

  defp candidate(_), do: []
end
