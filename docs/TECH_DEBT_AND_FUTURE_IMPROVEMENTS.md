# Technical Debt and Future Improvements

This is a working roadmap, not a set of architectural decisions. It combines
the current code, the project's history, and possible directions for a small,
occasionally used awards-prediction app. Priorities and recommendations are
proposals to revisit, not commitments.

External pricing and provider limits below were checked on **December 3, 2026**;
verify them again before choosing a service. See
[Dependencies and Configuration](DEPENDENCIES_AND_CONFIG.md),
[Frontend Architecture](FRONTEND_ARCHITECTURE.md), and
[User and Internal Flows](USER_AND_INTERNAL_FLOWS.md) for the current system.

## Suggested Priorities

| Priority | Proposal | Why |
| --- | --- | --- |
| Now | Protect admin and ballot operations; secure production configuration | Current identity and access checks do not establish server-side authorization |
| Now | Investigate backup costs and restore reliability | Backup work runs even while the app is idle; there is a duplicate timer chain |
| Next | Improve and automate show setup for admins | This should precede visible polish because it removes the main manual workload |
| Next | Choose a persistent storage and hosting combination | History, availability, backups, and total idle cost depend on both |
| Next | Design a low-friction way to resume ballots | Preserve ownership without requiring everyone to remember another password |
| Later | Make incremental reliability and LiveView improvements | Reduce template friction and improve live behavior only after access, data, and recovery are stable |
| Later | Apply small, consistent UI polish | Preserve the existing character; this is not an early priority and does not justify a redesign |

These tracks can overlap. In particular, keep the current service recoverable
while evaluating a new host or database; do not delete existing data or backups
until migration and restoration have been tested.

## 1. Phoenix, LiveView, and Configuration

### What changed and what has not

The app's [dependencies](../mix.exs) now specify Phoenix 1.8 and LiveView
1.2, but much of its structure still uses older `Phoenix.View`, `.eex` and
`.leex` templates, `Routes` helpers, and webpack. Version upgrades do not
automatically migrate application patterns. This is not proof the existing
code is broken, nor a reason to rewrite working screens.

**Webpack versus esbuild:** yes, modern Phoenix-generated apps, including
LiveView apps, default to esbuild for JavaScript bundling. The
[Phoenix generator](https://phoenix.hexdocs.pm/Mix.Tasks.Phx.New.html) includes
both esbuild and LiveView by default, with separate opt-outs. This app still
uses webpack; either bundler can build the JavaScript LiveView needs. A
WebSocket is separate: it carries LiveView events and updates at runtime, and
switching bundlers does not replace it.

Potential incremental improvements:

- Convert one representative LiveView/template to HEEx and modern function
  components; check forms, events, navigation, flash messages, and tests before
  continuing. Use LiveComponents when their state/lifecycle is useful, not for
  every reusable piece of markup.
- Adopt verified routes (`~p`) and current Phoenix component/form conventions
  as touched code is migrated. Keep controller-rendered pages where they are
  a better fit than LiveView.
- Consider Phoenix's generated esbuild/Tailwind setup **only if** it simplifies
  the build. Firebase remains an npm dependency, so plan how it and the
  Phoenix JS packages are installed and bundled; this is not automatically a
  no-Node migration.
- Validate production proxy/TLS and LiveView origin configuration, and rotate
  any previously exposed endpoint secret as appropriate. Production reads its
  host, port, and endpoint secret from `config/runtime.exs`.
- Keep contexts: `Admin` and `Ballots` are useful business boundaries.
  Centralize duplicated voting-deadline rules there or in a focused domain
  module, and enforce them server-side. Contexts are an organizational tool,
  not a requirement for an umbrella application or a particular database.
- Add focused LiveView/HTTP tests around ballot submission, authorization,
  winner updates, and deadlines before changing framework conventions.

Phoenix's [project generator](https://phoenix.hexdocs.pm/Mix.Tasks.Phx.New.html)
documents its current defaults; its [deployment guide](https://hexdocs.pm/phoenix/deployment.html)
describes runtime configuration. Defaults are starting points, not mandates.

### Libraries

| Area | Today | Possible direction |
| --- | --- | --- |
| HTTP server | `plug_cowboy` | Phoenix's current generator defaults to Bandit, but Cowboy remains supported. Change only with a reason and deployment tests. |
| Outbound HTTP | Hackney, used with ExAws | [Req](https://req.hexdocs.pm/) with Finch is a useful option for new importer integrations; don't replace ExAws's existing transport without checking compatibility. |
| JSON | Jason | A common, working choice; no migration is needed simply to be modern. |
| Ecto and storage | Embedded schemas stored as JSON in PostgreSQL via Ecto | Assess relational constraints and long-term schema evolution. |
| PubSub | Phoenix.PubSub | Appropriate for current LiveView updates; no separate messaging service is needed for one node. |

Review dependencies for actual use, version compatibility, security updates,
and maintenance cost rather than chasing a new package in every category.

## 2. Low-Friction Identity and Ballot Access

The goal is to invite people, let them make predictions quickly, and allow them
to return to the same ballot without forcing them to remember another password.
An internal user record may still exist even if the experience is passwordless.

**Current limitation:** the browser signs into Firebase and sends a UID to
`BallotNew`, but the server does not verify a Firebase ID token in that flow.
Admin routes now use shared server-configured credentials rather than
individual admin roles. Ballot URLs and a client-supplied UID are not
sufficient proof of ownership. Enforce ballot read/edit permissions and voting
deadlines on the server before adding more identity options.

| Approach | Experience and benefits | Trade-offs |
| --- | --- | --- |
| Firebase email link | Reuse the current provider and let people return via email without a password. | Still need server-side token verification and authorization, account migration, email delivery, and quota review. Firebase's [limits](https://firebase.google.com/docs/auth/limits) currently list only **5 email-link sign-in emails/day** on Spark; link-generation limits are different from sending limits. |
| Supabase Auth magic link/OTP | Managed passwordless auth, with PostgreSQL available if wanted. | Another service and integration; its [default SMTP](https://supabase.com/docs/guides/auth/auth-smtp) sends only to authorized team addresses and is limited to 2 messages/hour. Invitees need custom SMTP and its associated costs/limits. |
| Phoenix-generated email login | [phx.gen.auth](https://phoenix.hexdocs.pm/Mix.Tasks.Phx.Gen.Auth.html) provides a maintained starting point for magic-link login and optional passwords. Avoids a dedicated auth provider. | Requires an Ecto-backed user/token store, an email delivery service, and ongoing responsibility for access control and operations. Adapt generated code to this app rather than hand-rolling authentication. |
| Guest ballot with a private resume link | Lowest friction: no email or password for initial play. | A link is a bearer credential: forwarding, browser history, logs, or loss can expose or lose access. Revocation/recovery, separate public read and private edit access, expiry, and multi-device behavior need explicit design. |
| Existing social account (e.g. Google) | No new app-specific password. | Some invitees may not have or want to use that provider; still requires verified server-side identity and account recovery policy. |

**Desired experience:** anyone with an event link can participate without an
invitation list. Before the deadline, visitors should see shows that the admin
has finished preparing and made ready for ballots. This is a desired workflow,
not a claim that the current app already implements an explicit publication
state. The expected audience is small—historically around ten people per show.

**Working direction:** allow guest play and make returning to a draft explicit:

1. After creating a ballot, retain a secure session on the same browser and
   offer a private resume link to bookmark or copy. A visitor can return to
   the **same ballot**, not necessarily start over. A new browser or cleared
   cookies needs that link or another recovery method.
2. Optionally offer email delivery/recovery without requiring email to begin.
   Check actual email quotas and deliverability for an event-time burst.
3. If both the browser session and private link are lost and no recovery method
   was set up, access cannot safely be recovered merely by guessing a display
   name; the person may need to start again. Decide whether an admin-assisted
   recovery process is appropriate.

The public event link is for discovering/joining a show, not editing everyone's
ballots. The resume link must be a separate secret with server-side ownership
checks; consider revocation and replacement if it leaks. Decide how long
editing access lasts, whether ballots are private until voting closes, and
whether one person can have multiple ballots.

If staying with Firebase initially, verify tokens on the server and bind the
verified identity to a session and ballot authorization. Preserve a safe way
to map existing Firebase UIDs to returning users when migrating providers.
For any link-based approach use HTTPS, high-entropy short-lived/single-use
login tokens where applicable, hashed stored tokens, rate limits, safe
redirects, and protections against accidental consumption by email scanners.
Don't put credentials in logs or treat an unguessable public ballot ID as an
authorization policy. Admin access needs separate authorization.

## 3. Storage, History, and Backup Cost

### What the current code tells us

- `ShowTable` and `BallotTable` persist embedded JSON models to PostgreSQL;
  nested categories, contestants, and votes remain embedded copies. Ecto
  migrations are enabled, but there is no cross-table referential integrity.
- The legacy, inactive [BackupServer](../lib/context/tables/backup_server.ex)
  sends an immediate upload message **and** schedules a timer in `init/1`;
  handling that immediate message schedules another timer. This creates two
  recurring timer chains, so each existing file can be uploaded roughly twice
  per nominal hour, even with no changes. Actual timing, upload operations,
  retries, and billable S3 requests can differ.
- Backup uploads read the live files without an explicit table-sync/snapshot
  coordination step in this code. Startup restoration uses a file-size
  heuristic; upload/download outcomes are logged. A successful upload is not
  by itself proof of a consistent, restorable backup.
- The source and commit-message history examined did not establish a Google
  Drive backup implementation. That does not prove it never existed elsewhere.

**First investigation:** use the AWS bill/Cost Explorer and S3 metrics to
identify actual charges by service, region, request type, storage, versions,
transfer, and time period. Don't assume the timer bug explains the whole bill.
Add a billing alert, reproduce timer behavior in a controlled test, and fix it
before estimating savings. Back up or export existing data and test a restore
before changing backup frequency or disabling it.

### Storage options

| Option | Benefits | Costs and constraints |
| --- | --- | --- |
| Keep DETS on a persistent volume | Smallest immediate change; removes reliance on ephemeral local files across ordinary restarts. | Still has whole-term/schema-evolution and query limitations; one writer/node and consistent backups/restores require care. A volume is not an off-host backup. |
| SQLite + Ecto | Strong candidate for a single-instance app: one database file, migrations, relational queries, and a Phoenix-supported adapter. Useful for archived shows and results. | Migration and export/import work; SQLite has one writer at a time. Use a persistent volume and SQLite-aware backups (especially with WAL); plan recovery from host loss. |
| PostgreSQL + Ecto | Mature migrations, constraints, concurrent access, backups, and easier multi-instance hosting. | More operational or managed-service cost; potentially unnecessary for this scale. A free database can have expiry, connection, pause, or backup limits. |

**Working direction:** PostgreSQL + Ecto is implemented for a fresh Gigalixir
database, with backups still to be decided. Evaluate whether the existing
DigitalOcean PostgreSQL cluster has sufficient capacity for a future move.
SQLite with `ecto_sqlite3` remains an alternative for a single persistent host.
A
historical [unmerged upgrade plan](https://github.com/akosasante/AwardsVoter-Ex/blob/224e938/UPGRADE_PLAN.md)
also proposed SQLite for similar reasons; treat it as a proposal, not a
verified migration report. Test importing actual existing DETS data—including
older struct/module versions—before making claims about what can be recovered.
Maintain a rollback copy, compare counts and sample ballots, and test a restore.

### Potential relational improvements

Keep the current JSONB model for now. If stronger integrity or reporting becomes
important, consider moving show and ballot fields into columns while retaining
nested JSON, adding a show foreign key and evaluating voter/show uniqueness.
First check for orphaned ballots and duplicate voter/show pairs before adding
constraints; the current application permits both.

A larger redesign could put categories, contestants, and votes in separate
tables. This would support targeted queries and relational constraints, but
requires changes to persistence and application flows, plus a migration of
existing data. Decide whether votes should preserve historical snapshots or
reference current category and contestant details. Separate rows would also
consume Gigalixir's free 10,000-row limit faster. Follow the deployment
compatibility guidance in [README.md](../README.md#database-migration-compatibility)
and verify a backup and restore before migrating existing records.

For ongoing history, the preference is to keep all shows and ballots if
practical; archiving or deleting records older than two years is an acceptable
fallback, not a decided automatic deletion policy. Retain shows, categories,
nominees, recorded winners, ballots and vote timestamps; consider source
identifiers, source URLs and winner-update provenance. Decide what older
records should remain accessible, whether archiving or deletion applies to
each kind of data, and how participant identifiers, emails, and backups are
handled. Avoid unnecessarily retaining private data. Persistent history must
not accidentally expose predictions before the voting window closes.

For SQLite, prefer its backup API/CLI or another SQLite-aware approach over
copying only a live `.db` file while WAL is active. Consider encrypted,
versioned off-host snapshots and periodic restore drills. [Litestream](https://litestream.io/how-it-works/)
is an option for WAL-aware replication, but has its own storage and request
costs and complexity; it is not automatically free. Google Drive is a possible
secondary export destination, not a substitute for a tested backup strategy:
account ownership, credentials, quotas, retention, recovery, and privacy still
need review.

## 4. Hosting for Occasional Events

Compare **total** monthly cost: compute while idle and during an event,
database/volume, snapshots, object requests, bandwidth, email delivery, and
the operational work of keeping it recoverable. A sleeping web process is not
automatically a free persistent database.

| Option | Fit | Important caveats |
| --- | --- | --- |
| Existing DigitalOcean box | Existing Elixir apps already share a PostgreSQL cluster here; this app could potentially use it as well. | Assess app and database memory, connections, CPU, disk, peak event load, isolation, and off-host backups. Resource contention or host failure can affect other projects. |
| Gigalixir | Familiar Elixir hosting and WebSocket support; [free app and PostgreSQL tiers](https://docs.gigalixir.com/tiers-pricing) are listed. | [Free database](https://docs.gigalixir.com/database/free-tier) is limited to 10,000 rows, 2 connections, and no backups; idle connections terminate after 5 minutes. Gigalixir says it is not suitable for production and [may destroy databases attached to apps inactive for an extended period](https://docs.gigalixir.com/database). |
| Railway | A repo-connected PaaS with [automatic Elixir/Phoenix detection](https://railway.com/guides/phoenix), persistent volumes and one-click PostgreSQL. | The [free plan](https://docs.railway.com/pricing/free-plan) includes $5 of usage monthly and limited resources; services sleep or stop when idle/credits run out. Volumes and databases need pricing and recovery checks. |
| Northflank | Managed containers and PostgreSQL, with an explicit [Phoenix deployment guide](https://northflank.com/guides/deploy-phoenix-elixir-application-ci-cd-docker). | Persistent storage, compute and database are priced separately. Its sandbox offers limited free resources but is not intended for production. |
| Fly.io | Machines and volumes can fit a single-instance app with occasional traffic. | [Free plan](https://docs.fly.io/about/free-plan) currently offers a recurring $5 allowance with a card, but exceeding it switches the organization to pay-as-you-go and bills the **whole month** at standard rates. [Stopped machines and volumes can still incur charges](https://docs.fly.io/about/billing); alerts are not hard caps. |
| Render | Simple deployment and a free web-service option. | [Free services](https://render.com/docs/free) sleep, lose local files, cannot attach disks, and free Postgres expires after 30 days. Unsuitable for preserving local DETS/SQLite history without external storage. |
| Netlify | Useful for static sites and JavaScript-oriented workloads. | Its [server offering](https://docs.netlify.com/build/server/) is Node.js-oriented; this Phoenix/BEAM application needs a separate compatible backend host. It is not a drop-in replacement for the app. |
| DigitalOcean App Platform / managed database | Useful if already operating in DigitalOcean: container hosting, managed PostgreSQL and existing account administration. | The App Platform free tier covers static sites only; web components start at a paid monthly instance. |
| Clever Cloud | Native Elixir runtime support and managed data products. | Pricing is per active application/database instance and should be tested against idle-month and event-month use. |
| Hetzner VPS + Docker/Kamal or Elixir release | Low, predictable VPS cost with a persistent disk and substantial included traffic; Kamal can make Docker deploys repeatable. | Requires OS patching, TLS, firewall, monitoring, volume layout and tested backups. No managed database if PostgreSQL is also on the VPS. |
| Oracle Cloud Always Free / separate VPS | Possible no-cost compute for a small single-node app and block volume. | Availability is capacity- and region-dependent, provider account rules can be strict, and a "free" VM still needs domain, maintenance, monitoring and off-instance backups. |
| Elixir-native European hosts such as [velixir](https://velixir.net/languages/elixir) or [sota](https://sota.io/) | Managed Elixir/Phoenix builds, PostgreSQL and WebSocket-friendly hosting with an explicit European focus. | Smaller/provider-specific ecosystems and changing credit/plan terms; verify reliability, backups, support, regions and actual monthly total. |

**Working direction:** investigate Gigalixir's free app and PostgreSQL first.
Its inactivity-related database destruction and lack of backups are especially
important for a seasonal app: do not rely on that tier as the sole copy of
historical data. Verify current eligibility, inactivity terms, and total cost;
test an independent backup and restore, and ensure the database connection pool
and migrations fit within the two-connection limit. If this cannot reliably
preserve data or the free tier is unavailable, evaluate the existing
DigitalOcean host and PostgreSQL cluster. Measure baseline and event-time
resource use, set sensible app/database limits and alerts, and test backups
before adding load. Compare event-month and idle-month costs rather than
assuming either option is free.

The [community Elixir hosting discussion](https://www.reddit.com/r/elixir/comments/1h9dp54/cloud_for_elixir_phoenix/)
is useful for discovering options, but individual recommendations should be
checked against current official pricing and terms. Gigalixir, Fly, Railway,
Render, Northflank and Clever Cloud are managed candidates; an existing
DigitalOcean server, a Hetzner VPS, or Oracle Always Free are self-managed
alternatives. They have different operating and persistence requirements.

## 5. Design and Interaction Polish

Preserve the existing warm yellow/charcoal palette, typography, and recognizable
layout. Aim for a more consistent version of this app, not a generic redesign.
Visible design work should remain small and secondary to admin usability,
data-source setup, and reliability improvements. There is no need to polish
every screen before the underlying workflow is easier to operate.

- Establish a small set of reusable colors, spacing, button/form states,
  cards, and typography in Tailwind/config and shared components.
- Improve mobile category navigation, readable tables, keyboard/focus states,
  contrast, form errors, and clear saving/connection feedback.
- Consider restrained transitions for selection, saving, or updated results;
  respect `prefers-reduced-motion` and avoid animation that obscures a result.
- Review the ballot editor's media modals and external links for usability and
  accessibility. Validate the design with real mobile and keyboard use.

No separate design system, SPA, or wholesale CSS rewrite is required. Preserve
the current visual character and verify changes against existing screens.

## 6. More Useful LiveView and PubSub Features

LiveView already powers editing and show-specific live scoreboard/summary
updates. Potential additions should support the watch party, not add real-time
machinery for its own sake:

- Re-sort the scoreboard when winners change; show a subtle, accessible result
  update and connection/reconnect state.
- Show ballot save status and a clear deadline; consider draft recovery with
  explicit ownership and conflict handling.
- Offer an admin preview of a pending winner announcement and propagate
  confirmed corrections to open views.
- Consider a live participation count only if it is useful and can be shown
  without exposing private information.

Phoenix PubSub is enough for these server-rendered LiveViews on one node. A
custom `/socket`/Channel would make sense for a genuinely separate custom
client or protocol, not merely to make a LiveView page live. Multi-node
deployment would additionally require a shared data store and a deliberate
PubSub/distribution strategy.

## 7. Reduce Admin and Show-Data Toil

Prefer an **import, review, confirm** workflow over fully automatic publication:

1. Choose a show/year and fetch nominations from a licensed/authorized source
   where available, or import structured JSON/CSV as a fallback.
2. Normalize categories and nominees into a draft with source IDs and URLs;
   flag missing/ambiguous matches, duplicates, and unsupported fields.
3. Allow the admin to review/edit names, descriptions, images, and optional
   YouTube/Spotify links, then publish the show. Offer duplication of a prior
   show to retain useful recurring metadata.
4. During a show, optionally fetch candidate winners at a configurable
   interval or on demand. Show provenance and last-fetch time; an admin
   confirms each winner or correction before it changes scores.

### Candidate sources to investigate

| Source | What it could contribute | Caveats |
| --- | --- | --- |
| [Wikipedia awards pages](https://en.wikipedia.org/wiki/98th_Academy_Awards) | A page per ceremony often has categories, nominees and winners in tables; a practical place to revisit the earlier Wikipedia-to-JSON script. The [MediaWiki API](https://www.mediawiki.org/wiki/API:Parsing_wikitext) can return rendered page content to parse. | Table structure and formatting vary by show/year and can change. Wikipedia text and images have separate licenses and attribution requirements; verify before reuse. Entries and live results may be incomplete or delayed. |
| [Wikidata](https://www.wikidata.org/wiki/Property:P1411) | Structured entities and identifiers, with nomination and award statements that might help match films, people and awards. | Statements and year qualifiers may be missing or modeled inconsistently; test completeness against actual ceremonies before relying on a query. It is not guaranteed to provide timely winners. |
| Official awards sources | The [Academy Awards database](https://awardsdatabase.oscars.org/) lists historical nominees and winners; the Recording Academy publishes [Grammy nominees and winners](https://www.grammy.com/news/2026-grammys-nominations-full-winners-nominees-list/). Good reference points for admin verification. | Coverage, format and automation permissions vary. A public web page is not necessarily a licensed API; review terms and access rules before scraping or republishing. |
| Billboard | The site publishes news and weekly chart data that can enrich music awards with tracks or artists. | No first-party public search or nominations API was found in the official developer documentation. A page or chart client is a scraper-style integration unless Billboard provides written API access. |
| Gold Derby | Gold Derby's published pages show predictions and, for some awards, predicted nominees and winners. | No first-party public API or documented award-data export was found. Predictions are not authoritative nominations or results, and automated collection may be prohibited by site terms. Treat any page observation as advisory and verify against an official award source. |
| [TMDB](https://developer.themoviedb.org/docs/faq) | Enrich matched films/TV with metadata, credits and [video candidates](https://developer.themoviedb.org/reference/movie-videos), including some YouTube trailers. | Not a substitute for an awards nomination source; matching and video selection need review. Non-commercial API use requires attribution; verify terms and whether images/trailers are usable. |
| [MusicBrainz](https://musicbrainz.org/doc/MusicBrainz_API) | Match nominated music to recordings, releases and artists for metadata enrichment. | Not a guaranteed complete list of Grammy nominations or media links. Observe its User-Agent and one-request-per-second rules. |
| [YouTube Data API](https://developers.google.com/youtube/v3/docs/search/list) / [Spotify search](https://developer.spotify.com/documentation/web-api/reference/search) | Suggest media links after matching a nominee; an admin picks the correct result. | Search results are not authoritative; videos can disappear or be unavailable. Check usage and embedding terms. YouTube search has a daily quota, and Spotify's [developer access restrictions](https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security) can affect eligibility and users. |
| Open-source reference clients | [`guoguo12/billboard-charts`](https://github.com/guoguo12/billboard-charts) downloads public Billboard chart data, [`Kometa-Team/IMDb-Awards`](https://github.com/Kometa-Team/IMDb-Awards) maps IMDb award event IDs, and [`mattgrosso/film-awards-api`](https://github.com/mattgrosso/film-awards-api) provides a historical Academy Awards dataset. | These are useful for understanding formats or validating matches, not proof of an official API or permission to reuse source content. Check each license and upstream terms, keep source provenance, and avoid copying without a review of maintenance and legal constraints. |

**First experiment:** pick one upcoming show and one completed ceremony, compare
their official lists with Wikipedia/Wikidata, and build a small draft importer
for the source that actually has usable coverage. Count missing categories,
incorrect matches, and required manual edits; keep JSON/CSV import and manual
entry as fallbacks. For a film show, try TMDB trailer suggestions separately;
for a music show, try MusicBrainz and search links. Investigate Billboard chart
library or site data only as enrichment for already-matched music nominees,
and do not treat Gold Derby rankings or predictions as official nominations.
Record source and retrieval time, and require admin confirmation before
publication or winner updates.
Review terms, attribution, and image permissions before shipping. Respect
rate limits, identifying User-Agent requirements, retries and caching
([Wikimedia API guidance](https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits)).
Avoid continuous polling between events and make external API errors visible.

## Open Decisions

- Should ballot predictions be visible before the deadline, and should one
  person be able to submit multiple ballots?
- How should lost guest resume links be recovered, and should optional email
  be offered? What editing-access lifetime is appropriate?
- If retaining everything becomes impractical, should records over two years
  old be archived or deleted, and which records does that include?
- Can Gigalixir's free tier meet the backup and inactivity requirements? If
  not, can the existing DigitalOcean box handle the extra load safely?
- Which award shows and data sources are worth supporting first?
- How much small UI polish is useful after admin usability, reliability, and
  show-data import have improved?
