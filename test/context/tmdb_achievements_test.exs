defmodule AwardsVoter.Context.TmdbAchievementsTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.TmdbAchievements

  test "returns bounded movie candidates with independently reviewable facts" do
    request = fn :get, url, headers, "", _opts ->
      assert {"authorization", "Bearer test-token"} in headers
      uri = URI.parse(url)

      body =
        case uri.path do
          "/3/search/movie" ->
            assert URI.decode_query(uri.query)["query"] == "Example & Film"
            %{"results" => Enum.map(1..4, &%{"id" => &1})}

          "/3/movie/" <> id ->
            %{
              "id" => String.to_integer(id),
              "title" => "Film #{id}",
              "release_date" => "2020-01-01",
              "poster_path" => "/poster#{id}.jpg",
              "vote_average" => 7.5,
              "vote_count" => 12,
              "budget" => 100,
              "revenue" => 200
            }
        end

      {:ok, 200, [], Jason.encode!(body)}
    end

    assert {:ok, [first, second, third]} =
             TmdbAchievements.fetch("Example & Film", :movie, "test-token", request)

    assert Enum.map([first, second, third], & &1.name) == ["Film 1", "Film 2", "Film 3"]
    assert first.url == "https://www.themoviedb.org/movie/1"
    assert first.image_url == "https://image.tmdb.org/t/p/w500/poster1.jpg"
    assert first.image_source["source_id"] == "TMDB:movie:1:poster"

    assert Enum.map(first.facts, & &1["metric"]) == [
             "TMDB user rating",
             "Reported budget",
             "Reported revenue"
           ]

    assert Enum.all?(first.facts, &(&1["source_url"] == first.url))
    assert Enum.at(first.facts, 1)["value"] =~ "currency and region not specified"
  end

  test "TV candidates omit unavailable ratings and film-only amounts" do
    request = fn :get, url, _, "", _ ->
      body =
        if URI.parse(url).path == "/3/search/tv" do
          %{"results" => [%{"id" => 7}]}
        else
          %{
            "id" => 7,
            "name" => "Series",
            "vote_average" => 0,
            "vote_count" => 0,
            "revenue" => 12
          }
        end

      {:ok, 200, [], Jason.encode!(body)}
    end

    assert {:ok, [%{url: "https://www.themoviedb.org/tv/7", facts: []}]} =
             TmdbAchievements.fetch("Series", :tv, "test-token", request)
  end

  test "reports missing credentials, provider failures and malformed responses" do
    no_request = fn _, _, _, _, _ -> flunk("unexpected request") end
    assert {:error, message} = TmdbAchievements.fetch("Film", :movie, nil, no_request)
    assert message =~ "TMDB_ACCESS_TOKEN"

    assert {:error, message} =
             TmdbAchievements.fetch("Film", :movie, "token", fn _, _, _, _, _ ->
               {:ok, 429, [], ""}
             end)

    assert message =~ "429"

    assert {:error, _} =
             TmdbAchievements.fetch("Film", :movie, "token", fn _, _, _, _, _ ->
               {:ok, 200, [], ~s({"results":[{"id":"invalid"}]})}
             end)
  end
end
