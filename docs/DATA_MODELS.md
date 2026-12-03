# Data Models

## Storage Overview

The application uses Ecto embedded schemas for model structure, changesets,
validation, and JSON-shaped data conversion. It does not use an Ecto repository
or relational tables.

Persistent application data is stored in Erlang DETS files through two
`GenServer` modules:

| Domain object | DETS table | Environment table names | Key/value shape |
| --- | --- | --- | --- |
| `Show` | `AwardsVoter.Context.Tables.ShowTable` | `dev_show.dets`, `test_show_table.dets`, `show.dets` | `{show.id, Show}` |
| `Ballot` | `AwardsVoter.Context.Tables.BallotTable` | `dev_ballot.dets`, `test_ballot_table.dets`, `ballot.dets` | `{ballot.id, Ballot}` |

Shows and ballots receive UUIDs in the application context. `ShowTable` and
`BallotTable` serialize all reads and writes as `GenServer.call/3` operations.
Environment-specific names come from `config/*.exs`.

`Category`, `Contestant`, and `Vote` are embedded objects. They are not stored
in independent DETS tables or assigned application-level primary keys for
normal storage. Consequently, relationships are represented by embedded copies
rather than database foreign keys.

## Object Relationship Model

```mermaid
classDiagram
    direction TB

    class Show {
        +UUID id
        +string name
        +string description
        +string air_datetime
        +boolean voting_enabled?
        +Category[] categories
    }

    class Category {
        +string name
        +string description
        +Contestant[] contestants
        +Contestant winner
    }

    class Contestant {
        +string name
        +string description
        +string image_url
        +string youtube_url
        +string spotify_url
        +string wiki_url
        +string billboard_stats
    }

    class Ballot {
        +UUID id
        +string voter
        +string ballot_name
        +UUID show_id
        +Vote[] votes
    }

    class Vote {
        +Category category
        +Contestant contestant
    }

    Show "1" *-- "0..*" Category : embeds
    Category "1" *-- "0..*" Contestant : nominees
    Category "0..1" --> "1" Contestant : winner
    Ballot "1" *-- "0..*" Vote : embeds
    Vote --> Category : selected category copy
    Vote --> Contestant : selected contestant copy
    Ballot ..> Show : show_id
```

The `Show` and `Ballot` relationships to `Show` are logical:

- `Show` contains categories directly.
- `Ballot.show_id` identifies the show whose categories the ballot applies to.
- Each `Vote.category` and `Vote.contestant` stores embedded model copies.

Because votes can retain copies of show data, a vote remains user-visible even
as the corresponding show is loaded, edited, or compared. The data model does
not enforce cross-table referential integrity; application code is responsible
for matching IDs and names.

## Show

**Module:** `AwardsVoter.Context.Models.Show`

**Purpose:** Represents an award show and the categories and nominees being
presented to users. A show controls which voting area is available, when it
airs, and whether voting is enabled.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `id` | UUID string | Generated on creation | Stable identifier used in routes, ballot `show_id`, DETS keys, and PubSub topics |
| `name` | string | Yes | Name shown on the home page and show/admin screens |
| `description` | string | No | Administrative or public description of the show |
| `air_datetime` | ISO-8601-style string | No | Show start time used to determine the voting deadline |
| `voting_enabled?` | boolean | No; defaults to `false` | Controls whether the show appears on the public home page |
| `categories` | embedded category list | No | Categories users predict and administrators edit |

Shows are created by `AwardsVoter.Context.Admin.create_show/1`. The show context
generates an ID if none exists and saves the show through `ShowTable`.

The air-time check gives users a ten-minute voting buffer after `air_datetime`.
An empty or `nil` air date is treated as permitting voting.

**DETS storage:** One complete show, including all embedded categories and
contestants, is stored under its UUID in `ShowTable`.

**Main operations:**

- list all shows
- look up a show by ID
- create or delete a show
- save show updates
- add/remove/update categories and contestants
- set a category winner

## Category

**Module:** `AwardsVoter.Context.Models.Category`

**Purpose:** Represents one award category within a show, such as "Album of the
Year" or "Video of the Year". It contains the nominees and, after results are
entered, the actual winner.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `name` | string | Yes | Category title displayed while building or viewing a ballot |
| `description` | string | No | Context or rules shown for the category |
| `contestants` | embedded contestant list | No | Nominees that a user can select |
| `winner` | embedded contestant | No | Official winner selected by an administrator |

Categories are embedded in `Show.categories`; they are not separate DETS keys.
Administrators may add, remove, or update categories. The category name is used
as a lookup key by application code, but it is not globally unique unless
unique within a show.

The winner is a copy of a contestant embedded in `Category.winner`. This is
separate from `Category.contestants`, although application updates are expected
to select a contestant from that list.

**Scoring meaning:** A user's vote is correct when:

```text
vote.category.winner.name == vote.contestant.name
```

## Contestant

**Module:** `AwardsVoter.Context.Models.Contestant`

**Purpose:** Represents a nominee or entry that can win a category. Contestants
may be people, songs, albums, films, artists, or other award-specific entries.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `name` | string | Yes | Primary label shown in choices and summaries |
| `description` | string | No | Background and selection context for the nominee |
| `image_url` | string | No | Optional image displayed with the contestant |
| `youtube_url` | string | No | Optional YouTube embed or video link |
| `spotify_url` | string | No | Optional Spotify embed or track link |
| `wiki_url` | string | No | Optional reference link to an external article |
| `billboard_stats` | string | No | Optional award/chart statistics displayed to users |

Contestants are embedded in a category's `contestants` list. The same semantic
contestant can appear in more than one category within a show, with a separate
embedded object for each appearance.

Contestants are also embedded in votes and category winners. Application logic
currently determines identity primarily by the contestant `name`, not a separate
UUID or a cross-record foreign key.

## Ballot

**Module:** `AwardsVoter.Context.Models.Ballot`

**Purpose:** Represents one user's set of predictions for one show. The ballot
is the primary competitive record used for scoreboards, summaries, and
ballot-vs-ballot comparison.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `id` | UUID string | Generated on creation | Stable ballot route and DETS key |
| `voter` | string | Yes | Firebase user UID used to associate one voter with a show |
| `ballot_name` | string | Yes | Display name entered by the voter or derived from their email |
| `show_id` | UUID string | Yes | Identifies the show; used to load show data and find ballots |
| `votes` | embedded vote list | No | Selected contestant predictions, generally one entry per category |

`Ballot.changeset/2` requires `voter`, `show_id`, and `ballot_name`. The
`votes` collection is optional at changeset level, allowing a ballot to be
created before category selections are submitted.

The application prevents a voter from having multiple ballots for the same show:

```text
BallotTable.get_by_voter_and_show(voter, show_id)
```

When a voter returns, the existing ballot is reopened and renamed if a new
display name is supplied. Editing replaces the ballot's `votes` list and saves
the complete ballot.

**DETS storage:** One complete ballot, including embedded vote records, is
stored under `ballot.id` in `BallotTable`.

**Main operations:**

- create a ballot
- get a ballot by ID
- find a voter/show ballot pair
- list ballots for a show
- list ballots for a voter
- save or replace a complete ballot
- count correct votes

## Vote

**Module:** `AwardsVoter.Context.Models.Vote`

**Purpose:** Represents one user's prediction for one award category. It ties
a selected contestant to the category in which the prediction was made.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `category` | embedded category copy | Yes | Category context, including the official winner when known |
| `contestant` | embedded contestant copy | No at changeset level | Nominee selected by the voter |

The `Vote` changeset requires `category`; `contestant` is represented in the
embedded structure but is not explicitly required by `validate_required/2`.
The editing UI filters out selections with a `nil` contestant before saving,
so normally a saved vote contains one category and one contestant.

When a vote is created, application code looks up the category and contestant
from the current show and converts them to maps before passing them to
`Ballots.create_vote/1`. The resulting `Vote` contains embedded copies rather
than references to independent records.

These copies may become stale when an administrator edits show details or sets
a winner later. Scoreboard and summary code generally resolves the winner from
the current `Show` and matches it against the vote's contestant name, rather
than relying only on the winner copy stored inside the vote.

**DETS storage:** A vote is not stored independently. It is nested in the
`Ballot.votes` collection and persisted together with the ballot.

**Scoring method:**

```elixir
Vote.winning_vote?(vote)
```

This compares the embedded contestant name with `category.winner.name`.
`Ballots.count_correct_votes/1` counts all winning votes in a ballot.
Summary views use the same contestant/winner comparison to rank and display
ballots.

## Persistence Indexing and Queries

DETS provides key/value storage rather than a relational query engine.
`BallotTable` performs the following application-level lookup patterns:

| Operation | Mechanism | Identity |
| --- | --- | --- |
| Look up a ballot | `:dets.lookup/2` | `ballot.id` |
| Look up all ballots | `:dets.match/2` | All `{id, ballot}` records |
| Find one voter/show pair | `:dets.select/2` match spec | `voter` plus `show_id` |
| Find all ballots for a voter | `:dets.select/2` match spec | `voter` |
| Find all ballots for a show | `:dets.select/2` match spec | `show_id` |
| Look up a show | `:dets.lookup/2` | `show.id` |
| Find all shows | `:dets.match/2` | All `{id, show}` records |

There is no secondary index implementation for voters or show IDs. These lookups
scan ballot records using ETS match specifications and are therefore dependent
on DETS table size. This is adequate for the application's current small-data
model but would require an index or database migration for large-scale use.

## Environment Table Mapping

| Mix environment | Show table | Ballot table | Backups |
| --- | --- | --- | --- |
| `dev` | `:dev_show` / `dev_show.dets` | `:dev_ballot` / `dev_ballot.dets` | Disabled in `config/dev.exs` |
| `test` | `:test_show_table` / `test_show_table.dets` | `:test_ballot_table` / `test_ballot_table.dets` | Disabled in `config/test.exs` |
| `prod` | `:show` / `show.dets` | `:ballot` / `ballot.dets` | Enabled when configured |

Optional `BackupServer` uploads these files to the `awards-voter-backups` S3
bucket under `dev/` or `prod/` prefixes. Its one-hour scheduling currently
creates two timer chains. Table startup also attempts to restore missing or
undersized local DETS files.

## Data Lifecycle Example

1. An administrator imports or creates a `Show`.
2. The show contains embedded `Category` records.
3. Each category contains embedded `Contestant` records.
4. `ShowTable` stores the complete show under `show.id`.
5. A Firebase-authenticated browser user creates or reopens a `Ballot`.
6. `Ballot.voter` stores the Firebase UID and `Ballot.show_id` identifies the
   show.
7. Editing the ballot creates embedded `Vote` records for selected categories
   and contestants.
8. `BallotTable` stores the complete ballot under `ballot.id`.
9. An administrator sets `Category.winner`.
10. Scoring compares embedded vote contestants with winners from the show and
    embedded winner copies.
