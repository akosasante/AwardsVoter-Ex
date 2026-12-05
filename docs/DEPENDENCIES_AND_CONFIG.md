# Dependencies and Configuration

This is a guide to the main dependencies and configuration needed to run
AwardsVoter, not an exhaustive dependency reference. The authoritative
manifests are [mix.exs](../mix.exs) and
[assets/package.json](../assets/package.json); resolved versions are recorded
in [mix.lock](../mix.lock) and [assets/package-lock.json](../assets/package-lock.json).

## Starting on a Fresh Machine

1. Install Erlang/OTP, Elixir, and Node.js/npm using the versions in
   [.tool-versions](../.tool-versions). For example, with asdf and the
   appropriate plugins installed:

   ```sh
   asdf install
   ```

2. From the repository root, install the Mix tools and dependencies, then the
   JavaScript dependencies:

   ```sh
   mix local.hex --force
   mix local.rebar --force
   mix deps.get
   npm ci --prefix assets
   ```

   Fetch Mix dependencies before npm: the Phoenix JavaScript packages in
   `assets/package.json` reference local directories under `deps/`.
   Alternatively, `mix setup` runs `mix deps.get` and `npm install --prefix
   assets` after Hex and Rebar are available.

3. Start PostgreSQL with Docker Compose (or `podman compose`), create and
   migrate the development database, generate the local HTTPS certificate,
   then start the server:

   ```sh
   docker compose up -d
   docker compose ps
   mix ecto.create
   mix ecto.migrate
   mix phx.gen.cert
   mix phx.server
   ```

   Open [https://localhost:4001](https://localhost:4001). The certificate is
   self-signed, so the browser may require a trust exception. The development
   endpoint starts a webpack watcher to build the assets.
   Wait until the PostgreSQL service is healthy before creating the database.
   The Compose named volume persists both development and test databases.
   See [README.md](../README.md) for a port override and test setup.

4. To exercise ballot creation, an available Firebase Authentication project
   with email/password sign-in and the appropriate authorized browser domain
   is needed. The checked-in frontend currently targets a specific Firebase
   project, not a local emulator; see [Firebase](#firebase). An empty local
   database also needs a show uploaded through the admin interface before
   there is a show to vote on.

The default PostgreSQL connection uses `localhost:5432`, user/password
`postgres`, and database `awards_voter_dev`. Use `PGHOST`, `PGPORT`, `PGUSER`,
`PGPASSWORD`, and `PGDATABASE` to override these settings. No AWS credentials
are required for the database.

## Key Elixir Dependencies

| Dependency | Purpose |
| --- | --- |
| `phoenix`, `plug_cowboy` | HTTP endpoint, routing, request handling, and web server |
| `phoenix_live_view` | Server-side interactive views and WebSocket updates |
| `phoenix_html`, `phoenix_html_helpers`, `phoenix_view` | HTML helpers and the existing view/template rendering |
| `phoenix_ecto` | Phoenix integration with Ecto changesets; models use embedded Ecto schemas for validation |
| `ecto_sql`, `postgrex` | PostgreSQL repository, migrations, and driver |
| `jason` | JSON parsing and encoding, including show uploads |
| `floki` | Parsing the supported Wikipedia nomination pages |
| `ex2ms` | Legacy DETS match specification dependency |
| `ex_aws`, `ex_aws_s3`, `hackney`, `sweet_xml` | Legacy S3 backup integration and its HTTP/XML support; `hackney` also fetches nominations |
| `tz` | Time-zone handling for show air times |
| `phoenix_live_dashboard`, `telemetry_metrics`, `telemetry_poller` | Metrics and the development/test LiveDashboard |
| `phoenix_live_reload` | Development browser reload support |

Development and test tooling includes `credo`, `sobelow`, `dialyxir`,
`ex_machina`, and `lazy_html`. Their environment restrictions are defined in
[mix.exs](../mix.exs).

## Key Node Dependencies

| Dependency | Purpose |
| --- | --- |
| `phoenix`, `phoenix_html`, `phoenix_live_view` | Phoenix browser helpers and the LiveView socket client; installed from local Mix dependency directories |
| `firebase` | Browser-side email/password account creation and sign-in |
| `nprogress` | Page-loading progress behavior; its CSS import is currently commented out |
| `webpack`, `webpack-cli` | Bundle JavaScript, process styles, and copy static assets |
| `babel-loader`, `@babel/core`, `@babel/preset-env` | Transform JavaScript during the webpack build |
| `tailwindcss`, `@tailwindcss/forms`, `@tailwindcss/typography` | Utility CSS and form/typography styling |
| `postcss`, `postcss-loader`, `autoprefixer` | CSS processing and vendor prefixes |
| `css-loader`, `mini-css-extract-plugin`, `copy-webpack-plugin` | Bundle/extract CSS and copy static assets to `priv/static/` |

Webpack also uses minimizer plugins for production builds. See
[FRONTEND_ARCHITECTURE.md](FRONTEND_ARCHITECTURE.md) for the asset and
rendering architecture.

## Configuration Layout

[config/config.exs](../config/config.exs) defines shared settings and imports
the file matching `Mix.env()`, so environment-specific settings override the
shared values.

| Setting | Development | Test | Production |
| --- | --- | --- | --- |
| PostgreSQL | `awards_voter_dev` | `awards_voter_test` | `DATABASE_URL`, SSL enabled |
| Pool | 5 | 10, SQL sandbox | `POOL_SIZE`, defaults to 2 |
| Endpoint | HTTPS on port 4001 | HTTP port 4002 configured; server disabled | HTTP port from `PORT`, default 4000; server enabled |

Configuration is in [dev.exs](../config/dev.exs),
[test.exs](../config/test.exs), and [runtime.exs](../config/runtime.exs).
Production migrations run before the endpoint starts.

### Development Endpoint

The development endpoint expects `priv/cert/selfsigned_key.pem` and
`priv/cert/selfsigned.pem`; `mix phx.gen.cert` generates the local certificate
and key. It enables code reloading and a webpack watcher, and sets
`check_origin: false` for development. Do not copy development settings
unchanged into production.

The endpoint also uses a `secret_key_base`, LiveView signing salt, and a
signed-cookie session. Production requires `SECRET_KEY_BASE` at runtime;
Gigalixir supplies one automatically. Do not commit credentials or private keys.

### Firebase

[assets/js/firebase.js](../assets/js/firebase.js) contains the Firebase web
project configuration directly in the JavaScript source. It is bundled into
the frontend; there is no existing environment-variable switch or emulator
configuration for it. To use a different project, the frontend configuration
must be changed and assets rebuilt. Ensure email/password authentication and
the relevant authorized domains are configured in that project. Firebase web
configuration is exposed to the browser and must not contain private
credentials.

The ballot form sends a Firebase UID to the server after browser sign-in;
the current handler does not verify a Firebase ID token. Firebase client
sign-in does not protect the admin routes. See
[FRONTEND_ARCHITECTURE.md](FRONTEND_ARCHITECTURE.md#authentication-and-sessions)
for the boundary.

### Backups

The legacy DETS S3 backup code is not started and does not back up PostgreSQL.
Existing S3 objects are not deleted. Gigalixir's free PostgreSQL tier has no
automatic backups and may destroy databases after extended inactivity.

### Production Endpoint and Assets

Production runtime config reads `PORT` (default 4000), `PHX_HOST` (default
`awards.akosua.xyz`), the required `SECRET_KEY_BASE` and `DATABASE_URL`, and
`POOL_SIZE` (default 2). It enables SSL
redirection/HSTS using `x-forwarded-proto`; the HTTP listener is intended to
work behind appropriate TLS termination. WebSockets accept the HTTPS origin
for `PHX_HOST` and, when set, `PHX_ADDITIONAL_ORIGIN`.

Production expects a static asset manifest at `priv/static/cache_manifest.json`.
The existing CI builds assets with:

```sh
npm run deploy --prefix assets
```

The production manifest is produced by `mix phx.digest` after assets are built.
Deployment and secret management need to be configured for the target
environment; the local development commands alone are not a production setup.

## Checks

The focused test command is `mix test`. The repository's
[CI workflow](../.github/workflows/elixir_tests.yml) also builds assets and runs
compilation, Credo, Sobelow, and Dialyzer. Tests use a separate PostgreSQL
database and SQL sandbox; run `MIX_ENV=test mix ecto.create` and
`MIX_ENV=test mix ecto.migrate` before `mix test`.
