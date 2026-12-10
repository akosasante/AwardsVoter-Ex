defmodule AwardsVoter.Context.Tables.EnrichmentJob do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "enrichment_jobs" do
    field :show_id, Ecto.UUID
    field :status, :string
    field :options, :map
    field :snapshot, :binary
    field :warnings, {:array, :string}, default: []
    has_many :items, AwardsVoter.Context.Tables.EnrichmentItem, foreign_key: :job_id
    timestamps(type: :utc_datetime_usec)
  end
end
