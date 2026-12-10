defmodule AwardsVoter.Context.WikidataAchievementsTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.WikidataAchievements

  test "preserves retry deadlines from Wikidata" do
    request = fn _, _, _, _, _ -> {:ok, 503, [{"Retry-After", "42"}], ""} end

    assert {:error, %{message: message, retry_after: 42}} =
             WikidataAchievements.fetch("https://en.wikipedia.org/wiki/Film", request)

    assert message =~ "503"
  end

  defp statement(id, rank \\ "normal") do
    %{"rank" => rank, "mainsnak" => %{"datavalue" => %{"value" => %{"id" => id}}}}
  end

  test "retrieves award and nomination facts with their source" do
    request = fn :get, url, _headers, "", _opts ->
      query = URI.decode_query(URI.parse(url).query)

      body =
        if query["sites"] do
          assert query["titles"] == "Example_film"

          %{
            "entities" => %{
              "Q1" => %{
                "id" => "Q1",
                "labels" => %{"en" => %{"value" => "Example film"}},
                "descriptions" => %{"en" => %{"value" => "film"}},
                "claims" => %{
                  "P166" => [statement("Q2"), statement("Q3", "deprecated")],
                  "P1411" => [statement("Q4")]
                }
              }
            }
          }
        else
          assert query["ids"] == "Q2|Q4"

          %{
            "entities" => %{
              "Q2" => %{"labels" => %{"en" => %{"value" => "Best Film"}}},
              "Q4" => %{"labels" => %{"en" => %{"value" => "Best Director"}}}
            }
          }
        end

      {:ok, 200, [], Jason.encode!(body)}
    end

    assert {:ok, result} =
             WikidataAchievements.fetch("https://en.wikipedia.org/wiki/Example_film", request)

    assert result.name == "Example film"
    assert result.url == "https://www.wikidata.org/wiki/Q1"

    assert Enum.map(result.facts, &{&1["metric"], &1["value"]}) == [
             {"Award received", "Best Film"},
             {"Nominated for", "Best Director"}
           ]
  end

  test "rejects unsafe article URLs without making a request" do
    request = fn _, _, _, _, _ -> flunk("unexpected request") end

    for url <- [
          nil,
          "http://en.wikipedia.org/wiki/Film",
          "https://en.wikipedia.org.evil.test/wiki/Film"
        ] do
      assert {:error, _} = WikidataAchievements.fetch(url, request)
    end
  end

  test "surfaces API errors" do
    request = fn _, _, _, _, _ -> {:ok, 200, [], ~s({"error":{"code":"maxlag"}})} end

    assert {:error, message} =
             WikidataAchievements.fetch("https://en.wikipedia.org/wiki/Film", request)

    assert message =~ "maxlag"
  end
end
