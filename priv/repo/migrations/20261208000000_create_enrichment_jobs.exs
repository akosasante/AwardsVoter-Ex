defmodule AwardsVoter.Repo.Migrations.CreateEnrichmentJobs do
  use Ecto.Migration

  def change do
    create table(:enrichment_jobs, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:show_id, references(:shows, type: :string, on_delete: :delete_all), null: false)
      add(:status, :string, null: false)
      add(:options, :map, null: false)
      add(:warnings, {:array, :string}, null: false, default: [])
      timestamps(type: :utc_datetime_usec)
    end

    create(index(:enrichment_jobs, [:show_id, :inserted_at]))

    create(
      unique_index(:enrichment_jobs, [:show_id],
        where: "status IN ('running', 'paused')",
        name: :enrichment_jobs_one_active_per_show
      )
    )

    create table(:enrichment_items, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:job_id, references(:enrichment_jobs, type: :uuid, on_delete: :delete_all), null: false)
      add(:source, :string, null: false)
      add(:category_id, :string, null: false)
      add(:contestant_id, :string, null: false)
      add(:fields, {:array, :string}, null: false)
      add(:status, :string, null: false)
      add(:attempts, :integer, null: false, default: 0)
      add(:next_attempt_at, :utc_datetime_usec)
      add(:lease_token, :uuid)
      add(:lease_until, :utc_datetime_usec)
      add(:snapshot, :binary)
      add(:result, :binary)
      add(:draft, :map, null: false, default: %{})
      add(:error, :text)
      timestamps(type: :utc_datetime_usec)
    end

    create(index(:enrichment_items, [:job_id, :status]))
    create(index(:enrichment_items, [:status, :next_attempt_at]))
    create(unique_index(:enrichment_items, [:job_id, :source, :category_id, :contestant_id]))

    create table(:enrichment_cache, primary_key: false) do
      add(:key, :binary, primary_key: true)
      add(:value, :binary, null: false)
      add(:expires_at, :utc_datetime_usec, null: false)
      add(:inserted_at, :utc_datetime_usec, null: false)
    end

    create(index(:enrichment_cache, [:expires_at]))

    create table(:enrichment_provider_locks, primary_key: false) do
      add(:provider, :string, primary_key: true)
      add(:token, :uuid, null: false)
      add(:expires_at, :utc_datetime_usec, null: false)
    end
  end
end
