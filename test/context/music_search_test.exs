defmodule AwardsVoter.Context.MusicSearchTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.MusicSearch

  test "retains valid track candidates and constructs a direct Songlink URL" do
    url = "https://music.apple.com/us/album/man-i-need/1817609404?i=1817609509"

    results = [
      %{
        "trackName" => "Man I Need",
        "artistName" => "Olivia Dean",
        "collectionName" => "The Art of Loving",
        "trackViewUrl" => url
      },
      %{
        "trackName" => "Wrong",
        "artistName" => "Other",
        "trackViewUrl" => "https://example.com/song"
      }
    ]

    assert [%{title: "Man I Need", artist: "Olivia Dean", album: "The Art of Loving", url: ^url}] =
             MusicSearch.candidates(results, :song)

    assert {:ok, "https://song.link/" <> ^url} = MusicSearch.songlink(url)
    assert {:error, :invalid_url} = MusicSearch.songlink("https://music.apple.com.example.com/x")
  end

  test "uses album links rather than track links for album searches" do
    album_url = "https://music.apple.com/us/album/the-art-of-loving/1817609404"

    assert [%{title: "The Art of Loving", artist: "Olivia Dean", url: ^album_url}] =
             MusicSearch.candidates(
               [
                 %{
                   "collectionName" => "The Art of Loving",
                   "artistName" => "Olivia Dean",
                   "collectionViewUrl" => album_url
                 }
               ],
               :album
             )
  end

  test "uses Apple artist pages directly and keeps examples on Songlink" do
    artist_url = "https://music.apple.com/us/artist/taylor-swift/159260351"
    song_url = "https://music.apple.com/us/album/example/123?i=456"

    assert [%{artist: "Taylor Swift", url: ^artist_url, kind: :artist}] =
             MusicSearch.candidates(
               [%{"artistName" => "Taylor Swift", "artistLinkUrl" => artist_url}],
               :artist
             )

    assert {:ok, %{url: ^artist_url, label: "View artist on Apple Music"}} =
             MusicSearch.listening_link(artist_url)

    assert {:error, :invalid_url} = MusicSearch.songlink(artist_url)

    assert {:ok,
            %{url: "https://song.link/" <> ^song_url, label: "Example work: Example — Artist"}} =
             MusicSearch.listening_link(song_url, "Example work: Example — Artist")

    assert {:error, :invalid_url} =
             MusicSearch.listening_link("https://music.apple.com.evil.example/artist/a/1")
  end

  test "normalizes Apple and Spotify player URLs and rejects unsupported links" do
    assert {:ok, "https://embed.music.apple.com/us/album/example/123?i=456"} =
             MusicSearch.player_url("https://music.apple.com/us/album/example/123?i=456")

    assert {:ok, "https://open.spotify.com/embed/track/ABC123?si=abc"} =
             MusicSearch.player_url("https://open.spotify.com/track/ABC123?si=abc")

    assert {:ok, "https://open.spotify.com/embed/track/ABC123"} =
             MusicSearch.player_url("https://embed.spotify.com/embed/track/ABC123")

    for url <- [
          "https://music.apple.com/us/artist/artist/123",
          "https://music.apple.com.evil.example/us/album/example/123",
          "https://open.spotify.com@evil.example/embed/track/ABC123",
          "http://open.spotify.com/track/ABC123"
        ] do
      assert {:error, :invalid_url} = MusicSearch.player_url(url)
    end
  end

  test "reads Retry-After seconds and HTTP dates without trusting invalid headers" do
    assert {:error, %{retry_after: 90, message: message}} =
             MusicSearch.handle_response({:ok, 429, [{"Retry-After", "90"}], ""}, :song)

    assert message =~ "90 seconds"

    assert {:error, %{retry_after: 0}} =
             MusicSearch.handle_response(
               {:ok, 503, [{"retry-after", "Sun, 06 Nov 1994 08:49:37 GMT"}], ""},
               :song
             )

    for header <- ["-1", "invalid"] do
      assert {:error, %{retry_after: nil}} =
               MusicSearch.handle_response({:ok, 429, [{"retry-after", header}], ""}, :song)
    end

    assert {:error, "Apple returned HTTP 500."} =
             MusicSearch.handle_response({:ok, 500, [], ""}, :song)
  end
end
