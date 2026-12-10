# Data Models

## Storage Overview

PostgreSQL stores the relational domain. Ecto embedded models remain as
form/presentation projections to preserve existing templates; they are not
stored as whole writable show/ballot JSON documents.

| Domain object | Persistence module | PostgreSQL table |
| --- | --- | --- |
| `Show` | `AwardsVoter.Context.Tables.ShowTable` | `shows` |
| `Ballot` | `AwardsVoter.Context.Tables.BallotTable` | `ballots` |
| Category | `Records.CategoryRecord` | `categories` |
| Nomination | `Records.Nomination` | `nominations` |
| Shared identity | `Records.Entity` | `entities` |
| Approved details | `Records.EntityRevision` | `entity_revisions` |
| Provider subject ID | `Records.EntityIdentifier` | `entity_identifiers` |
| Vote | `Records.VoteRecord` | `votes` |
| Enrichment job | `AwardsVoter.Context.Tables.EnrichmentJob` | `enrichment_jobs` |
| Enrichment work item | `AwardsVoter.Context.Tables.EnrichmentItem` | `enrichment_items` |

`Records` abbreviates `AwardsVoter.Context.Records`. Domain rows use UUID
primary keys and ownership foreign keys. Categories/nominations have explicit
positions; shows/categories/nominations use `archived_at` for soft deletion.

JSON remains for sourced facts/provenance, flexible nomination associations,
field overrides, and versioned background workflow payloads.

## Relational Identity and Versioning

- `entities`: canonical `name`, `kind`, and `current_revision_id` for new shows.
- `entity_revisions`: entity ID, version, approved detail URLs/text,
  achievements JSON, sourced image/provenance and approval date. Insert-only
  application APIs and a database trigger enforce immutability.
- `entity_identifiers`: unique provider/namespace/external ID. IGDB game IDs,
  TMDB movie/TV IDs and Wikidata subject IDs are distinct from award IDs.
- `nominations`: category/entity/pinned-revision IDs, ceremony display name,
  position, associations JSON and overrides JSON.

Approve once per entity for a show; all active linked nominations move to the
same revision transactionally. A new appearance in that show uses its existing
pin, not a newer global default. Other shows retain their images/facts until
explicitly updated. Name-only matches require confirmation.

An absent override key inherits; `null` suppresses a value. Associations
require a role, entity ID and an owned revision ID, plus optional JSON context.
A person's related work does not supply their primary identity or facts.

The object diagram below describes the **presentation projection**, not
database storage.

## Presentation Object Model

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
        +string metacritic_url
        +string billboard_stats
        +map[] sourced_achievements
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
    Vote --> Category : loaded category reference
    Vote --> Contestant : loaded nomination reference
    Ballot ..> Show : show_id
```

`Catalog` batch-loads ordered categories/nominations and pinned revisions into
these structs. Ballot projections resolve stored foreign keys against current
show records, including archived entries when needed. Winner/category,
revision/entity and vote/ballot/show/nomination ownership are enforced by
composite foreign keys.

## Show

**Module:** `AwardsVoter.Context.Models.Show`

**Purpose:** Represents an award show and the categories and nominees being
presented to users. A show controls which voting area is available, when it
airs, and whether voting is enabled.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `id` | UUID string | Generated on creation | Stable identifier used in routes, ballot `show_id`, database keys, and PubSub topics |
| `name` | string | Yes | Name shown on the home page and show/admin screens |
| `family` | string | No | Award ceremony family used for compatible nomination sources and descriptions |
| `subject_tags` | string list | No; defaults to `[]` | Show subject hints: TV, Film, Video Games, Books, and Music |
| `description` | string | No | Administrative or public description of the show |
| `air_datetime` | ISO-8601-style string | No | Show start time used to determine the voting deadline |
| `published?` | boolean | No; defaults to `false` | Controls public visibility, independently of voting |
| `voting_enabled?` | boolean | No; defaults to `false` | Enables real ballot creation and updates for published shows |
| `categories` | embedded category list | No | Categories users predict and administrators edit |

Shows are created by `AwardsVoter.Context.Admin.create_show/1`. The show context
generates an ID if none exists and saves the show through `ShowTable`.

The air-time check gives users a ten-minute voting buffer after `air_datetime`.
An empty or `nil` air date is treated as permitting voting.

**PostgreSQL storage:** `shows` stores ceremony fields; related `categories`
and `nominations` store ordered appearances and pinned revisions.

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

`categories` stores independent rows owned by a show. The presentation model's
`winner` is resolved from `winner_nomination_id`, which must belong to that
category. Names are labels, not vote or winner identity keys.

**Scoring meaning:** A user's vote is correct when:

```text
vote.category.winner.id == vote.contestant.id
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
| `metacritic_url` | string | No | Manually entered Metacritic HTTPS link |
| `billboard_stats` | string | No | Optional award/chart statistics displayed to users |
| `sourced_achievements` | list of maps | No | Individually approved facts, including provider, metric, value, source URL, source ID and retrieval time |
| `sourced_image` | map | No | Optional approved IGDB cover or TMDB poster provenance: provider, source identity, provider page URL, image URL, attribution and retrieval time |

Each projected contestant represents one nomination UUID. Repeated appearances
have distinct nomination IDs but can share one entity and pinned revision.
Effective values come from the revision plus nomination-specific overrides.
Votes and winners identify the appearance, not its name or shared entity.

## Ballot

**Module:** `AwardsVoter.Context.Models.Ballot`

**Purpose:** Represents one user's set of predictions for one show. The ballot
is the primary competitive record used for scoreboards, summaries, and
ballot-vs-ballot comparison.

| Field | Type | Required | User-facing/application meaning |
| --- | --- | --- | --- |
| `id` | UUID string | Generated on creation | Stable ballot route and database key |
| `voter` | string | Yes | Firebase user UID used to associate one voter with a show |
| `ballot_name` | string | Yes | Display name entered by the voter or derived from their email |
| `show_id` | UUID string | Yes | Identifies the show; used to load show data and find ballots |
| `votes` | embedded vote list | No | Selected contestant predictions, generally one entry per category |

`Ballot.changeset/2` requires `voter`, `show_id`, and `ballot_name`. The
`votes` collection is optional at changeset level, allowing a ballot to be
created before category selections are submitted.

The normal form reopens an existing voter/show ballot; there is no database
uniqueness constraint, so concurrent requests can create duplicates:

```text
BallotTable.get_by_voter_and_show(voter, show_id)
```

When a voter returns, the existing ballot is reopened and renamed if a new
display name is supplied. Editing replaces the ballot's `votes` list and saves
the complete ballot.

**PostgreSQL storage:** `ballots` stores the ballot fields and `votes` stores
category/nomination references, unique by ballot/category. Saving replaces the
ballot's vote rows transactionally.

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

The editing UI uses category/nomination IDs. The presentation `Vote` contains
resolved structs; `votes` stores their foreign keys, not copied details.
Renaming a category/nominee cannot redirect or invalidate an existing vote.
Ownership constraints prevent selecting another show's category or another
category's nominee.

**Scoring method:**

```elixir
Vote.winning_vote?(vote)
```

This compares the selected nomination ID with `category.winner.id`.
`Ballots.count_correct_votes/1` counts all winning votes in a ballot.
Summary views use the same contestant/winner comparison to rank and display
ballots.

## Persistence Indexing and Queries

PostgreSQL indexes ballot voter/show lookups, ordered category/nomination
loading, entity membership, provider IDs and background work status. Show and
ballot projections use batched queries rather than per-nominee loads. Development,
test, and production use separate databases; see
[configuration](DEPENDENCIES_AND_CONFIG.md#configuration-layout).

## Data Lifecycle Example

1. An administrator imports or creates a `Show`.
2. Ordered category rows belong to the show.
3. Nomination rows reference their reusable entity and pinned revision.
4. `Catalog` projects these records into existing `Show`/`Category`/`Contestant` models.
5. A Firebase-authenticated browser user creates or reopens a `Ballot`.
6. `Ballot.voter` stores the Firebase UID and `Ballot.show_id` identifies the
   show.
7. Editing the ballot selects category and nomination UUIDs.
8. `BallotTable` saves the ballot and relational vote rows transactionally.
9. An administrator sets the category's winner nomination FK.
10. Scoring compares vote/winner nomination IDs; archived references remain stored.
