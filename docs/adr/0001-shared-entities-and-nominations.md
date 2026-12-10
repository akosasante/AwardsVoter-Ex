# Shared entities and category-specific nominations

Status: implemented.

## Context

Embedded contestant copies conflate a person/work's identity with its appearance
in a category. Caching avoids some HTTP calls but still requires repeating
approval and edits for the same game across categories and ceremonies.

## Decision

Normalize shows, categories, nominations, entities, entity identifiers, immutable
detail revisions, ballots and votes. Keep the existing user/admin layout.

An entity represents the reusable identity. A nomination references its category,
primary entity, and a pinned approved revision. Approve once per entity for the
show, updating its linked nominations together. Newly linked nominations reuse
the show's existing revision, or the entity's approved default for a new show.
Future image/fact updates do not automatically rewrite earlier shows.

Use nomination JSON for evolving secondary relationships and field overrides;
do not add relationship, override, or show/entity profile tables yet. Validate
JSON references and field values. Missing override keys inherit; explicit nulls
suppress a shared value and must not be filled by enrichment.

Only confirmed compatible provider identities may link automatically. Names alone
are suggestions. A performer and associated game remain separate identities;
game facts must not become the performer's facts. Score by nomination ID.

Soft-delete shows/categories/nominations with `archived_at`; retain referenced
votes and prevent hard deletion of referenced entities/revisions.

## Tables

| Table | Principal columns |
| --- | --- |
| shows | id, name, family, subject_tags, description, air_datetime, published, voting_enabled, archived_at, lock_version |
| categories | id, show_id, name, description, position, winner_nomination_id, archived_at, lock_version |
| nominations | id, category_id, entity_id, entity_revision_id, display_name, description, position, associations JSON, overrides JSON, archived_at, lock_version |
| entities | id, name, kind, current_revision_id, lock_version |
| entity_identifiers | id, entity_id, provider, namespace, external_id |
| entity_revisions | id, entity_id, version, approved detail columns, achievements JSON, provenance JSON, approved_at |
| ballots | id, show_id, voter, ballot_name |
| votes | id, ballot_id, show_id, category_id, nomination_id |

Identifiers are unique by provider/namespace/external ID. Revision owner,
winner/category, and ballot/category/nomination ownership require referential
constraints. Revisions retain source attribution and dates when known.

For example, Resident Evil Requiem's Narrative and Direction nominations share
one game revision. A performance nomination identifies Angela Sant'Albano and
can include the game in `associations`. Brad Pitt's 2026 nomination can retain
revision 1's image while a later show uses revision 2's updated image.

An illustrative identifier `tmdb/movie/42` is distinct from `tmdb/tv/42`.
An award's Wikidata item is not an identifier for the person receiving it.

An override such as `{"youtube_url": null}` hides the shared video. An association
contains a role, entity ID, pinned revision ID, and optional context.

## Trade-offs

Pinning directly on nominations avoids another profile table, but requires one
transactional context operation to maintain show-wide consistency. A global live
version pointer alone would unexpectedly change older shows. JSON relationships
are flexible but have application-validated references rather than database FKs.
Promote them to a relation only if actual queries/constraints justify it.

An approved snapshot is not a claim that every fact existed on the ceremony date.
Provider caches expire; approved knowledge does not. Selective updates preserve
unrelated newer shared knowledge and unrelated older-show choices.

## Transition

This is a small hobby application with two test shows. Check the real data,
back it up, rehearse a one-time import locally, and handle only observed
collisions. No dual-writing, legacy runtime compatibility layer or resumable
migration framework. Preserve saved details and any actual ballots. Old fetch
jobs, unsaved drafts/suggestions and disposable caches may be cleared after
backup/import. Production deployment is a separate action.

## Implementation and local runbook

`Catalog` and `Entities` are the write boundary, with a shared advisory
transaction lock. The old embedded structs remain only as presentation/form
models to preserve the HTML; they are not parallel writable JSON storage.
Selective editor saves merge by stable IDs and reject conflicting fields.
Database constraints enforce revision ownership and vote/winner membership.
A database trigger rejects updates/deletes of immutable revisions.

Provider identifiers are extracted from approved IGDB/TMDB subject metadata
and the subject Q-ID in Wikidata award facts (never the award Q-ID). Compatible
provider approvals can confirm a link to an existing identity. Name-only
matches require an explicit batch link. Unknown types without a reliable
typed identifier remain provisional. When separating a known work into a
different subject type, its old revision and overrides are retained as a
related identity rather than copied as facts about the new person.

Background searches are grouped by entity/provider. Suppression is filtered
per nomination, and each review previews show-wide impact. New durable
payloads use a versioned JSON envelope containing explicit snapshots and
candidates. They do not depend on Erlang struct serialization.

The ordinary nominee editor changes nomination overrides. Shared approvals
use the shared-details page or either enrichment review. Source metadata
retains retrieval dates; imported approval times are unknown, not invented.
Other shows can receive a chosen revision through explicit selection.

Before upgrading an existing database, stop the server/worker, run
`mix awards_voter.normalize --check`, and take a PostgreSQL custom-format
backup. Restore it to a separate local database and rehearse migrations,
`mix awards_voter.normalize --apply`, then `--verify`. Repeat against the
intended local database only after the rehearsal passes, then restart.
Verification compares saved values/order and ballot/winner IDs, not merely
row counts. Empty legacy fields may inherit approved matching entity details.
The importer is transactional and refuses to repeat over normalized shows.
Legacy JSON tables are retained for verification only.

For production, enable maintenance and scale the old application to zero before
taking the final backup: the old release cannot use the normalized schema.
Deploy under maintenance, then check the replica count: Gigalixir can restore
one replica during deployment, so scale it back to zero before importing.
Run migrations, the one-time import, and verification in a Repo-only process
using the production database over SSL. The import transaction has a bounded
120-second timeout rather than the default 15 seconds; ordinary catalog writes
retain their default timeout. Restore the previous replica count and disable
maintenance only after the new release is healthy and public/admin checks pass.
Ordinary rolling migrations are not safe for this transition.

The free-tier database can be too slow for row-by-row import. If the bounded
import times out and rolls back, normalize and verify a separate local restore
of the final maintenance backup instead. Bulk-copy the verified normalized
tables into empty production storage in one transaction under the catalog lock.
Keep foreign keys and revision immutability enabled: insert entities with null
current-revision pointers, insert revisions, then restore those pointers. Insert
categories with null winners, insert nominations, then restore winner pointers;
ballots precede votes. Do not copy disposable enrichment state or overwrite the
legacy snapshots. Rehearse the COPY and compare all normalized table contents
locally, then run `LegacyData.verify!()` against production before reopening.

Keep the backup securely outside the repository. Recovery means restoring
to a separate database and deliberately switching back; the destructive
normalization migration cannot be rolled back over later user edits.
