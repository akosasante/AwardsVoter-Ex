defmodule AwardsVoter.Context.Tables.ShowTable do
  @moduledoc "Relational ceremony storage with presentation models for existing templates."
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "shows" do
    field :name, :string
    field :family, :string
    field :subject_tags, {:array, :string}, default: []
    field :description, :string
    field :air_datetime, :utc_datetime_usec
    field :published, :boolean, default: false
    field :voting_enabled, :boolean, default: false
    field :archived_at, :utc_datetime_usec
    field :lock_version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end

  defdelegate all(), to: AwardsVoter.Context.Catalog, as: :shows
  defdelegate get(id), to: AwardsVoter.Context.Catalog, as: :show
  defdelegate lock(id), to: AwardsVoter.Context.Catalog, as: :lock_show
  defdelegate save(shows), to: AwardsVoter.Context.Catalog, as: :save_shows
  defdelegate delete(id), to: AwardsVoter.Context.Catalog, as: :archive_show
end
