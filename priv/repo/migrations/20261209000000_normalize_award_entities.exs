defmodule AwardsVoter.Repo.Migrations.NormalizeAwardEntities do
  use Ecto.Migration

  def up do
    drop(table(:enrichment_items))
    drop(table(:enrichment_jobs))
    rename(table(:shows), to: table(:legacy_shows))
    rename(table(:ballots), to: table(:legacy_ballots))
    execute("ALTER TABLE legacy_shows RENAME CONSTRAINT shows_pkey TO legacy_shows_pkey")
    execute("ALTER TABLE legacy_ballots RENAME CONSTRAINT ballots_pkey TO legacy_ballots_pkey")
    execute("ALTER INDEX ballots_voter_index RENAME TO legacy_ballots_voter_index")
    execute("ALTER INDEX ballots_show_id_index RENAME TO legacy_ballots_show_id_index")

    create table(:shows, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:name, :text, null: false)
      add(:family, :text)
      add(:subject_tags, {:array, :text}, null: false, default: [])
      add(:description, :text)
      add(:air_datetime, :utc_datetime_usec)
      add(:published, :boolean, null: false, default: false)
      add(:voting_enabled, :boolean, null: false, default: false)
      add(:archived_at, :utc_datetime_usec)
      add(:lock_version, :integer, null: false, default: 1)
      timestamps(type: :utc_datetime_usec)
    end

    create table(:entities, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:name, :text, null: false)
      add(:kind, :text, null: false, default: "unknown")
      add(:current_revision_id, :uuid)
      add(:lock_version, :integer, null: false, default: 1)
      timestamps(type: :utc_datetime_usec)
    end

    create table(:entity_revisions, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:entity_id, references(:entities, type: :uuid), null: false)
      add(:version, :integer, null: false)

      for field <-
            ~w(description image_url wiki_url youtube_url music_url music_label embed_url spotify_url metacritic_url billboard_stats)a do
        add(field, :text)
      end

      add(:achievements, :map, null: false, default: fragment("'[]'::jsonb"))
      add(:sourced_image, :map)
      add(:provenance, :map, null: false, default: %{})
      add(:approved_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(unique_index(:entity_revisions, [:entity_id, :version]))
    create(unique_index(:entity_revisions, [:id, :entity_id]))

    execute(
      "ALTER TABLE entities ADD CONSTRAINT entities_current_revision_fk FOREIGN KEY (current_revision_id, id) REFERENCES entity_revisions(id, entity_id)"
    )

    create table(:entity_identifiers, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:entity_id, references(:entities, type: :uuid), null: false)
      add(:provider, :text, null: false)
      add(:namespace, :text, null: false)
      add(:external_id, :text, null: false)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:entity_identifiers, [:provider, :namespace, :external_id]))
    create(index(:entity_identifiers, [:entity_id]))

    create table(:categories, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:show_id, references(:shows, type: :uuid), null: false)
      add(:name, :text, null: false)
      add(:description, :text)
      add(:position, :integer, null: false)
      add(:winner_nomination_id, :uuid)
      add(:archived_at, :utc_datetime_usec)
      add(:lock_version, :integer, null: false, default: 1)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:categories, [:id, :show_id]))
    create(index(:categories, [:show_id, :position]))

    create table(:nominations, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:category_id, references(:categories, type: :uuid), null: false)
      add(:entity_id, references(:entities, type: :uuid), null: false)
      add(:entity_revision_id, :uuid, null: false)
      add(:display_name, :text, null: false)
      add(:description, :text)
      add(:position, :integer, null: false)
      add(:associations, :map, null: false, default: fragment("'[]'::jsonb"))
      add(:overrides, :map, null: false, default: %{})
      add(:archived_at, :utc_datetime_usec)
      add(:lock_version, :integer, null: false, default: 1)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:nominations, [:id, :category_id]))
    create(index(:nominations, [:category_id, :position]))
    create(index(:nominations, [:entity_id]))

    execute(
      "ALTER TABLE nominations ADD CONSTRAINT nominations_revision_owner_fk FOREIGN KEY (entity_revision_id, entity_id) REFERENCES entity_revisions(id, entity_id)"
    )

    execute(
      "ALTER TABLE categories ADD CONSTRAINT categories_winner_fk FOREIGN KEY (winner_nomination_id, id) REFERENCES nominations(id, category_id)"
    )

    create table(:ballots, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:show_id, references(:shows, type: :uuid), null: false)
      add(:voter, :text, null: false)
      add(:ballot_name, :text, null: false)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:ballots, [:id, :show_id]))
    create(index(:ballots, [:voter, :show_id]))
    create(index(:ballots, [:show_id]))

    create table(:votes, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:ballot_id, :uuid, null: false)
      add(:show_id, :uuid, null: false)
      add(:category_id, :uuid, null: false)
      add(:nomination_id, :uuid, null: false)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:votes, [:ballot_id, :category_id]))

    execute(
      "ALTER TABLE votes ADD CONSTRAINT votes_ballot_show_fk FOREIGN KEY (ballot_id, show_id) REFERENCES ballots(id, show_id) ON DELETE CASCADE"
    )

    execute(
      "ALTER TABLE votes ADD CONSTRAINT votes_category_show_fk FOREIGN KEY (category_id, show_id) REFERENCES categories(id, show_id)"
    )

    execute(
      "ALTER TABLE votes ADD CONSTRAINT votes_nomination_category_fk FOREIGN KEY (nomination_id, category_id) REFERENCES nominations(id, category_id)"
    )

    create table(:enrichment_jobs, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:show_id, references(:shows, type: :uuid), null: false)
      add(:status, :text, null: false)
      add(:options, :map, null: false, default: %{})
      add(:warnings, {:array, :text}, null: false, default: [])
      add(:snapshot, :binary)
      timestamps(type: :utc_datetime_usec)
    end

    create(index(:enrichment_jobs, [:show_id, :inserted_at]))

    create(
      unique_index(:enrichment_jobs, [:show_id],
        name: :enrichment_jobs_one_active_per_show,
        where: "status IN ('running', 'paused')"
      )
    )

    create table(:enrichment_items, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:job_id, references(:enrichment_jobs, type: :uuid, on_delete: :delete_all), null: false)
      add(:entity_id, references(:entities, type: :uuid))
      add(:base_revision_id, references(:entity_revisions, type: :uuid))
      add(:source, :text, null: false)
      add(:category_id, :uuid, null: false)
      add(:contestant_id, :uuid, null: false)
      add(:targets, {:array, :uuid}, null: false, default: [])
      add(:fields, {:array, :text}, null: false, default: [])
      add(:status, :text, null: false)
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
    execute("DELETE FROM enrichment_cache")
    execute("DELETE FROM enrichment_provider_locks")
  end

  def down do
    raise "Restore the pre-normalization backup instead of rolling back saved entity data."
  end
end
