defmodule AwardsVoter.Context.Tables.EnrichmentItem do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "enrichment_items" do
    belongs_to :job, AwardsVoter.Context.Tables.EnrichmentJob, type: :binary_id
    field :source, :string
    field :category_id, Ecto.UUID
    field :contestant_id, Ecto.UUID
    field :entity_id, Ecto.UUID
    field :base_revision_id, Ecto.UUID
    field :targets, {:array, Ecto.UUID}, default: []
    field :fields, {:array, :string}
    field :status, :string
    field :attempts, :integer, default: 0
    field :next_attempt_at, :utc_datetime_usec
    field :lease_token, Ecto.UUID
    field :lease_until, :utc_datetime_usec
    field :snapshot, :binary
    field :result, :binary
    field :draft, :map, default: %{}
    field :error, :string
    timestamps(type: :utc_datetime_usec)
  end
end
