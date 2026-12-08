defmodule AwardsVoter.Repo.Migrations.AddShowPublication do
  use Ecto.Migration

  def up do
    execute("""
    UPDATE shows
    SET data = jsonb_set(data, '{published?}', COALESCE(NULLIF(data->'voting_enabled?', 'null'::jsonb), 'false'::jsonb))
    WHERE NOT data ? 'published?'
    """)
  end

  def down do
    execute("UPDATE shows SET data = data - 'published?'")
  end
end
