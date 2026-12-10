defmodule AwardsVoter.Web.BallotView do
  use AwardsVoter.Web, :view

  alias AwardsVoter.Context.Models.Vote
  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Context.Models.Contestant
  alias AwardsVoter.Context.MusicSearch
  alias AwardsVoter.Context.YouTubeSearch

  # users can still enter their votes up to 10 minutes after the starting time of the show
  @buffer_airdate_duration 60 * 10

  def matching_contestant?(vote_map, category, contestant) do
    Map.get(vote_map, category.id) == contestant.id
  end

  def selected_nominee_name(category, vote_map) do
    case Enum.find(category.contestants, &(&1.id == Map.get(vote_map, category.id))) do
      nil -> "Not selected"
      nominee -> nominee.name
    end
  end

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
  def sourced_image_url(contestant), do: Contestant.sourced_image_url(contestant)

  def wikipedia_frame_url(contestant) do
    with url when is_binary(url) <- wikipedia_link(contestant),
         %URI{scheme: "https", host: host, userinfo: nil} when is_binary(host) <- URI.parse(url),
         true <- host == "wikipedia.org" or String.ends_with?(host, ".wikipedia.org") do
      url
    else
      _ -> nil
    end
  end

  def ballot_category_path(socket, preview, show, ballot, category) do
    base =
      if preview,
        do: "/admin/shows/#{show.id}/preview",
        else: Routes.live_path(socket, AwardsVoter.Web.BallotEdit, ballot.id)

    base <> "?" <> URI.encode_query(%{current_category: category.id})
  end

  def get_voted_for_contestant(ballot, category) do
    case Enum.find(ballot.votes, fn vote -> vote.category.id == category.id end) do
      nil -> %{}
      vote_for_category -> Map.get(vote_for_category, :contestant, nil)
    end
  end

  def has_vote?(category, vote_map, ballot) do
    in_vote_map = category.id in Map.keys(vote_map)

    in_ballot =
      category.id in Enum.map(ballot.votes, fn %Vote{category: category} -> category.id end)

    in_vote_map or in_ballot
  end

  def format_datetime_string(datetime_string) do
    {:ok, datetime, _utc_offset} = DateTime.from_iso8601(datetime_string <> ":00Z")

    {:ok, %DateTime{year: year, month: month, day: day, hour: hour, minute: minute}} =
      DateTime.from_naive(datetime, "America/Toronto", Tz.TimeZoneDatabase)

    time =
      if hour > 12 do
        "#{hour - 12}:#{String.pad_leading("#{minute}", 2, "0")}PM"
      else
        "#{hour}:#{String.pad_leading("#{minute}", 2, "0")}AM"
      end

    "#{day}/#{month}/#{year} at #{time}"
  end

  def format_youtube_url(youtube_url) do
    case YouTubeSearch.embed_url(youtube_url) do
      {:ok, url} -> url
      {:error, _} -> nil
    end
  end

  def format_spotify_url(spotify_url) do
    if String.contains?(spotify_url, "/embed") do
      spotify_url
    else
      pattern = ~r/^https:\/\/open\.spotify\.com\/(\w+)\/(.*)$/

      case Regex.run(pattern, spotify_url, capture: :all_but_first) do
        [type_of_spotify_entity, spotify_id] ->
          [base_url, _] = String.split(spotify_url, type_of_spotify_entity)
          "#{base_url}embed/#{type_of_spotify_entity}/#{spotify_id}"

        nil ->
          ""
      end
    end
  end

  def airtime_is_valid(%Show{air_datetime: nil}), do: true

  def airtime_is_valid(%Show{air_datetime: air_datetime}) do
    {:ok, datetime, _utc_offset} = DateTime.from_iso8601(air_datetime <> ":00Z")
    {:ok, datetime_est} = DateTime.from_naive(datetime, "America/Toronto", Tz.TimeZoneDatabase)
    {:ok, now} = DateTime.now("America/Toronto", Tz.TimeZoneDatabase)
    DateTime.diff(now, datetime_est) <= @buffer_airdate_duration
  end

  def comparison_bg_color(category, ballot, other_ballot) do
    voted_for = get_voted_for_contestant(ballot, category)

    cond do
      is_nil(category.winner) and !is_nil(Map.get(voted_for, :name)) and
          unique_vote?(category, ballot, other_ballot) ->
        "bg-yellow-200"

      is_nil(category.winner) ->
        "bg-white"

      Map.get(voted_for, :id) == category.winner.id ->
        "bg-green-300"

      true ->
        "bg-red-300"
    end
  end

  defp unique_vote?(category, ballot, other_ballot) do
    ballot_1_voted_for = get_voted_for_contestant(ballot, category)
    ballot_2_voted_for = get_voted_for_contestant(other_ballot, category)

    Map.get(ballot_1_voted_for, :id) != Map.get(ballot_2_voted_for, :id)
  end
end
