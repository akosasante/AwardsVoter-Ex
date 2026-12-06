defmodule AwardsVoter.Context.MusicSearch do
  @moduledoc """
  Searches the public iTunes catalog for music-link candidates.
  """

  @headers [{"user-agent", "AwardsVoter/1.0 (https://awards.akosua.xyz/)"}]

  def search(title, artist, kind)
      when is_binary(title) and is_binary(artist) and kind in [:song, :album] do
    search_catalog("#{title} #{artist}", kind)
  end

  def search(name, nil, :artist) when is_binary(name) do
    search_catalog(name, :artist)
  end

  defp search_catalog(term, kind) do
    params =
      URI.encode_query(%{
        term: term,
        country: "US",
        media: "music",
        entity: if(kind == :artist, do: "musicArtist", else: Atom.to_string(kind)),
        limit: "10"
      })

    :hackney.request(:get, "https://itunes.apple.com/search?" <> params, @headers, "",
      connect_timeout: 5_000,
      recv_timeout: 15_000,
      max_body_size: 1_000_000
    )
    |> handle_response(kind)
  end

  @doc false
  def handle_response(response, kind) do
    case response do
      {:ok, 200, _, body} ->
        case Jason.decode(body) do
          {:ok, %{"results" => results}} when is_list(results) ->
            {:ok, candidates(results, kind)}

          _ ->
            {:error, "Apple returned an unexpected response."}
        end

      {:ok, status, headers, _} ->
        seconds = retry_after(headers)

        cond do
          is_integer(seconds) ->
            {:error,
             %{
               message: "Apple returned HTTP #{status}. Retry after #{seconds} seconds.",
               retry_after: seconds
             }}

          status in [429, 503] ->
            {:error,
             %{
               message: "Apple returned HTTP #{status} without providing a retry time.",
               retry_after: nil
             }}

          true ->
            {:error, "Apple returned HTTP #{status}."}
        end

      {:error, reason} ->
        {:error, "Apple search failed: #{inspect(reason)}"}
    end
  end

  defp retry_after(headers) do
    value =
      Enum.find_value(headers, fn {name, value} ->
        if String.downcase(to_string(name)) == "retry-after", do: value
      end)

    if is_binary(value) do
      value = String.trim(value)

      case Integer.parse(value) do
        {seconds, ""} when seconds >= 0 -> seconds
        _ -> retry_after_date(value)
      end
    end
  end

  defp retry_after_date(value) do
    with {{_, _, _}, {_, _, _}} = date <- :hackney_date.parse_http_date(value),
         {:ok, naive} <- NaiveDateTime.from_erl(date),
         {:ok, datetime} <- DateTime.from_naive(naive, "Etc/UTC") do
      max(DateTime.diff(datetime, DateTime.utc_now(), :second), 0)
    else
      _ -> nil
    end
  end

  def candidates(results, kind) do
    Enum.flat_map(results, fn result ->
      {title_key, url_key} =
        case kind do
          :album -> {"collectionName", "collectionViewUrl"}
          :artist -> {"artistName", "artistLinkUrl"}
          :song -> {"trackName", "trackViewUrl"}
        end

      with %{
             ^title_key => title,
             "artistName" => artist,
             ^url_key => url
           }
           when is_binary(title) and is_binary(artist) and is_binary(url) <- result,
           true <- apple_url?(url) do
        [%{title: title, artist: artist, album: result["collectionName"], url: url, kind: kind}]
      else
        _ -> []
      end
    end)
  end

  def songlink(url) do
    if apple_url?(url) and not artist_url?(url),
      do: {:ok, "https://song.link/" <> url},
      else: {:error, :invalid_url}
  end

  def listening_link(url, example_label \\ nil) do
    cond do
      not apple_url?(url) ->
        {:error, :invalid_url}

      artist_url?(url) ->
        {:ok, %{url: url, label: "View artist on Apple Music"}}

      true ->
        {:ok, link} = songlink(url)

        label =
          if is_binary(example_label) and example_label != "",
            do: example_label,
            else: "Listen on Songlink"

        {:ok, %{url: link, label: label}}
    end
  end

  def player_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host, userinfo: nil, port: 443, path: path} = uri
      when host in ["music.apple.com", "embed.music.apple.com", "itunes.apple.com"] and
             is_binary(path) ->
        if Regex.match?(~r{^/[^/]+/(album|song)/[^/]+/\d+/?$}, path),
          do: {:ok, URI.to_string(%{uri | host: "embed.music.apple.com"})},
          else: {:error, :invalid_url}

      %URI{scheme: "https", host: host, userinfo: nil, port: 443, path: path} = uri
      when host in ["open.spotify.com", "embed.spotify.com"] and is_binary(path) ->
        case Regex.run(
               ~r{^/(?:intl-[a-zA-Z-]+/)?(?:embed/)?(track|album|playlist|episode|show)/([a-zA-Z0-9]+)/?$},
               path
             ) do
          [_, type, id] ->
            {:ok, URI.to_string(%{uri | host: "open.spotify.com", path: "/embed/#{type}/#{id}"})}

          _ ->
            {:error, :invalid_url}
        end

      _ ->
        {:error, :invalid_url}
    end
  end

  def player_url(_), do: {:error, :invalid_url}

  def player_source(contestant), do: contestant.embed_url || contestant.spotify_url

  def player(contestant) do
    case player_url(player_source(contestant)) do
      {:ok, url} -> url
      {:error, _} -> nil
    end
  end

  defp artist_url?(url) do
    case URI.parse(url) do
      %URI{path: path} when is_binary(path) ->
        String.starts_with?(path, "/artist/") or
          Regex.match?(~r{^/[^/]+/artist/}, path)

      _ ->
        false
    end
  end

  defp apple_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host, userinfo: nil, port: 443}
      when host in ["music.apple.com", "itunes.apple.com"] ->
        true

      _ ->
        false
    end
  end

  defp apple_url?(_), do: false
end
