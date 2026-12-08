defmodule AwardsVoter.Context.Models.Contestant do
  @moduledoc """
    Schema for the contestant model and any methods for directly transforming/getting data from the model
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias __MODULE__
  alias Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  @type change_result :: {:ok, Contestant.t()} | {:errors, Changeset.t()}
  @type t :: %__MODULE__{
          name: String.t() | nil,
          description: String.t() | nil,
          image_url: String.t() | nil,
          youtube_url: String.t() | nil,
          spotify_url: String.t() | nil,
          embed_url: String.t() | nil,
          music_url: String.t() | nil,
          music_label: String.t() | nil,
          wiki_url: String.t() | nil,
          metacritic_url: String.t() | nil,
          billboard_stats: String.t() | nil,
          sourced_achievements: list(map())
        }

  embedded_schema do
    field :name, :string
    field :description, :string
    field :image_url, :string
    field :youtube_url, :string
    field :spotify_url, :string
    field :embed_url, :string
    field :music_url, :string
    field :music_label, :string
    field :wiki_url, :string
    field :metacritic_url, :string
    field :billboard_stats, :string
    field :sourced_achievements, {:array, :map}, default: []
  end

  @spec changeset(Contestant.t(), map()) :: Ecto.Changeset.t()
  def changeset(contestant, attrs) do
    contestant
    |> cast(attrs, [
      :name,
      :description,
      :image_url,
      :youtube_url,
      :spotify_url,
      :embed_url,
      :music_url,
      :music_label,
      :wiki_url,
      :metacritic_url,
      :billboard_stats,
      :sourced_achievements
    ])
    |> clear_old_music_label()
    |> validate_required([:name])
    |> validate_change(:metacritic_url, fn :metacritic_url, url ->
      if metacritic_url(url),
        do: [],
        else: [metacritic_url: "must be a valid Metacritic HTTPS URL"]
    end)
    |> validate_change(:sourced_achievements, fn :sourced_achievements, facts ->
      if Enum.all?(facts, &valid_achievement?/1) do
        []
      else
        [sourced_achievements: "contains an invalid sourced achievement"]
      end
    end)
  end

  defp valid_achievement?(fact) when is_map(fact) do
    Enum.all?(["provider", "metric", "value", "source_id", "retrieved_at"], fn key ->
      is_binary(fact[key]) and fact[key] != ""
    end) and valid_achievement_source?(fact)
  end

  defp valid_achievement?(_), do: false

  defp valid_achievement_source?(%{"provider" => provider, "source_url" => url}) do
    case {provider, achievement_url(url)} do
      {"Wikidata", "https://www.wikidata.org/wiki/" <> _} -> true
      {"TMDB", "https://www.themoviedb.org/" <> _} -> true
      {"IGDB", "https://www.igdb.com/games/" <> _} -> true
      {"Wikipedia", "https://en.wikipedia.org/w/index.php?oldid=" <> _} -> true
      _ -> false
    end
  end

  defp valid_achievement_source?(_), do: false

  defp clear_old_music_label(changeset) do
    case {fetch_change(changeset, :music_url), fetch_change(changeset, :music_label)} do
      {{:ok, _}, :error} -> put_change(changeset, :music_label, nil)
      _ -> changeset
    end
  end

  def wikipedia_link(%Contestant{wiki_url: url}) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, userinfo: nil}
      when scheme in ["https", "http"] and is_binary(host) and host != "" ->
        url

      _ ->
        nil
    end
  end

  def wikipedia_link(_), do: nil

  def metacritic_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{
        scheme: "https",
        host: "www.metacritic.com",
        port: 443,
        userinfo: nil,
        path: "/" <> _,
        query: nil,
        fragment: nil
      } ->
        url

      _ ->
        nil
    end
  end

  def metacritic_url(_), do: nil

  def achievement_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: "www.wikidata.org", port: 443, userinfo: nil, path: path}
      when is_binary(path) ->
        matching_url(url, path, ~r{^/wiki/Q[1-9]\d*$})

      %URI{scheme: "https", host: "www.themoviedb.org", port: 443, userinfo: nil, path: path}
      when is_binary(path) ->
        matching_url(url, path, ~r{^/(movie|tv)/[1-9]\d*$})

      %URI{
        scheme: "https",
        host: "www.igdb.com",
        port: 443,
        userinfo: nil,
        path: path,
        query: nil,
        fragment: nil
      }
      when is_binary(path) ->
        matching_url(url, path, ~r{^/games/[a-z0-9-]+$})

      %URI{
        scheme: "https",
        host: "en.wikipedia.org",
        port: 443,
        userinfo: nil,
        path: "/w/index.php",
        query: query,
        fragment: nil
      }
      when is_binary(query) ->
        matching_url(url, query, ~r/^oldid=[1-9]\d*$/)

      _ ->
        nil
    end
  end

  def achievement_url(_), do: nil

  defp matching_url(url, value, pattern) do
    if Regex.match?(pattern, value), do: url
  end

  @spec to_changeset(Contestant.t()) :: Changeset.t()
  def to_changeset(%Contestant{} = contestant) do
    Contestant.changeset(contestant, %{})
  end

  @spec create(map()) :: change_result()
  def create(attrs \\ %{}) do
    cs = Contestant.changeset(%Contestant{}, attrs)

    if cs.valid? do
      {:ok, Changeset.apply_changes(cs)}
    else
      cs = %{cs | action: :create}
      {:errors, cs}
    end
  end

  @spec update(Contestant.t(), map()) :: change_result()
  def update(%Contestant{} = orig_contestant, attrs) do
    cs = Contestant.changeset(orig_contestant, attrs)

    if cs.valid? do
      {:ok, Changeset.apply_changes(cs)}
    else
      cs = %{cs | action: :update}
      {:errors, cs}
    end
  end
end
