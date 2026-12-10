defmodule AwardsVoter.Context.NominationImport do
  @moduledoc """
  Fetches and parses the supported ceremonies' Wikipedia nomination lists.
  """

  @sources %{
    "game-awards-2026" => %{
      name: "The Game Awards 2026",
      family: "Game Awards",
      year: "2026",
      url: "https://en.wikipedia.org/wiki/The_Game_Awards_2026",
      official_url: "https://thegameawards.com/nominees",
      expected_categories: 31,
      suggested: ["Game of the Year", "Best Game Direction", "Best Narrative", "Best Performance"]
    },
    "grammys-2027" => %{
      name: "69th Annual Grammy Awards",
      family: "Grammy",
      year: "2027",
      url: "https://en.wikipedia.org/wiki/69th_Annual_Grammy_Awards",
      official_url: "https://www.grammy.com/awards/69th-annual-grammy-awards-2027/",
      expected_categories: 100,
      suggested: [
        "Record of the Year",
        "Album of the Year",
        "Song of the Year",
        "Best New Artist"
      ]
    }
  }

  @max_bytes 4_000_000
  @headers [{"user-agent", "AwardsVoter/1.0 (https://awards.akosua.xyz/)"}]
  @nominee_count_exceptions %{
    "game-awards-2026" => %{
      "Game of the Year" => 6,
      "Games for Impact" => 6,
      "Best Action / Adventure Game" => 6,
      "Best Multiplayer Game" => 6,
      "Best Esports Team" => 6
    },
    "grammys-2027" => %{
      "Record of the Year" => 8,
      "Album of the Year" => 8,
      "Song of the Year" => 8,
      "Best New Artist" => 8,
      "Best Rock Song" => 7,
      "Best Asian Pop Music Performance" => 6,
      "Best Dance/Electronic Recording" => 6,
      "Best Remixed Recording, Non-Classical" => 6,
      "Best Alternative Music Album" => 6,
      "Best Rap Album" => 6,
      "Best Contemporary Christian Music Performance/Song" => 6,
      "Best Música Urbana Album" => 6,
      "Best Reggae Album" => 6,
      "Best Comedy Album" => 6,
      "Best Audio Book, Narration & Storytelling Recording" => 6,
      "Best Engineered Album, Classical" => 6,
      "Best Arrangement, Instrumental and Vocals" => 6
    }
  }

  def sources, do: @sources

  def fetch(key) do
    with {:ok, source} <- Map.fetch(@sources, key),
         {:ok, 200, _headers, html} <-
           :hackney.request(:get, source.url, @headers, "",
             connect_timeout: 5_000,
             recv_timeout: 15_000,
             max_body_size: @max_bytes
           ),
         {:ok, categories} <- parse(key, html) do
      {:ok, %{source: source, categories: categories, fetched_at: DateTime.utc_now()}}
    else
      :error ->
        {:error, "Unsupported award show."}

      {:ok, status, headers, _body} ->
        AwardsVoter.Context.ProviderRetry.error("Wikipedia returned HTTP #{status}.", headers)

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, reason} ->
        {:error, "Could not fetch Wikipedia: #{inspect(reason)}"}
    end
  end

  def parse(key, html) do
    with {:ok, source} <- Map.fetch(@sources, key),
         {:ok, document} <- Floki.parse_document(html),
         {:ok, categories} <- parse_categories(key, document),
         :ok <- validate(categories, source.expected_categories, key) do
      {:ok, categories}
    else
      :error ->
        {:error, "Unsupported award show."}

      {:error, _} ->
        {:error,
         "Nomination page is incomplete or has an unexpected format; no data was imported."}
    end
  end

  defp parse_categories("grammys-2027", document) do
    categories =
      document
      |> Floki.find("table.wikitable td")
      |> Enum.flat_map(fn {"td", _, children} ->
        case Enum.find(children, &category_heading?/1) do
          nil -> []
          heading -> [category(text(heading), children, heading)]
        end
      end)

    {:ok, categories}
  end

  defp parse_categories("game-awards-2026", document) do
    categories =
      document
      |> Floki.find("table.wikitable")
      |> Enum.take(2)
      |> Enum.flat_map(fn table ->
        table
        |> Floki.find("tr")
        |> Enum.chunk_every(2)
        |> Enum.flat_map(&game_row/1)
      end)

    {:ok, categories}
  end

  defp game_row([header, nominees]) do
    names = direct_children(header, "th")
    cells = direct_children(nominees, "td")

    if length(names) == length(cells) do
      Enum.zip_with(names, cells, fn name, {"td", _, children} ->
        category(text(name), children, name)
      end)
    else
      [%{name: "", contestants: [], pending: false}]
    end
  end

  defp game_row(_), do: [%{name: "", contestants: [], pending: false}]

  defp category_heading?({"div", attrs, _}) do
    attrs
    |> List.keyfind("data-mw", 0, {"data-mw", ""})
    |> elem(1)
    |> String.contains?("Award category")
  end

  defp category_heading?(_), do: false

  defp category(name, children, heading) do
    contestants =
      children
      |> Enum.filter(&match?({"ul", _, _}, &1))
      |> Enum.flat_map(&direct_children(&1, "li"))
      |> Enum.map(fn nominee ->
        credits = nominee |> nominee_credits() |> Enum.join("\n")

        %{name: text(nominee), description: credits, links: wiki_links(nominee)}
      end)

    pending = contestants == [] and String.contains?(text(children), "Nominees to be announced")
    %{name: name, contestants: contestants, pending: pending, links: wiki_links(heading)}
  end

  defp wiki_links(node) do
    node
    |> Floki.filter_out("style, sup, ul, ol")
    |> Floki.find("a[href]")
    |> Enum.flat_map(fn {"a", attrs, _} = link ->
      href = attrs |> List.keyfind("href", 0, {"href", ""}) |> elem(1)

      url =
        cond do
          String.starts_with?(href, "https://en.wikipedia.org/wiki/") ->
            href

          String.starts_with?(href, "/wiki/") ->
            "https://en.wikipedia.org" <> href

          String.starts_with?(href, "./") ->
            "https://en.wikipedia.org/wiki/" <> String.slice(href, 2..-1//1)

          true ->
            nil
        end

      if url && text(link) != "", do: [%{name: text(link), url: url}], else: []
    end)
  end

  defp direct_children({_tag, _attrs, children}, tag) do
    Enum.filter(children, fn
      {^tag, _, _} -> true
      _ -> false
    end)
  end

  defp text(node) do
    node
    |> Floki.filter_out("style, sup, ul, ol")
    |> Floki.text()
    |> String.replace(~r/[\s\x{00a0}]+/u, " ")
    |> String.trim()
  end

  defp nominee_credits({_tag, _attrs, children}) do
    Enum.flat_map(children, fn
      {"ul", _, _} = list -> Enum.map(direct_children(list, "li"), &text/1)
      {"ol", _, _} = list -> Enum.map(direct_children(list, "li"), &work_text/1)
      _ -> []
    end)
  end

  defp work_text(node) do
    text = text(node)

    case Regex.run(~r/\s*\(([AST])\)\s*$/, text) do
      [suffix, code] ->
        label = %{"A" => "album", "S" => "single", "T" => "track"}[code]
        String.trim_trailing(text, suffix) <> " (#{label})"

      nil ->
        text
    end
  end

  defp validate(categories, expected, key) do
    names = Enum.map(categories, & &1.name)

    valid =
      length(categories) == expected and length(Enum.uniq(names)) == expected and
        Enum.all?(categories, &valid_category?(&1, key))

    if valid, do: :ok, else: {:error, :incomplete}
  end

  defp valid_category?(category, key) do
    nominee_names = Enum.map(category.contestants, & &1.name)
    expected_count = get_in(@nominee_count_exceptions, [key, category.name]) || 5

    category.name != "" and
      ((category.pending and category.name == "Players' Voice" and nominee_names == []) or
         (length(nominee_names) == expected_count and
            length(Enum.uniq(nominee_names)) == length(nominee_names) and
            Enum.all?(nominee_names, &(&1 != ""))))
  end
end
