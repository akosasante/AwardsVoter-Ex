defmodule AwardsVoter.Context.YouTubeSearchTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.YouTubeSearch

  test "validates YouTube URLs before creating an embed" do
    for url <- [
          "https://www.youtube.com/watch?v=abcdefghijk&feature=share",
          "https://youtu.be/abcdefghijk?t=1",
          "https://www.youtube.com/embed/abcdefghijk"
        ] do
      assert {:ok, "https://www.youtube.com/embed/abcdefghijk"} = YouTubeSearch.embed_url(url)
    end

    for url <- [
          "https://evil.test/watch?v=abcdefghijk",
          "https://youtube.com.evil.test/embed/abcdefghijk",
          "https://www.youtube.com:444/embed/abcdefghijk",
          "https://www.youtube.com/watch?v=bad",
          nil
        ] do
      assert {:error, _} = YouTubeSearch.embed_url(url)
    end
  end

  test "builds an embeddable trailer search without putting the key in the URL" do
    request = fn :get, url, headers, "", _options ->
      send(self(), {:request, url, headers})
      {:ok, 200, [], Jason.encode!(%{"items" => []})}
    end

    assert {:ok, []} = YouTubeSearch.search("Example", :game, "test-key", request)
    assert_received {:request, url, [{"x-goog-api-key", "test-key"}]}
    uri = URI.parse(url)
    assert uri.host == "www.googleapis.com"
    assert uri.path == "/youtube/v3/search"

    assert %{
             "q" => "Example game official trailer",
             "type" => "video",
             "videoEmbeddable" => "true"
           } = URI.decode_query(uri.query)

    refute url =~ "test-key"

    assert {:error, message} = YouTubeSearch.search("Example", :game, nil, request)
    assert message =~ "YOUTUBE_API_KEY"
    refute_received {:request, _, _}
  end

  test "parses video candidates and rejects invalid IDs and malformed responses" do
    body =
      Jason.encode!(%{
        "items" => [
          %{
            "id" => %{"videoId" => "abcdefghijk"},
            "snippet" => %{"title" => "Official Trailer", "channelTitle" => "Studio"}
          },
          %{
            "id" => %{"videoId" => "bad"},
            "snippet" => %{"title" => "Bad", "channelTitle" => "Studio"}
          }
        ]
      })

    assert {:ok,
            [
              %{
                title: "Official Trailer",
                channel: "Studio",
                url: "https://www.youtube.com/watch?v=abcdefghijk"
              }
            ]} =
             YouTubeSearch.handle_response({:ok, 200, [], body})

    assert {:error, "YouTube returned an unexpected response."} =
             YouTubeSearch.handle_response({:ok, 200, [], "{}"})

    assert {:error, message} = YouTubeSearch.handle_response({:ok, 403, [], "secret"})
    assert message =~ "403"
    refute message =~ "secret"
  end
end
