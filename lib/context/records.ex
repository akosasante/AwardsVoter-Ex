defmodule AwardsVoter.Context.JsonArray do
  @moduledoc false
  use Ecto.Type
  def type, do: :map
  def cast(value) when is_list(value), do: {:ok, value}
  def cast(_), do: :error
  def load(value), do: cast(value)
  def dump(value), do: cast(value)
end

defmodule AwardsVoter.Context.Records.Entity do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "entities" do
    field :name, :string
    field :kind, :string, default: "unknown"
    field :current_revision_id, Ecto.UUID
    field :lock_version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule AwardsVoter.Context.Records.EntityRevision do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "entity_revisions" do
    field :entity_id, Ecto.UUID
    field :version, :integer
    field :description, :string
    field :image_url, :string
    field :wiki_url, :string
    field :youtube_url, :string
    field :music_url, :string
    field :music_label, :string
    field :embed_url, :string
    field :spotify_url, :string
    field :metacritic_url, :string
    field :billboard_stats, :string
    field :sourced_achievements, AwardsVoter.Context.JsonArray, source: :achievements, default: []
    field :sourced_image, :map
    field :provenance, :map, default: %{}
    field :approved_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule AwardsVoter.Context.Records.EntityIdentifier do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "entity_identifiers" do
    field :entity_id, Ecto.UUID
    field :provider, :string
    field :namespace, :string
    field :external_id, :string
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule AwardsVoter.Context.Records.CategoryRecord do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "categories" do
    field :show_id, Ecto.UUID
    field :name, :string
    field :description, :string
    field :position, :integer
    field :winner_nomination_id, Ecto.UUID
    field :archived_at, :utc_datetime_usec
    field :lock_version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule AwardsVoter.Context.Records.Nomination do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "nominations" do
    field :category_id, Ecto.UUID
    field :entity_id, Ecto.UUID
    field :entity_revision_id, Ecto.UUID
    field :display_name, :string
    field :description, :string
    field :position, :integer
    field :associations, AwardsVoter.Context.JsonArray, default: []
    field :overrides, :map, default: %{}
    field :archived_at, :utc_datetime_usec
    field :lock_version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule AwardsVoter.Context.Records.VoteRecord do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "votes" do
    field :ballot_id, Ecto.UUID
    field :show_id, Ecto.UUID
    field :category_id, Ecto.UUID
    field :nomination_id, Ecto.UUID
    timestamps(type: :utc_datetime_usec)
  end
end
