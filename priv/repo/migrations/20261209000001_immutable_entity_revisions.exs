defmodule AwardsVoter.Repo.Migrations.ImmutableEntityRevisions do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION reject_entity_revision_mutation() RETURNS trigger AS $$
    BEGIN
      RAISE EXCEPTION 'Approved entity revisions are immutable; insert a new revision';
    END;
    $$ LANGUAGE plpgsql
    """)

    execute("""
    CREATE TRIGGER immutable_entity_revision
    BEFORE UPDATE OR DELETE ON entity_revisions
    FOR EACH ROW EXECUTE FUNCTION reject_entity_revision_mutation()
    """)
  end

  def down do
    execute("DROP TRIGGER immutable_entity_revision ON entity_revisions")
    execute("DROP FUNCTION reject_entity_revision_mutation()")
  end
end
