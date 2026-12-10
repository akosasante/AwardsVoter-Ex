defmodule AwardsVoter.Repo.Migrations.AddEnrichmentJobSnapshot do
  use Ecto.Migration

  def change do
    alter table(:enrichment_jobs) do
      add(:snapshot, :binary)
    end
  end
end
