defmodule AwardsVoter.Context.WikipediaBoxOffice do
  @moduledoc """
  Retrieves a film infobox's box-office text for explicit review.
  """

  @endpoint "https://en.wikipedia.org/w/api.php"
  @headers [{"user-agent", "AwardsVoter/1.0 (https://awards.akosua.xyz/)"}]

  defguardp positive_integer(value) when is_integer(value) and value > 0

  def fetch(wiki_url), do: fetch(wiki_url, &:hackney.request/5)

  @doc false
  def fetch(wiki_url, request) when is_function(request, 5) do
    with {:ok, title} <- article_title(wiki_url),
         {:ok, page} <- page(title, request),
         {:ok, value} <- box_office(page["text"]) do
      url = "https://en.wikipedia.org/w/index.php?oldid=#{page["revid"]}"

      {:ok,
       %{
         name: page["title"],
         description: "Wikipedia article, revision #{page["revid"]}",
         url: url,
         note:
           "Wikipedia fallback. Verify this is the same film and check the article's citations and scope. Text is from Wikipedia under CC BY-SA 4.0.",
         facts: [
           %{
             "provider" => "Wikipedia",
             "metric" => "Box office",
             "value" => value,
             "source_url" => url,
             "source_id" => "Wikipedia:box-office:#{page["pageid"]}",
             "retrieved_at" => DateTime.utc_now() |> DateTime.to_iso8601()
           }
         ]
       }}
    end
  end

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
        {:error, "Save an English Wikipedia article link to try the box-office fallback."}
    end
  end

  defp article_title(_),
    do: {:error, "Save an English Wikipedia article link to try the box-office fallback."}

  defp page(title, request) do
    params =
      URI.encode_query(%{
        action: "parse",
        page: title,
        prop: "text|revid",
        redirects: "1",
        maxlag: "5",
        format: "json",
        formatversion: "2"
      })

    case request.(:get, @endpoint <> "?" <> params, @headers, "",
           connect_timeout: 5_000,
           recv_timeout: 15_000,
           max_body_size: 4_000_000
         ) do
      {:ok, 200, _, body} ->
        decode_page(body)

      {:ok, status, _, _} ->
        {:error, "Wikipedia returned HTTP #{status}."}

      {:error, _} ->
        {:error, "Wikipedia request failed. Check the connection and try again."}
    end
  end

  defp decode_page(body) do
    case Jason.decode(body) do
      {:ok,
       %{
         "parse" =>
           %{"title" => title, "pageid" => id, "revid" => revision, "text" => text} = page
       }}
      when is_binary(title) and title != "" and positive_integer(id) and
             positive_integer(revision) and is_binary(text) ->
        {:ok, page}

      {:ok, %{"error" => %{"code" => code}}} when is_binary(code) ->
        {:error, "Wikipedia returned an API error: #{code}."}

      _ ->
        {:error, "Wikipedia returned an unexpected article response."}
    end
  end

  defp box_office(html) do
    case Floki.parse_document(html) do
      {:ok, document} ->
        document
        |> box_office_rows()
        |> box_office_value()

      _ ->
        {:error, "Wikipedia returned an invalid article."}
    end
  end

  defp box_office_rows(document) do
    document
    |> Floki.find("table.infobox tr")
    |> Enum.filter(fn row ->
      row |> Floki.find("th") |> Enum.any?(&(String.trim(Floki.text(&1)) == "Box office"))
    end)
  end

  defp box_office_value([row]) do
    case Floki.find(row, "td.infobox-data") do
      [cell] ->
        value =
          cell
          |> Floki.filter_out("sup, style, script")
          |> Floki.text(sep: " ")
          |> String.replace(~r/[\s\x{00a0}]+/u, " ")
          |> String.trim()

        if value != "" and String.length(value) <= 150 do
          {:ok, value}
        else
          {:error, "Wikipedia's box-office figure is empty or too complex to suggest."}
        end

      _ ->
        {:error, "Wikipedia's box-office row is ambiguous."}
    end
  end

  defp box_office_value([]),
    do: {:error, "No box-office figure was found in the Wikipedia infobox."}

  defp box_office_value(_),
    do: {:error, "Wikipedia has multiple box-office rows; check the article manually."}
end
