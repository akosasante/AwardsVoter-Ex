# System Architecture

## Overview

AwardsVoter is a Phoenix + LiveView application that lets users concurrently
submit predictions and compete to determine who can best predict winners at
different award shows.

Despite the use of umbrella-style terms in project discussions, this repository
is a **single Elixir/Mix application**. It does not contain an `apps/`
directory or separate umbrella OTP applications. Its organization is instead
split by responsibility inside `lib/`:

```text
Browser
  -> Phoenix Endpoint / Router
  -> Controllers or LiveViews
  -> Context modules
  -> Embedded Ecto models
  -> DETS-backed GenServer tables
  -> Optional S3 backup service
```

## OTP Application

The Mix application entry point is
`AwardsVoter.Context.Application` in `lib/context/application.ex`.
`mix.exs` registers it as the application module.

At startup, the supervisor starts:

1. `AwardsVoter.Context.Tables.ShowTable`
2. `AwardsVoter.Context.Tables.BallotTable`
3. `AwardsVoter.Context.Tables.BackupServer`, only when backups are enabled
4. `AwardsVoter.Web.Telemetry`
5. `AwardsVoter.PubSub`
6. `AwardsVoter.Web.Endpoint`

The supervisor uses a `:one_for_one` strategy. The application does not use an
Ecto repository or PostgreSQL database; embedded Ecto schemas are used for
changesets and in-memory structure validation, while `:dets` provides storage.

## Main Layers

### Context and domain layer

The context layer owns business operations and persistence boundaries.

- `lib/context.ex` defines the context namespace and documentation entry point.
- `lib/context/admin.ex` (`AwardsVoter.Context.Admin`) manages shows and their
  categories and contestants. It creates, deletes, reads, and updates show data.
- `lib/context/ballots.ex` (`AwardsVoter.Context.Ballots`) manages ballot
  creation, lookup, saving, and scoring.
- `lib/context/models/` contains embedded Ecto domain schemas:
  - `Show`: show metadata, voting state, and categories
  - `Category`: category metadata, contestants, and winning contestant
  - `Contestant`: nominee information and optional media/statistics links
  - `Ballot`: voter identity, show ID, ballot name, and votes
  - `Vote`: a category/contestant choice
- `lib/context/tables/` contains the DETS-backed persistence implementation:
  - `ShowTable`: GenServer and key/value operations for shows
  - `BallotTable`: GenServer and lookup/select operations for ballots
  - `BackupServer`: periodic S3 backup and restoration support

Web code calls the context modules rather than accessing DETS tables directly.

### Web layer

The web layer handles HTTP routing, rendering, session/LiveView behavior, and
browser-facing interactions.

- `lib/web.ex` provides shared `use AwardsVoter.Web, :controller`, `:view`,
  `:live_view`, `:live_component`, `:router`, and `:channel` definitions.
- `lib/web/endpoint.ex` defines Phoenix endpoints, static asset serving,
  sockets, session settings, request parsing, and the router plug.
- `lib/web/router.ex` defines the browser routes for public ballot flows and
  administrative show management.
- `lib/web/controllers/` contains traditional Phoenix controllers.
- `lib/web/live/` contains interactive LiveViews and LiveComponents for
  creating, editing, comparing, and summarizing ballots and shows.
- `lib/web/views/` and `lib/web/templates/` provide server-rendered EEx/LEEX
  views and layouts.
- `lib/web/channels/user_socket.ex` defines the application user socket.
- `lib/web/telemetry.ex` defines telemetry/metrics integration.

The browser UI is split into two main areas:

- **Ballot area:** home page, new/edit/compare ballot flows, ballot display,
  show scoreboard, and show ballot summary.
- **Admin area:** show listing, show details, show editing, category editing,
  contestant editing, deletion, and JSON show upload.

### Frontend assets

The `assets/` directory contains webpack/Tailwind inputs:

- `js/app.js` initializes the browser application.
- `js/firebase.js` contains Firebase integration used by the client.
- `css/` contains application styles.
- `static/` contains images, fonts, and public static files.
- `webpack.config.js`, `postcss.config.js`, and `tailwind.config.js` define
  asset processing.

Compiled assets are served by the Phoenix endpoint.

## Request and Data Flow

### Public ballot flow

1. `BallotController.home/2` lists shows and removes shows with voting disabled.
2. `BallotNew` creates or reopens a ballot for the current voter and show.
3. `BallotEdit` updates the ballot's category selections.
4. The LiveView calls `AwardsVoter.Context.Ballots`, which validates with embedded
   Ecto changesets and saves through `BallotTable`.
5. `BallotController.get_ballot/2` retrieves the ballot and show and renders the
   read-only or editable view according to parameters and the show air time.

### Admin show flow

1. `AdminController` receives show-management requests.
2. It delegates show operations to `AwardsVoter.Context.Admin`.
3. Show changes are validated using embedded `Show`, `Category`, and `Contestant`
   changesets.
4. `ShowTable` persists the updated show by UUID key in its DETS file.

### Scoring and summaries

A vote is considered correct when the selected contestant matches the category
winner. `AwardsVoter.Context.Ballots.count_correct_votes/1` counts winning votes
for a ballot. LiveViews and controllers use show and ballot context data to
build the scoreboard and summary displays.

## Persistence and Backup

The table names and data files are environment-specific:

| Environment | Show table | Ballot table |
| --- | --- | --- |
| Development | `dev_show.dets` | `dev_ballot.dets` |
| Test | `test_show_table.dets` | `test_ballot_table.dets` |
| Production | `show.dets` | `ballot.dets` |

`ShowTable` and `BallotTable` are registered OTP GenServers. They serialize DETS
operations through `GenServer.call/3`, keeping table access behind stable APIs.
DETS uses keyed records:

- `{show_id, Show}`
- `{ballot_id, Ballot}`

When `run_backups` is enabled, `BackupServer`:

- schedules uploads at a one-hour interval; currently two timer chains can
  cause roughly twice as many uploads;
- downloads a table from S3 when a local table is missing or too small;
- separates backup objects by `dev/` or `prod/` prefix.

S3 configuration is provided through `ExAws` and AWS credentials. Development
backups are disabled by `config/dev.exs`, and test backups are disabled by
`config/test.exs`.

## Routing

The main public routes are:

- `/` - enabled-show home page
- `/ballots/:id` - view a ballot
- `/ballots/:show_id/new` - create or reopen a ballot
- `/ballots/:id/edit` - edit a ballot
- `/ballots/:first_ballot/:second_ballot` - compare ballots
- `/show/:id/scoreboard` - show scoreboard
- `/show/:id/summary` - ballot summary

The admin routes are under `/admin`:

- `/admin` - admin home
- `/admin/shows` - show list
- `/admin/shows/:id` - show details
- `/admin/shows/:id/edit` - LiveView show editor
- `/admin/shows/:id` - delete show
- `/admin/shows/json` - upload show JSON

The LiveDashboard is enabled only in development and test environments.

## Configuration and Deployment

Environment configuration is under `config/`:

- `config.exs` - shared table names and Phoenix endpoint settings
- `dev.exs` - HTTPS on port 4001, code reloading, webpack watcher, no backups
- `test.exs` - test endpoint and test table names
- `prod.exs` - HTTP port from `PORT`, production table names, HTTPS/HSTS settings

`elixir_buildpack.config`, `phoenix_static_buildpack.config`, and `rel/`
contain deployment/runtime support. `scripts/` contains show JSON imports and
award-show seed data.

## Testing

Tests mirror the main source organization under `test/`:

- `test/context/models/` validates embedded models and changesets
- `test/context/tables/` validates DETS table behavior
- `test/web/` validates web views and LiveView/controller behavior
- `test/support/` contains test fixtures and factories

Tests use environment-specific DETS table names and disable S3 backups.
