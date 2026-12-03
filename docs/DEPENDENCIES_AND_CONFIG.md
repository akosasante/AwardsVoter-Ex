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

3. Generate the local HTTPS certificate, then start the server:

   ```sh
   mix phx.gen.cert
   mix phx.server
   ```

   Open [https://localhost:4001](https://localhost:4001). The certificate is
   self-signed, so the browser may require a trust exception. The development
   endpoint starts a webpack watcher to build the assets.

4. To exercise ballot creation, an available Firebase Authentication project
   with email/password sign-in and the appropriate authorized browser domain
   is needed. The checked-in frontend currently targets a specific Firebase
   project, not a local emulator; see [Firebase](#firebase). An empty local
   DETS store also needs a show uploaded through the admin interface before
   there is a show to vote on.

No PostgreSQL server, database credentials, migrations, or AWS credentials
are required for the default development setup. The app needs write access to
its working directory for its local DETS files. Development backups are
disabled by default.

## Key Elixir Dependencies

| Dependency | Purpose |
| --- | --- |
| `phoenix`, `plug_cowboy` | HTTP endpoint, routing, request handling, and web server |
| `phoenix_live_view` | Server-side interactive views and WebSocket updates |
| `phoenix_html`, `phoenix_html_helpers`, `phoenix_view` | HTML helpers and the existing view/template rendering |
| `phoenix_ecto` | Phoenix integration with Ecto changesets; models use embedded Ecto schemas for validation |
| `postgrex` | PostgreSQL driver declared in the manifest, although this app currently has no active Ecto repository or PostgreSQL storage |
| `jason` | JSON parsing and encoding, including show uploads |
| `ex2ms` | Match specifications used for DETS ballot queries |
| `ex_aws`, `ex_aws_s3`, `hackney`, `sweet_xml` | AWS S3 backup integration and its HTTP/XML support |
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
| `show_table_name` | `:dev_show` | `:test_show_table` | `:show` |
| `ballot_table_name` | `:dev_ballot` | `:test_ballot_table` | `:ballot` |
| `run_backups` | `false` | `false` | `true` from shared config unless overridden |
| `environment` | `:dev` | `:test` | `:prod` |
| Endpoint | HTTPS on port 4001 | HTTP port 4002 configured; server disabled | HTTP port from `PORT`, default 4000; server enabled |

The table names select `<name>.dets` files in the application's current
working directory. `environment` also determines the S3 backup prefix.
Configuration is in [dev.exs](../config/dev.exs),
[test.exs](../config/test.exs), and [prod.exs](../config/prod.exs).

### Development Endpoint

The development endpoint expects `priv/cert/selfsigned_key.pem` and
`priv/cert/selfsigned.pem`; `mix phx.gen.cert` generates the local certificate
and key. It enables code reloading and a webpack watcher, and sets
`check_origin: false` for development. Do not copy development settings
unchanged into production.

The endpoint also uses a `secret_key_base`, LiveView signing salt, and a
signed-cookie session. The current shared configuration contains static
values. For an independent production deployment, configure appropriately
generated secrets through a secure mechanism rather than relying on shared
checked-in values. The current configuration does **not** read a
`SECRET_KEY_BASE` environment variable; adding runtime secret configuration
would require an application configuration change. Do not commit credentials
or private keys.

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

### S3 Backups

When `run_backups` is enabled, table startup attempts recovery from S3 for
missing or sufficiently small local files, and `BackupServer` attempts
periodic uploads. The bucket name and AWS region are currently specified in
[backup_server.ex](../lib/context/tables/backup_server.ex), rather than being
application configuration values. The object prefix is `prod/` when
`environment` is `:prod`, otherwise `dev/`.

S3 access requires valid AWS credentials and appropriate bucket permissions.
Development configuration reads `AWS_ACCESS_KEY_ID` and
`AWS_SECRET_ACCESS_KEY`, defaulting to test placeholders; backups are
disabled there unless configuration is changed. Production relies on ExAws
credential configuration/provider behavior rather than an explicit
production credential assignment in this repository. Do not commit credentials.

### Production Endpoint and Assets

Production config reads the `PORT` environment variable, defaulting to 4000,
sets a configured public host and HTTPS URL, and enables SSL redirection/HSTS
using `x-forwarded-proto`. The HTTP listener is intended to work behind
appropriate TLS termination; configure the host and proxy for the deployment.
`PORT` is read in `prod.exs`, not a `runtime.exs`, so its value is evaluated
when that configuration is loaded. A release or deployment that needs
runtime-only changes must account for this.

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
compilation, Credo, Sobelow, and Dialyzer. Test configuration uses separate
DETS table names and disables backups.
