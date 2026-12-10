# Process Architecture

## Overview

AwardsVoter is a single OTP application built around one top-level supervisor.
Its processes serve three main roles:

1. manage PostgreSQL connections and production migrations;
2. serve Phoenix HTTP, LiveView, static assets, and PubSub traffic;
3. run persistent nominee enrichment work.

The application has no process per domain record. HTTP and LiveView
processes use the Ecto repository's database connection pool.

## OTP Supervision Tree

```mermaid
flowchart TD
    VM[BEAM VM]
    App[AwardsVoter OTP Application]
    Sup[AwardsVoter.Context.Supervisor<br/>Supervisor :one_for_one]

    Repo[AwardsVoter.Repo<br/>PostgreSQL connection pool]
    Migrator[Ecto.Migrator<br/>production only]
    Telemetry[AwardsVoter.Web.Telemetry<br/>Supervisor]
    Poller[:telemetry_poller]
    PubSub[Phoenix.PubSub<br/>AwardsVoter.PubSub]
    Endpoint[AwardsVoter.Web.Endpoint<br/>Phoenix Endpoint]
    Tasks[Enrichment task supervisor]
    Worker[Enrichment worker]

    VM --> App
    App --> Sup
    Sup --> Repo
    Sup -. production .-> Migrator
    Sup --> Telemetry
    Telemetry --> Poller
    Sup --> PubSub
    Sup --> Endpoint
    Sup --> Tasks
    Sup --> Worker
```

`AwardsVoter.Context.Application.start/2` creates
`AwardsVoter.Context.Supervisor` with `strategy: :one_for_one`. The supervisor
starts the repository, production migrator, telemetry, PubSub, endpoint, and
the enrichment task supervisor and worker. The worker is disabled in tests
unless started explicitly.

An abnormal child failure restarts only that child.

## Application Entry Process

```mermaid
sequenceDiagram
    participant Beam as BEAM Application Controller
    participant App as Context.Application
    participant Sup as Context.Supervisor
    participant Children as Supervised Processes

    Beam->>App: start(:normal, args)
    App->>Sup: Supervisor.start_link(children)
    Sup->>Children: start Repo
    opt production
        Sup->>Children: run Ecto migrations
    end
    Sup->>Children: start Telemetry
    Sup->>Children: start Phoenix.PubSub
    Sup->>Children: start Web.Endpoint
    Sup->>Children: start enrichment task supervisor and worker
    Sup-->>Beam: {:ok, supervisor_pid}
```

`AwardsVoter.Context.Application.config_change/3` forwards Phoenix endpoint
runtime configuration changes to `AwardsVoter.Web.Endpoint`.

## PostgreSQL Persistence

`ShowTable` and `BallotTable` are persistence modules, not processes. They
use `AwardsVoter.Repo` to read and write PostgreSQL. Batch saves run in
transactions; the database manages concurrent access. Production migrations
run before the endpoint starts.

`Catalog` persists relational shows/categories/nominations and batch-loads
their pinned entity revisions into the existing form/presentation models.
`Entities` owns identity linking and immutable revision approval. Catalog
mutations share a PostgreSQL advisory transaction lock; editor saves merge
original/current/updated values by ID and reject conflicting changes.
Relational votes and winners reference nomination IDs, not copied names.
Ballot projection batch-loads the shows and detail revisions, including
archived records needed to interpret saved selections.

Enrichment jobs, work items, candidates and drafts are also stored in
PostgreSQL. A leased, fenced claim coordinates a single active work item across
instances; requests run outside database transactions. A restarted worker
recovers expired claims, so an interrupted request can be repeated. A bounded
24-hour database cache stores successful search results, while provider
cooldowns coordinate retries. Review saves lock the show and check selected
fields against the snapshot before applying them. Work is grouped by entity
and provider, filtering intentional suppression per target before grouping.
One approved revision updates the show's active linked nominations together.
Existing other shows retain their pins until explicitly updated. Job payloads
use a versioned JSON envelope, not serialized Erlang presentation structs;
provider provenance retains its original string-keyed JSON metadata.

The legacy DETS/S3 backup server is not started and does not back up
PostgreSQL. Gigalixir's free database provides no automatic backups.

## Telemetry Process

`AwardsVoter.Web.Telemetry` is a supervisor with a `:telemetry_poller` child.

```mermaid
flowchart TD
    Top[AwardsVoter.Context.Supervisor]
    Telemetry[AwardsVoter.Web.Telemetry<br/>Supervisor]
    Poller[:telemetry_poller]
    Metrics[Telemetry events/metrics]
    LiveDashboard[Phoenix LiveDashboard<br/>dev/test only]

    Top --> Telemetry
    Telemetry --> Poller
    Poller -->|periodic VM measurements| Metrics
    Metrics --> LiveDashboard
```

Phoenix endpoint and router telemetry events are consumed as metrics; database
metrics are currently commented out.

## Phoenix Endpoint and Request Processes

Phoenix and Plug handle short-lived request work outside the application's
top-level supervision tree. The exact worker/process count and internals are
managed by the Phoenix, Plug, Cowboy, and BEAM layers.

```mermaid
sequenceDiagram
    participant Browser
    participant Cowboy as Phoenix/Cowboy Listener
    participant Endpoint as AwardsVoter.Web.Endpoint
    participant Router as AwardsVoter.Web.Router
    participant Controller as Phoenix Controller
    participant Context as Admin/Ballots Context
    participant Table as PostgreSQL via Repo

    Browser->>Cowboy: HTTP request
    Cowboy->>Endpoint: connection/request
    Endpoint->>Endpoint: static/session/parser/telemetry plugs
    Endpoint->>Router: dispatch browser pipeline
    Router->>Controller: route match
    Controller->>Context: business operation
    Context->>Table: query or save
    Table-->>Context: reply
    Context-->>Controller: domain result
    Controller-->>Browser: rendered HTML response
```

The endpoint owns:

- static asset serving;
- normal HTTP or HTTPS listeners;
- request parsing and sessions;
- WebSocket endpoints;
- LiveView routing;
- LiveDashboard request logging;
- dispatch into the Phoenix router.

A conventional controller call is typically handled by one request process and
returns a response. It should not be confused with a persistent application
process in the top-level supervisor.

## LiveView Process Model

LiveView routes are declared in `AwardsVoter.Web.Router`. When a browser first
opens a LiveView URL, Phoenix renders the initial page and establishes a
LiveView WebSocket connection. LiveView then keeps a server-side LiveView
process for that connected browser session.

```mermaid
sequenceDiagram
    participant Browser
    participant Endpoint as Phoenix Endpoint
    participant LV as LiveView Process
    participant Context as Admin/Ballots Context
    participant Table as PostgreSQL via Repo
    participant PubSub as Phoenix.PubSub

    Browser->>Endpoint: HTTP mount request
    Endpoint->>LV: start/coordinate LiveView mount
    LV->>Context: load show/ballot
    Context->>Table: query
    Table-->>Context: data
    Context-->>LV: assigns
    LV-->>Browser: initial HTML
    Browser->>LV: LiveView WebSocket event
    LV->>LV: handle_event/patch/update assigns
    LV->>Context: save/show/winner operation
    Context->>Table: save
    Table-->>LV: :ok/error
    LV->>PubSub: broadcast_from
    PubSub-->>LV: relevant subscribed LiveViews
    LV-->>Browser: changed HTML diff
```

There is no shared domain process per show or ballot. Each LiveView keeps its
own state in process memory, exposed as LiveView assigns. Shared long-lived
data is reloaded from `ShowTable` and `BallotTable`.

Relevant LiveViews include:

- `BallotNew`;
- `BallotEdit`;
- `BallotCompare`;
- `Scoreboard`;
- `BallotsSummary`;
- `AdminShowEdit`;
- admin show/category/contestant detail components.

LiveView processes are not children of `AwardsVoter.Context.Supervisor`.
Phoenix/LiveView infrastructure manages their lifetimes. They end when the
browser disconnects, navigates away, or the connection is otherwise terminated.

## PubSub Fan-Out

The application subscribes LiveViews to show-specific topics:

```text
show:<show_id>
```

```mermaid
flowchart LR
    Editor[Admin show LiveView]
    EditorSave[Admin context/save ShowTable]
    PubSub[Phoenix.PubSub<br/>AwardsVoter.PubSub]
    Scoreboard[Scoreboard LiveView]
    Summary[Summary LiveView]
    Compare[Ballot Compare LiveView]
    BallotEdit[Ballot Edit LiveView]

    Editor -->|set winner| EditorSave
    EditorSave -->|broadcast winner_updated| PubSub
    PubSub -->|show topic| Scoreboard
    PubSub -->|show topic| Summary
    PubSub -->|show topic| Compare
    PubSub -->|show topic| BallotEdit

    Voter[Ballot Edit LiveView]
    Voter -->|save ballot| EditorSave
    Voter -->|broadcast ballot_updated| PubSub
    PubSub -->|show topic| Scoreboard
    PubSub -->|show topic| Summary
```

The diagram is broader than the current subscriptions: each LiveView subscribes
only to topics it uses. Examples include scoreboard and summary LiveViews
subscribing for winner and ballot updates, while comparison LiveViews handle
winner updates.

`broadcast_from!/4` sends an event from the current process, preventing that
process from receiving its own broadcast. PubSub then delivers the message to
other subscribed processes as `Phoenix.Socket.Broadcast` messages, which are
handled by `handle_info/2`.

## WebSocket and Socket Processes

The endpoint declares two WebSocket families:

- `/live`: Phoenix LiveView socket;
- `/socket`: `AwardsVoter.Web.UserSocket`.

The `UserSocket` is currently anonymous and does not define application channels
or authenticated socket IDs. It is a connection-level Phoenix Socket
integration. There is no active channel process model in the application today.

LiveView's `/live` socket is where the LiveView process is attached to the
browser connection and receives events/diffs.

## Process Interaction Summary

```mermaid
sequenceDiagram
    participant Browser
    participant LV as LiveView Process
    participant PubSub as Phoenix.PubSub
    participant Admin as Admin Context
    participant Ballots as Ballots Context
    participant ShowTable as ShowTable via Repo
    participant BallotTable as BallotTable via Repo

    Browser->>LV: mount/event
    LV->>Admin: show operation
    Admin->>ShowTable: query or save
    ShowTable-->>Admin: show data/:ok
    LV->>Ballots: ballot operation
    Ballots->>BallotTable: query or save
    BallotTable-->>Ballots: ballot data/:ok
    LV->>PubSub: broadcast_from
    PubSub-->>LV: broadcast to other LiveViews
    LV-->>Browser: LiveView diff
```

## Restart and Failure Implications

- The top-level supervisor uses `:one_for_one`, so a failed child is restarted
  independently.
- If PostgreSQL is unavailable, persistence calls can fail until connectivity
  is restored.
- The LiveView process owns transient UI state; reconnecting may rerun its
  `mount/3` and reload shared state from PostgreSQL.
- PubSub state is in the application process supervision tree, while broadcasts
  are transient messages rather than persisted records.
- The legacy backup process is not started.

## Scope of This Document

This document describes application-visible OTP processes and relevant Phoenix
process boundaries. It intentionally does not cover Cowboy acceptor internals,
BEAM scheduler behavior, Phoenix/LiveView internals, ETS scheduling details, or
the internal implementation of PubSub distribution.
