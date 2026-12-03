# Process Architecture

## Overview

AwardsVoter is a single OTP application built around one top-level supervisor.
Its processes serve three main roles:

1. manage shared state and DETS persistence;
2. serve Phoenix HTTP, LiveView, static assets, and PubSub traffic;
3. perform scheduled S3 backup work.

The application is process-light because it does not use a database pool,
supervised task workers, or one process per domain record. Most HTTP and
LiveView processes read shared state by calling the two table `GenServer`s.

## OTP Supervision Tree

```mermaid
flowchart TD
    VM[BEAM VM]
    App[AwardsVoter OTP Application]
    Sup[AwardsVoter.Context.Supervisor<br/>Supervisor :one_for_one]

    ShowTable[AwardsVoter.Context.Tables.ShowTable<br/>named GenServer]
    BallotTable[AwardsVoter.Context.Tables.BallotTable<br/>named GenServer]
    Backup[AwardsVoter.Context.Tables.BackupServer<br/>named GenServer]
    Telemetry[AwardsVoter.Web.Telemetry<br/>Supervisor]
    Poller[:telemetry_poller]
    PubSub[Phoenix.PubSub<br/>AwardsVoter.PubSub]
    Endpoint[AwardsVoter.Web.Endpoint<br/>Phoenix Endpoint]

    VM --> App
    App --> Sup
    Sup --> ShowTable
    Sup --> BallotTable
    Sup -. when run_backups .-> Backup
    Sup --> Telemetry
    Telemetry --> Poller
    Sup --> PubSub
    Sup --> Endpoint
```

`AwardsVoter.Context.Application.start/2` creates
`AwardsVoter.Context.Supervisor` with `strategy: :one_for_one`. The supervisor
starts the show and ballot tables first, then optionally the backup server,
telemetry, PubSub, and endpoint.

An abnormal child failure restarts only that child. Contexts and web processes
call the child names to find the surviving process, so registered names are
part of the application architecture.

## Application Entry Process

```mermaid
sequenceDiagram
    participant Beam as BEAM Application Controller
    participant App as Context.Application
    participant Sup as Context.Supervisor
    participant Children as Supervised Processes

    Beam->>App: start(:normal, args)
    App->>App: Read run_backups
    App->>Sup: Supervisor.start_link(children)
    Sup->>Children: start ShowTable
    Sup->>Children: start BallotTable
    opt run_backups is true
        Sup->>Children: start BackupServer
    end
    Sup->>Children: start Telemetry
    Sup->>Children: start Phoenix.PubSub
    Sup->>Children: start Web.Endpoint
    Sup-->>Beam: {:ok, supervisor_pid}
```

`AwardsVoter.Context.Application.config_change/3` forwards Phoenix endpoint
runtime configuration changes to `AwardsVoter.Web.Endpoint`.

## DETS Table Processes

### ShowTable

`AwardsVoter.Context.Tables.ShowTable` is a named `GenServer` registered as
`AwardsVoter.Context.Tables.ShowTable`.

```mermaid
flowchart LR
    Context[Admin context]
    Server[ShowTable GenServer]
    DETS[:dets show file]
    Backup[BackupServer module functions]

    Context -->|GenServer.call| Server
    Server <-->|open/read/write/close| DETS
    Server -. calls at startup when enabled .-> Backup
    Backup -. download/restore .-> DETS
```

The process owns operations for:

- `:get_all`
- `{:lookup, show_id}`
- `{:upsert, show_tuples}`
- `{:delete, show_id}`

It opens the environment-specific `.dets` file during `init/1`. On termination,
it closes the DETS file.

The module is started with `restart: :transient`, inherited from `use
GenServer, restart: :transient`. This means the application process supervisor
allows normal exits to stop cleanly but restarts abnormal exits.

### BallotTable

`AwardsVoter.Context.Tables.BallotTable` is a separate named `GenServer` for
ballots.

```mermaid
flowchart LR
    Context[Ballots context]
    Server[BallotTable GenServer]
    DETS[:dets ballot file]
    Backup[BackupServer module functions]

    Context -->|GenServer.call| Server
    Server <-->|open/read/write/close| DETS
    Server -. calls at startup when enabled .-> Backup
    Backup -. download/restore .-> DETS
```

All ballot operations are serialized through this process, including:

- ballot lookup by UUID;
- lookup by voter plus show;
- list ballots for a voter;
- list ballots for a show;
- complete ballot insert/update;
- delete.

The DETS match/selection work is executed inside the table `GenServer`
callback. Callers wait for the callback to reply, providing simple in-process
serialization at the cost of serial reads and writes.

## BackupServer Process

`AwardsVoter.Context.Tables.BackupServer` is a named `GenServer`. During
table startup, restoration is a direct function call executed by each table
process before the backup server starts; periodic uploads run in the backup
server process.

```mermaid
sequenceDiagram
    participant Sup as Context.Supervisor
    participant Backup as BackupServer process
    participant Show as ShowTable
    participant Ballot as BallotTable
    participant S3 as S3

    Sup->>Show: start with download_backups
    Note over Show: Call BackupServer.download_table_if_empty
    Show->>S3: download show file if missing/small
    Sup->>Ballot: start with download_backups
    Note over Ballot: Call BackupServer.download_table_if_empty
    Ballot->>S3: download ballot file if missing/small
    Sup->>Backup: start
    Backup->>Backup: send :upload_backup immediately
    Backup->>Backup: schedule first timer
    Backup->>S3: attempt initial uploads of existing files
    Backup->>Backup: schedule second timer
    loop each timer chain
        Backup->>S3: attempt uploads of existing files
        Backup->>Backup: schedule next timer after 1 hour
    end
```

The server handles timer messages with `handle_info/2`. Startup and the
immediate upload each schedule a timer, creating two recurring chains. It
does not spawn a separate supervised worker per upload.

Backups are disabled in development and test by environment configuration.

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

Phoenix endpoint and router telemetry events are consumed as metrics; no
database metric is active because the application does not run an Ecto
repository.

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
    participant Table as Registered Table GenServer

    Browser->>Cowboy: HTTP request
    Cowboy->>Endpoint: connection/request
    Endpoint->>Endpoint: static/session/parser/telemetry plugs
    Endpoint->>Router: dispatch browser pipeline
    Router->>Controller: route match
    Controller->>Context: business operation
    Context->>Table: GenServer.call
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
    participant Table as Table GenServer
    participant PubSub as Phoenix.PubSub

    Browser->>Endpoint: HTTP mount request
    Endpoint->>LV: start/coordinate LiveView mount
    LV->>Context: load show/ballot
    Context->>Table: GenServer.call
    Table-->>Context: data
    Context-->>LV: assigns
    LV-->>Browser: initial HTML
    Browser->>LV: LiveView WebSocket event
    LV->>LV: handle_event/patch/update assigns
    LV->>Context: save/show/winner operation
    Context->>Table: GenServer.call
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
    participant ShowTable as ShowTable GenServer
    participant BallotTable as BallotTable GenServer

    Browser->>LV: mount/event
    LV->>Admin: show operation
    Admin->>ShowTable: GenServer.call
    ShowTable-->>Admin: show data/:ok
    LV->>Ballots: ballot operation
    Ballots->>BallotTable: GenServer.call
    BallotTable-->>Ballots: ballot data/:ok
    LV->>PubSub: broadcast_from
    PubSub-->>LV: broadcast to other LiveViews
    LV-->>Browser: LiveView diff
```

## Restart and Failure Implications

- The top-level supervisor uses `:one_for_one`, so a failed child is restarted
  independently.
- `ShowTable` and `BallotTable` use transient restart behavior, and are named
  processes.
- If a table process restarts, its `init/1` reopens the DETS file.
- If a table process is unavailable briefly during startup or restart, context
  calls may fail rather than routing around the missing GenServer.
- The LiveView process owns transient UI state; reconnecting may rerun its
  `mount/3` and reload shared state from DETS.
- PubSub state is in the application process supervision tree, while broadcasts
  are transient messages rather than persisted records.
- The backup process is optional and scheduled independently of table writes.

## Scope of This Document

This document describes application-visible OTP processes and relevant Phoenix
process boundaries. It intentionally does not cover Cowboy acceptor internals,
BEAM scheduler behavior, Phoenix/LiveView internals, ETS scheduling details, or
the internal implementation of PubSub distribution.
