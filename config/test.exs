import Config

config :awards_voter, AwardsVoter.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  database:
    System.get_env("PGDATABASE", "awards_voter_test#{System.get_env("MIX_TEST_PARTITION")}"),
  hostname: System.get_env("PGHOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :awards_voter, AwardsVoter.Web.Endpoint,
  http: [port: 4002],
  server: false

# Print only warnings and errors during test
config :logger, level: :warn

config :ex_aws,
  access_key_id: "test",
  secret_access_key: "test"

config :awards_voter, environment: :test
config :awards_voter, :start_enrichment_worker, false
config :awards_voter, :enrichment_interval_ms, 0
config :awards_voter, :admin_credentials, {"test-admin", "test-password"}
