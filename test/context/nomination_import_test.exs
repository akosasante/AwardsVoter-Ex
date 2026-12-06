defmodule AwardsVoter.Context.NominationImportTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.NominationImport

  test "parses categories and keeps nested credits separate from nominees" do
    html =
      for category <- 1..100,
          into: "<table class='wikitable'>",
          do: """
          <tr><td>
            <div data-mw='Award category'>Category #{category}</div>
            <ul>
              <li>Entry 1<ul><li>Producer credit</li></ul>
                <ol><li>First work (A)</li><li>Second work (S)</li><li>Third work (T)</li></ol>
              </li>
              <li>Entry 2</li><li>Entry 3</li><li>Entry 4</li><li>Entry 5</li>
            </ul>
          </td></tr>
          """

    assert {:ok, categories} = NominationImport.parse("grammys-2027", html <> "</table>")
    assert length(categories) == 100
    assert %{name: "Category 1", contestants: contestants} = hd(categories)
    assert length(contestants) == 5

    assert hd(contestants) == %{
             name: "Entry 1",
             description:
               "Producer credit\nFirst work (album)\nSecond work (single)\nThird work (track)",
             links: []
           }

    assert {:error, _} =
             NominationImport.parse(
               "grammys-2027",
               String.replace(html <> "</table>", "<li>Entry 5</li>", "", global: false)
             )

    assert {:error, _} =
             NominationImport.parse(
               "grammys-2027",
               String.replace(html <> "</table>", "Category 1</div>", "Record of the Year</div>")
             )
  end

  test "distinguishes an explicitly pending category from broken markup" do
    rows =
      for category <- 1..30, into: "" do
        """
        <tr><th>Category #{category}</th></tr>
        <tr><td><ul><li>One</li><li>Two</li><li>Three</li><li>Four</li><li>Five</li></ul></td></tr>
        """
      end

    html =
      "<table class='wikitable'>#{rows}</table>" <>
        "<table class='wikitable'><tr><th>Players' Voice</th></tr>" <>
        "<tr><td>Nominees to be announced on December 7</td></tr></table>"

    assert {:ok, categories} = NominationImport.parse("game-awards-2026", html)
    assert %{name: "Players' Voice", pending: true, contestants: []} = List.last(categories)

    assert {:error, _} =
             NominationImport.parse(
               "game-awards-2026",
               String.replace(html, "Nominees to be announced", "Unknown")
             )

    assert {:error, _} = NominationImport.parse("grammys-2027", html)
    assert {:error, _} = NominationImport.fetch("untrusted-url")
  end

  test "retains direct Wikipedia links but excludes nested credits and external links" do
    html =
      for category <- 1..100, into: "<table class='wikitable'>" do
        """
        <tr><td>
          <div data-mw='Award category'><a href='/wiki/Category_#{category}'>Category #{category}</a></div>
          <ul>
            <li>"<a href='./Song'>Song</a>" – <a href='https://en.wikipedia.org/wiki/Artist'>Artist</a>
              <ul><li><a href='/wiki/Producer'>Producer</a></li></ul>
              <a href='https://example.com/wiki/Other'>External</a>
            </li>
            <li>Entry 2</li><li>Entry 3</li><li>Entry 4</li><li>Entry 5</li>
          </ul>
        </td></tr>
        """
      end

    assert {:ok, [category | _]} = NominationImport.parse("grammys-2027", html <> "</table>")

    assert [%{name: "Category 1", url: "https://en.wikipedia.org/wiki/Category_1"}] =
             category.links

    assert [
             %{name: "Song", url: "https://en.wikipedia.org/wiki/Song"},
             %{name: "Artist", url: "https://en.wikipedia.org/wiki/Artist"}
           ] = hd(category.contestants).links
  end
end
