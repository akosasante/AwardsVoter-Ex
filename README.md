# AwardsVoter

Install the Erlang, Elixir, and Node.js versions in `.tool-versions` (for example with
`asdf install`), then start the Phoenix server:

  * Install dependencies with `mix deps.get`
  * Install Node.js dependencies with `npm install` inside the `assets` directory
  * Start PostgreSQL with `docker compose up -d` (or `podman compose up -d`),
    then run `mix ecto.create` and `mix ecto.migrate`
  * Generate a development certificate with `mix phx.gen.cert`
  * Start Phoenix endpoint with `mix phx.server`

Development defaults to PostgreSQL at `localhost:5432` with user/password
`postgres` and database `awards_voter_dev`. Override these with `PGHOST`,
`PGPORT`, `PGUSER`, `PGPASSWORD`, and `PGDATABASE`.
The Compose service persists data in a named volume and listens only on
localhost. If port 5432 is occupied, start it with
`POSTGRES_PORT=5433 docker compose up -d` and set `PGPORT=5433` for Mix
commands. Wait for the database to be healthy with `docker compose ps`.
Stop it with `docker compose stop`; stopping it preserves the data.

The existing development endpoint uses HTTPS on port 4001. Visit
[`localhost:4001`](https://localhost:4001) from your browser.

Admin pages require a shared username and password. Set `ADMIN_USERNAME` and
`ADMIN_PASSWORD` in the server environment before starting the application.
Use a unique, strong password and HTTPS; HTTP Basic authentication sends
credentials with each request and must not be used over plaintext connections.
Apply login rate limiting at the reverse proxy; this is a shared credential,
not per-admin accounts or an audit trail.
If either variable is missing or empty, admin access is disabled. Change the
credentials and restart the application to revoke existing admin sessions.
These credentials protect admin routes only; they do not establish ballot
ownership or authorization.

For local development, you can put environment variables in a root `.env`
file (one shell-compatible `NAME=value` assignment per line). The file is
git-ignored but is not loaded automatically. Before starting the server in
the same shell, load a `.env` file you trust:

```sh
set -a
. ./.env
set +a
mix phx.server
```

Sourcing a file executes shell code, so only use one you trust. Restart the
server after changing its environment. Do not commit or share secrets.

On `/admin/shows`, choose **Fetch nominations** to review Wikipedia data for
The Game Awards 2026 or the 69th Grammy Awards. Check nominees against the
linked official source, select the desired categories, and enter an optional
air time in your browser's time zone. Air times are stored in UTC and displayed
in each viewer's browser time zone. JavaScript is required to edit air times;
without it, displayed times remain labeled UTC. Existing stored timestamps are
treated as UTC, so deadlines formerly interpreted as Toronto time may change.
Suggestions are based on selected main categories and names used
in earlier shows; they do not indicate televised categories. Pending categories
cannot be selected. A new show starts with voting disabled; leaving its air
time blank means voting has no automatic deadline. Possible existing shows are
available for read-only comparison and are never overwritten by the importer.
The existing JSON upload remains available.

To suggest trailers for an existing movie or game show, set `YOUTUBE_API_KEY`
in the server environment and select **Movie trailers (YouTube)** or **Game
trailers (YouTube)** in the advanced source-by-source fetch. This mode does not require a
Wikipedia importer. Choose a show, category, or nominee, and review each
candidate before saving; existing YouTube URLs are preserved unless replaced.
Each fetch makes at most ten new searches, caches successful responses in
server memory for up to 24 hours, and stops on a YouTube error. To continue
after the limit, fetch again or use a smaller scope; fetching again discards
the current review. Google imposes its own daily quota. Set the key as a
Gigalixir environment variable for production; do not commit or share it.
Videos saved for an exact matching nominee name in another category of the
same show are offered for review without searching again, even after a restart.
Select the option to also search YouTube when you want other candidates;
cached search results may be reused. Approving a video updates shared details
for linked nominations in the show, preserving overrides. Ballots and admin preview show a **Watch
video** button on mobile and desktop.

On a show's admin page, search and expand categories to see nominees and winner
controls. **Preview ballot** opens the saved show in an admin-only ballot:
selections and the preview summary are temporary and never counted or saved.
Ballot cards group each nominee's media and achievements below the voting
button. Image credits and achievements can be expanded; media players and
Wikipedia open in a modal with an external link when available.

Publication and voting are separate settings in **Edit Show**. New shows start
unpublished. Published shows appear on the home page; when voting is disabled,
their existing ballots and scoreboards remain readable but votes cannot be
created or changed. Unpublished shows are not available through public links.
Existing shows retain their previous home-page visibility after the publication
migration. Description and attribution URLs are clickable. In **Edit Show**, select a category and nominee
to edit; apply each form's changes, then use **Save show** to persist them.
Switching sections or leaving with unapplied changes prompts for confirmation.
Show subject tags (TV, Film, Video Games, Books, and Music) can be selected in
the show editor. Multiple tags are allowed; known award families have suggested
tags, which an admin must confirm. Video Games and Music have automatic
presets. TV, Film, and Books are available tags but do not yet have automatic
presets.

Use **Find missing details** on a show, category, or nominee to start a
background fetch. The button says **Preparing searches…** while the job is
being created; its progress appears once preparation finishes. If startup
fails, reload to check for an active fetch before retrying. Confirm the type of
nominees in each category; **Other / mixed** skips type-specific searches and
shows a warning. The Video Games preset can
suggest game covers and ratings from IGDB and trailers from YouTube. The Music
preset can suggest Apple Music links and players. Both can suggest Wikipedia
links when the show name and family uniquely match a supported nomination
page, and Wikidata awards once an English Wikipedia link has been saved.
Other details, including music artwork, need manual sources. Missing
credentials and unsupported sources are shown in the job.

Progress and suggestions are stored in PostgreSQL, so you can leave the page,
reconnect, and review results as they arrive. Jobs resume after a server
restart; an in-flight request whose response was not checkpointed can be
repeated. The page shows pending, waiting, failed, skipped, reused and
reviewable work; pause, resume, cancel, or retry failures as needed. Saving an
approved Wikipedia link unblocks its Wikidata search. New suggestions require
explicit approval; concurrent edits to selected fields
are rejected rather than overwritten. Prior jobs and review drafts remain
available until explicitly discarded.
Reviews open inline within their search card without leaving the page.
Reviewed searches are hidden by default; enable **Show reviewed searches** to
see them with a **Reviewed** badge.
Successful searches without applicable suggestions say **No new details found —
no action needed**. They do not offer review/approval controls or count as
awaiting review; there is nothing to save or dismiss manually.

The background worker runs one request unit at a time across app instances,
paces work and retries temporary failures with bounded backoff and provider
cooldowns. Successful search responses, including no matches, are cached in
PostgreSQL for up to 24 hours, bounded to 1,000 entries; failures are not
cached. Linked nominations share one eligible search per entity/provider and
one approval updates them throughout the show. Approved entity details are
reused immediately after confirmed linking; cached unapproved search results
remain candidates, not verified identities.

Use **Shared nominee details** on a show's details page to link repeated
appearances to one person or work. Names alone do not automatically link;
compatible approved IGDB/TMDB identifiers can. A performance nominee should
identify the person, with the game recorded separately in associations.
Every nomination pins an immutable detail revision. Older shows keep their
image/facts until you explicitly apply another revision; selected other shows
can also be updated from the shared-details page. Nomination overrides are
JSON: an absent key inherits, while `null` intentionally hides the shared
field. Ordinary nominee-editor edits remain nomination-specific overrides.

### One-time relational storage transition

For an existing pre-normalization database, stop the server/worker and make a
PostgreSQL backup **before** running migrations. Rehearse on a restored copy:

```sh
mix awards_voter.normalize --check
# Back up the database, then:
mix ecto.migrate
mix awards_voter.normalize --apply
mix awards_voter.normalize --verify
```

The importer preserves saved details, category/nomination ordering, IDs,
winners and ballots/votes, and refuses a repeat import. Legacy JSON tables
remain for verification, but runtime reads/writes use only relational storage.
Old fetch jobs, drafts and disposable caches are discarded by the migration.
Restore the backup to a separate database for recovery; do not roll this
migration back over newly saved data. See the
[design decision](docs/adr/0001-shared-entities-and-nominations.md).

The **advanced source-by-source fetching** link retains the original manual
workflow. Pick a supported ceremony and scope, then
review Wikipedia links and Apple Music candidates before saving. Existing
values are kept unless a replacement is selected. For songs without an artist
in the nominee name, or when that search has no results, the app can search
using an unambiguous performer in Wikipedia's songwriter credits. Review the
results before selecting them.
For artist-focused Grammy categories, the review can suggest an Apple Music
artist page. For producer and songwriter-of-the-year nominees, it searches the
first usable credited song or album as an example; verify the result before
selecting it.

The advanced workflow limits new Apple searches to ten per fetch or retry and paces them;
successful results, including empty results, are cached in server memory for
up to 24 hours. The cache is shared across reviews, bounded to 1,000 entries,
and cleared on restart; errors and throttling are never cached. The review
shows cache hits and new searches for the latest fetch or retry.
Wikipedia is fetched and parsed again on each details fetch. Use
**Retry skipped Apple searches** to continue within the same review without
repeating completed searches. Apple may separately throttle requests. When it
provides a Retry-After header, the review shows and observes that delay for
retries in that review.
Searches require no API key. Selected song and album links are shown to voters
through Songlink; artist pages link directly to Apple Music. Retry progress
shows each Apple request as it starts and finishes. Keep the page open while
fetching or retrying; leaving discards the in-progress work.

The listening link and music player are separate review choices. Choose an
Apple song or album as a player, or enter an Apple song or album URL or a
Spotify track, album, playlist, or embed URL in the nominee editor. Existing Spotify
players remain available until explicitly changed. Artist pages cannot be
used as players. Apple Music may offer a preview to listeners who aren't
subscribed; playback availability depends on the provider.

To reuse a category description, assign the same award-show family to the
current and earlier shows in **Edit Show**, apply the details, and save each
show. Only exact category names are matched; conflicting earlier descriptions
are offered as alternatives. A review must be fetched again if the show
changes before saving. AI-generated descriptions are not fetched by this workflow.

The advanced fetch also offers Wikidata award and nomination suggestions for
nominees with saved English Wikipedia links. Film and TV statistics require a
TMDB API read access token in `TMDB_ACCESS_TOKEN`; TMDB access is subject to
its terms and non-commercial restrictions. Searches return up to three
candidates per nominee. TMDB movie and TV candidates may include a poster,
reviewed separately from the facts. Verify the identity and select each fact
or image explicitly. No poster is selected by default.
Up to ten new nominee lookups are made per fetch. Successful IGDB, TMDB and
Wikidata results are cached in server memory for up to 24 hours; the bounded
cache is shared with music and trailer searches and is cleared on restart.
Previously approved sourced images and achievements for the same nominee name
in another category of the same show are also offered for review without a
new lookup. Wikipedia-derived suggestions require the same saved article URL;
TMDB movie and TV results are kept separate. Explicit approval is still
required for each category, and manually entered images and achievements are
not copied. Choose **Fetch fresh suggestions** to bypass cached and saved
results for the provider lookup. Errors are not cached across fetches.
TMDB film budget and revenue
figures do not specify currency or region in these API fields. Existing manual
achievements are preserved. To refresh a saved fact, remove it in the nominee
editor and approve a newly fetched suggestion.

If a film candidate has no TMDB revenue, or TMDB is unavailable, the app also
checks the nominee's saved English Wikipedia article for a box-office figure.
Review the article identity and citations before approving it. Published
Wikipedia text links to the retrieved revision and its CC BY-SA 4.0 license.
If neither source has a usable figure, check sources manually. Metacritic is
not fetched automatically; a nominee's Metacritic URL can be entered in
**Edit Show** and is shown as a link. Automated Metacritic access and
box-office coverage have not been verified.

For **Game ratings (IGDB)**, register a confidential Twitch developer
application and set `IGDB_CLIENT_ID` and `IGDB_CLIENT_SECRET` in the server
environment. Never commit or share the secret. IGDB permits non-commercial use
and its [FAQ](https://api-docs.igdb.com/#business-related-faq) permits storing
and serving its data. Searches return up to five candidates with release dates
and platforms where available. IGDB user and critic ratings are separate;
critic ratings are not Metacritic scores. The app obtains and revokes an app
access token for each search and does not access visitors' Twitch accounts.
If a full nominee name finds no games, one additional search omits trailing
studio/publisher credits separated by a spaced dash. For performance entries
in the form "Actor as Character – Game", it searches the game instead.
Fallback results are labeled and still require individual approval; saved
nominee names are not changed. IGDB candidates may include a game cover,
reviewed separately and not selected by default.
IGDB requests are serialized across app instances sharing this database and
paced below the provider's four-requests-per-second limit. Other applications
sharing the same credentials are not coordinated; quota errors are shown.

The importer links to Wikipedia and records attribution and retrieval time in
the show description. Wikipedia's layout or nominations may change, so the
importer fails rather than accepting unexpected category or nominee counts or
an unexpected format.
The Golden Globes, Oscars, and Tony Awards do not yet have importers.

Run `mix hex.audit`, `mix compile --warnings-as-errors`, `mix credo`,
`mix sobelow --router lib/web/router.ex --private --skip --exit high`,
`mix dialyzer`, and `mix test` to check the project. Sobelow findings are
reported in the CI logs; high-confidence findings fail the check.
Before running tests, create and migrate the separate test database with
`MIX_ENV=test mix ecto.create` and `MIX_ENV=test mix ecto.migrate`.
The test database uses the same server but is separate from development.
Avoid setting `PGDATABASE` to your development database when running tests.

## Gigalixir deployment

The configured Gigalixir buildpacks build the assets and an Elixir release.
Link an existing app with `gigalixir git:remote APP_NAME`. Provision its free
PostgreSQL database with `gigalixir pg:create --free`; Gigalixir sets
`DATABASE_URL` and `POOL_SIZE`. Provisioning can restart the running app.
Set `PHX_HOST` to
its primary public hostname with `gigalixir config:set PHX_HOST=HOST`. To
allow WebSockets on the default Gigalixir hostname too, set
`PHX_ADDITIONAL_ORIGIN=https://APP_NAME.gigalixirapp.com`. Deploy a committed
branch with `git push gigalixir main`. Gigalixir supplies
`SECRET_KEY_BASE` and `PORT`. Migrations run before the endpoint starts;
if a migration fails, inspect `gigalixir logs` and fix it before retrying.
Check `gigalixir ps`, `gigalixir logs`, and the HTTPS endpoint after deployment.

### Database migration compatibility

Gigalixir keeps the old release serving while the new release runs migrations.
Migrations must therefore be compatible with both releases. For breaking
changes, use separate deployments:

1. **Expand:** add the new schema without removing the old structure.
2. **Transition:** deploy code that handles both structures and migrate data.
3. **Contract:** in a later deployment, remove the old structure only after
   no running release needs it.

Rolling back an application release does not automatically undo database
migrations. Keep the schema compatible with any release you may need to
roll back to.

This is a fresh database; existing DETS files and S3 objects are not imported
or deleted. Preserve any needed data before restarting the old app. Gigalixir's
free database has no automatic backups, is limited to 10,000 rows and two
connections, and may be destroyed after an unspecified period of app inactivity.
Gigalixir does not state a notice period in its database documentation; ask
support for details. See [free database limitations](https://docs.gigalixir.com/database/free-tier).

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix
