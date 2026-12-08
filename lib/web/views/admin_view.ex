defmodule AwardsVoter.Web.AdminView do
  use AwardsVoter.Web, :admin_view

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.MusicSearch
  alias AwardsVoter.Context.Models.Contestant

  def music_link(contestant) do
    case MusicSearch.listening_link(contestant.music_url, contestant.music_label) do
      {:ok, link} -> link
      {:error, _} -> nil
    end
  end

  def music_player(contestant), do: MusicSearch.player(contestant)
  def wikipedia_link(contestant), do: Contestant.wikipedia_link(contestant)
  def metacritic_url(url), do: Contestant.metacritic_url(url)
  def achievement_url(url), do: Contestant.achievement_url(url)

  def linkify_description(description) do
    ~r/(https?:\/\/[^\s<>"']+)/iu
    |> Regex.split(description, include_captures: true)
    |> Enum.with_index()
    |> Enum.map(fn
      {text, index} when rem(index, 2) == 1 -> description_link(text)
      {text, _index} -> Phoenix.HTML.html_escape(text)
    end)
  end

  defp description_link(text) do
    url = trim_url_punctuation(text)
    trailing = String.slice(text, String.length(url)..-1//1)

    case URI.parse(url) do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        [
          link(url,
            to: url,
            target: "_blank",
            rel: "noopener noreferrer",
            class: "text-blue-700 underline break-all"
          ),
          Phoenix.HTML.html_escape(trailing)
        ]

      _ ->
        Phoenix.HTML.html_escape(text)
    end
  end

  defp trim_url_punctuation(url) do
    trimmed = String.trim_trailing(url, ".") |> String.trim_trailing(",")
    trimmed = String.trim_trailing(trimmed, ";") |> String.trim_trailing(":")
    trimmed = String.trim_trailing(trimmed, "!") |> String.trim_trailing("?")

    if String.ends_with?(trimmed, ")") and
         length(String.split(trimmed, ")")) > length(String.split(trimmed, "(")) do
      trimmed |> String.slice(0..-2//1) |> trim_url_punctuation()
    else
      if trimmed == url, do: url, else: trim_url_punctuation(trimmed)
    end
  end

  def render_view_page(page_name, assigns), do: render("view_show/#{page_name}", assigns)
  def render_edit_page(page_name, assigns), do: render("edit_show/#{page_name}", assigns)

  def format_datetime_string(datetime_string) do
    {:ok, datetime, _utc_offset} = DateTime.from_iso8601(datetime_string <> ":00Z")
    {:ok, %DateTime{year: year, month: month, day: day, hour: hour, minute: minute}} = DateTime.from_naive(datetime, "America/Toronto", Tz.TimeZoneDatabase)
    time = if hour > 12 do
      "#{hour - 12}:#{String.pad_leading("#{minute}", 2, "0")}PM"
    else
      "#{hour}:#{String.pad_leading("#{minute}", 2, "0")}AM"
    end
    "#{day}/#{month}/#{year} at #{time}"
  end

  def winner?(category, contestant) do
    winner = Map.get(category, :winner, nil)

    if !is_nil(winner) and Map.has_key?(category.winner, :name) do
      category.winner.name == contestant.name
    else
      false
    end
  end

  def trim_for_id(value), do: String.replace(value, " ", "")

  def get_category(show, category_name), do: Admin.get_category_by_name(show, category_name)
end
