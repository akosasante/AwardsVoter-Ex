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
          sourced_achievements: list(map()),
          sourced_image: map() | nil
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
    field :sourced_image, :map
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
      :sourced_achievements,
      :sourced_image
    ])
    |> clear_old_music_label()
    |> clear_stale_sourced_image()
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
    |> validate_change(:sourced_image, fn :sourced_image, image ->
      if valid_sourced_image?(image),
        do: [],
        else: [sourced_image: "contains invalid sourced image metadata"]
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

  defp clear_stale_sourced_image(changeset) do
    case fetch_change(changeset, :image_url) do
      {:ok, new_url} ->
        current_url = changeset.data.image_url
        sourced_change = fetch_change(changeset, :sourced_image)

        preserve =
          case sourced_change do
            {:ok, %{"image_url" => url}} -> url == new_url
            {:ok, %{image_url: url}} -> url == new_url
            _ -> false
          end

        cond do
          preserve ->
            changeset

          new_url != current_url ->
            put_change(changeset, :sourced_image, nil)

          true ->
            changeset
        end

      :error ->
        changeset
    end
  end

  def valid_sourced_image?(nil), do: true

  def valid_sourced_image?(image) when is_map(image) do
    required = ["provider", "source_id", "source_url", "image_url", "retrieved_at"]

    Enum.all?(required, &(is_binary(image[&1]) and image[&1] != "")) and
      sourced_image_url(image)
      |> is_binary()
  end

  def valid_sourced_image?(_), do: false

  def sourced_image_url(%Contestant{sourced_image: source, image_url: image_url})
      when is_map(source) do
    if sourced_image_url(source) == image_url, do: image_url
  end

  def sourced_image_url(%Contestant{image_url: image_url}), do: image_url

  def sourced_image_url(%{"provider" => "IGDB", "image_url" => url, "source_url" => page}),
    do: if(valid_igdb_image_url?(url), do: valid_igdb_page_url(page) && url)

  def sourced_image_url(%{"provider" => "TMDB", "image_url" => url, "source_url" => page}),
    do: if(valid_tmdb_image_url?(url), do: valid_tmdb_page_url(page) && url)

  def sourced_image_url(_), do: nil

  defp valid_igdb_page_url(url) do
    case achievement_url(url) do
      "https://www.igdb.com/games/" <> _ -> url
      _ -> nil
    end
  end

  defp valid_tmdb_page_url(url) do
    case achievement_url(url) do
      "https://www.themoviedb.org/" <> _ -> url
      _ -> nil
    end
  end

  defp valid_igdb_image_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{
        scheme: "https",
        host: "images.igdb.com",
        port: 443,
        userinfo: nil,
        query: nil,
        fragment: nil,
        path: "/igdb/image/upload/t_cover_big/" <> file
      } ->
        Regex.match?(~r/^[a-zA-Z0-9_]+\.(jpg|png)$/u, file)

      _ ->
        false
    end
  end

  defp valid_igdb_image_url?(_), do: false

  defp valid_tmdb_image_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{
        scheme: "https",
        host: "image.tmdb.org",
        port: 443,
        userinfo: nil,
        query: nil,
        fragment: nil,
        path: "/t/p/w500/" <> file
      } ->
        Regex.match?(~r{^[A-Za-z0-9_.-]+\.(jpg|jpeg|png)$}u, file)

      _ ->
        false
    end
  end

  defp valid_tmdb_image_url?(_), do: false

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
