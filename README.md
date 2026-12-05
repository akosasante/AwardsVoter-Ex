# AwardsVoter

Install the Erlang, Elixir, and Node.js versions in `.tool-versions` (for example with
`asdf install`), then start the Phoenix server:

  * Install dependencies with `mix deps.get`
  * Install Node.js dependencies with `npm install` inside the `assets` directory
  * Start PostgreSQL with `docker compose up -d` (or `podman compose up -d`),
    then run `mix ecto.create` and `mix ecto.migrate`
  * Generate a development certificate with `mix phx.gen.cert`
  * Start Phoenix endpoint with `mix phx.server`

Development defaults to PostgreSQL at `localhost:5432` with user/password
`postgres` and database `awards_voter_dev`. Override these with `PGHOST`,
`PGPORT`, `PGUSER`, `PGPASSWORD`, and `PGDATABASE`.
The Compose service persists data in a named volume and listens only on
localhost. If port 5432 is occupied, start it with
`POSTGRES_PORT=5433 docker compose up -d` and set `PGPORT=5433` for Mix
commands. Wait for the database to be healthy with `docker compose ps`.
Stop it with `docker compose stop`; stopping it preserves the data.

The existing development endpoint uses HTTPS on port 4001. Visit
[`localhost:4001`](https://localhost:4001) from your browser.

Admin pages require a shared username and password. Set `ADMIN_USERNAME` and
`ADMIN_PASSWORD` in the server environment before starting the application.
Use a unique, strong password and HTTPS; HTTP Basic authentication sends
credentials with each request and must not be used over plaintext connections.
Apply login rate limiting at the reverse proxy; this is a shared credential,
not per-admin accounts or an audit trail.
If either variable is missing or empty, admin access is disabled. Change the
credentials and restart the application to revoke existing admin sessions.
These credentials protect admin routes only; they do not establish ballot
ownership or authorization.

On `/admin/shows`, choose **Fetch nominations** to review Wikipedia data for
The Game Awards 2026 or the 69th Grammy Awards. Check nominees against the
linked official source, select the desired categories, and enter an optional
UTC air time. Suggestions are based on selected main categories and names used
in earlier shows; they do not indicate televised categories. Pending categories
cannot be selected. A new show starts with voting disabled; leaving its air
time blank means voting has no automatic deadline. Possible existing shows are
available for read-only comparison and are never overwritten by the importer.
The existing JSON upload remains available.

The importer links to Wikipedia and records attribution and retrieval time in
the show description. Wikipedia's layout or nominations may change, so the
importer fails rather than accepting unexpected category or nominee counts or
an unexpected format.
The Golden Globes, Oscars, and Tony Awards do not yet have importers.

Run `mix hex.audit`, `mix compile --warnings-as-errors`, `mix credo`,
`mix sobelow --router lib/web/router.ex --private --skip --exit high`,
`mix dialyzer`, and `mix test` to check the project. Sobelow findings are
reported in the CI logs; high-confidence findings fail the check.
Before running tests, create and migrate the separate test database with
`MIX_ENV=test mix ecto.create` and `MIX_ENV=test mix ecto.migrate`.
The test database uses the same server but is separate from development.
Avoid setting `PGDATABASE` to your development database when running tests.

## Gigalixir deployment

The configured Gigalixir buildpacks build the assets and an Elixir release.
Link an existing app with `gigalixir git:remote APP_NAME`. Provision its free
PostgreSQL database with `gigalixir pg:create --free`; Gigalixir sets
`DATABASE_URL` and `POOL_SIZE`. Provisioning can restart the running app.
Set `PHX_HOST` to
its primary public hostname with `gigalixir config:set PHX_HOST=HOST`. To
allow WebSockets on the default Gigalixir hostname too, set
`PHX_ADDITIONAL_ORIGIN=https://APP_NAME.gigalixirapp.com`. Deploy a committed
branch with `git push gigalixir main`. Gigalixir supplies
`SECRET_KEY_BASE` and `PORT`. Migrations run before the endpoint starts;
if a migration fails, inspect `gigalixir logs` and fix it before retrying.
Check `gigalixir ps`, `gigalixir logs`, and the HTTPS endpoint after deployment.

### Database migration compatibility

Gigalixir keeps the old release serving while the new release runs migrations.
Migrations must therefore be compatible with both releases. For breaking
changes, use separate deployments:

1. **Expand:** add the new schema without removing the old structure.
2. **Transition:** deploy code that handles both structures and migrate data.
3. **Contract:** in a later deployment, remove the old structure only after
   no running release needs it.

Rolling back an application release does not automatically undo database
migrations. Keep the schema compatible with any release you may need to
roll back to.

This is a fresh database; existing DETS files and S3 objects are not imported
or deleted. Preserve any needed data before restarting the old app. Gigalixir's
free database has no automatic backups, is limited to 10,000 rows and two
connections, and may be destroyed after an unspecified period of app inactivity.
Gigalixir does not state a notice period in its database documentation; ask
support for details. See [free database limitations](https://docs.gigalixir.com/database/free-tier).

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix
