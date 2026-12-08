defmodule AwardsVoter.Context.WikipediaBoxOfficeTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.WikipediaBoxOffice

  test "retrieves an attributed revision and removes citation markers" do
    request = fn :get, url, _, "", _ ->
      query = URI.decode_query(URI.parse(url).query)
      assert query["page"] == "Example_film"
      assert query["redirects"] == "1"

      {:ok, 200, [],
       Jason.encode!(%{
         "parse" => %{
           "title" => "Example film",
           "pageid" => 12,
           "revid" => 456,
           "text" =>
             ~s(<table class="infobox"><tr><th>Box office</th><td class="infobox-data">$2.9 billion<sup>[1]</sup></td></tr></table>)
         }
       })}
    end

    assert {:ok, candidate} =
             WikipediaBoxOffice.fetch("https://en.wikipedia.org/wiki/Example_film", request)

    assert candidate.url == "https://en.wikipedia.org/w/index.php?oldid=456"

    assert [%{"value" => "$2.9 billion", "source_id" => "Wikipedia:box-office:12"}] =
             candidate.facts

    assert candidate.note =~ "CC BY-SA 4.0"
  end

  test "rejects unsafe article URLs without making a request" do
    request = fn _, _, _, _, _ -> flunk("unexpected request") end

    for url <- [
          nil,
          "http://en.wikipedia.org/wiki/Film",
          "https://en.wikipedia.org.evil.test/wiki/Film"
        ] do
      assert {:error, _} = WikipediaBoxOffice.fetch(url, request)
    end
  end

  test "reports missing, ambiguous, and invalid data instead of guessing" do
    for html <- [
          "<table class='infobox'></table>",
          "<table class='infobox'><tr><th>Box office</th><td class='infobox-data'>A</td></tr><tr><th>Box office</th><td class='infobox-data'>B</td></tr></table>",
          "<table class='infobox'><tr><th>Box office</th><td class='infobox-data'></td></tr></table>"
        ] do
      request = fn _, _, _, _, _ ->
        {:ok, 200, [],
         Jason.encode!(%{
           "parse" => %{"title" => "Film", "pageid" => 1, "revid" => 2, "text" => html}
         })}
      end

      assert {:error, _} = WikipediaBoxOffice.fetch("https://en.wikipedia.org/wiki/Film", request)
    end
  end
end
