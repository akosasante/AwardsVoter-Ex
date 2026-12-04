# AwardsVoter

Install the Erlang, Elixir, and Node.js versions in `.tool-versions` (for example with
`asdf install`), then start the Phoenix server:

  * Install dependencies with `mix deps.get`
  * Install Node.js dependencies with `npm install` inside the `assets` directory
  * Generate a development certificate with `mix phx.gen.cert`
  * Start Phoenix endpoint with `mix phx.server`

The application uses Ecto schemas and changesets, but stores data in DETS files
rather than an Ecto repository, so no database setup or migrations are needed.

The existing development endpoint uses HTTPS on port 4001. Visit
[`localhost:4001`](https://localhost:4001) from your browser.

Run `mix hex.audit`, `mix compile --warnings-as-errors`, `mix credo`,
`mix sobelow --router lib/web/router.ex --private --skip --exit high`,
`mix dialyzer`, and `mix test` to check the project. Sobelow findings are
reported in the CI logs; high-confidence findings fail the check.

## Gigalixir deployment

The configured Gigalixir buildpacks build the assets and an Elixir release.
Link an existing app with `gigalixir git:remote APP_NAME`, set `PHX_HOST` to
its primary public hostname with `gigalixir config:set PHX_HOST=HOST`. To
allow WebSockets on the default Gigalixir hostname too, set
`PHX_ADDITIONAL_ORIGIN=https://APP_NAME.gigalixirapp.com`. Deploy a committed
branch with `git push gigalixir main`. Gigalixir supplies
`SECRET_KEY_BASE` and `PORT`; no database is required. Check `gigalixir ps`,
`gigalixir logs`, and the HTTPS endpoint after deployment.

S3 backup **and recovery** are disabled. DETS files are local to the container
and can be lost on redeploy or restart; do not rely on this deployment to retain
data. Disabling uploads does not delete existing S3 objects or eliminate their
storage charges. Preserve any needed data separately before deploying.

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix
