# User and Internal Flows

AwardsVoter lets people predict winners across award shows and compare their
ballots. This document describes the main flows at a high level. For the data
and process details, see [Data Models](DATA_MODELS.md) and
[Process Architecture](PROCESS_ARCHITECTURE.md).

## Overview

```mermaid
flowchart LR
    Admin[Admin] --> Setup[Import and manage show]
    Setup --> Show[(Show data)]
    Voter[Voter] --> Ballot[Create or reopen ballot]
    Show --> Ballot
    Ballot --> Predictions[Save predictions]
    Admin --> Winner[Record winners]
    Show --> Winner
    Predictions --> Results[Scoreboard, summary and comparison]
    Winner --> Results
    Show -.-> Backup[Optional S3 backup]
    Predictions -.-> Backup
```

Admin routes require shared server-configured HTTP Basic credentials; this is
not an individual user role. Firebase sign-in is used by the ballot form and
does not protect the admin routes.

## Admin: Set Up and Manage a Show

```mermaid
flowchart TD
    List[Open admin show list] --> Upload[Upload show JSON]
    Upload --> Validate[Decode and validate show]
    Validate -->|Valid| Save[Save show in ShowTable]
    Validate -->|Invalid or upload fails| Error[Show an error]
    Save --> Details[View show details]
    List --> Details
    Details --> Edit[Edit show, categories and contestants]
    Edit --> Submit[Submit show changes]
    Submit --> Save
    Details --> Winner[Select a category winner]
    Winner --> SaveWinner[Save show and broadcast update]
    Details --> Delete[Delete show]
```

1. The admin visits `/admin/shows` to list shows, upload JSON, or fetch
   supported Wikipedia nominations for review and category selection.
   Successful uploads create a show; failures return to the list with an error.
   The importer compares possible existing shows without modifying them.
2. On the show details page, the admin can open the editor, change show
   information and voting availability, and add, edit, or remove categories
   and contestants. Editor changes are persisted when the show is submitted.
3. As winners are known, the admin selects a contestant as a category winner.
   The show is saved and a `winner_updated` event is broadcast.
4. The admin can also archive a show. It disappears from normal queries;
   referenced categories, nominations and ballots remain stored.

Admins can tag a show with multiple subject areas and start **Find missing
details** for a show, category or nominee. Video Games and Music have automatic
presets; the other tags do not yet have presets. Category types are confirmed
before type-specific searches, and a nomination page must match the show and
family. Work, progress, candidates and drafts are persisted in PostgreSQL.
Searches continue without the page, resume after restart, and share a bounded
24-hour durable cache. Temporary failures are retried with provider cooldowns;
an interrupted request can run again. A saved Wikipedia link unblocks its
Wikidata work. Suggestions require explicit review and selected fields are
checked against concurrent changes. Linked nominations share one search per
entity/provider and one review lists the affected categories. Reviewed cards
are hidden by default and reviews open inline. Completed and cancelled jobs
can be discarded explicitly.

The advanced source-by-source review remains available. Its successful IGDB,
TMDB and Wikidata results use the temporary in-memory cache. Previously
approved details are immediately reused after confirmed identity linking.
Unlinked name-only matches and unapproved cached results remain suggestions.
Both advanced and background approvals update shared revisions for the show,
preserving nomination-specific overrides.

Use the shared-details page to batch-link appearances of the same subject,
compare revision values/source dates, approve common details, or explicitly
apply a revision to selected other shows. Existing shows do not silently
inherit newer images or achievements. Associations keep a performer's related
game separate from their own identity; JSON overrides distinguish inheritance
from an intentionally hidden field.

Sources: [AdminController](../lib/web/controllers/admin_controller.ex),
[AdminNominationImport](../lib/web/live/admin_nomination_import.ex),
[AdminEnrichmentJobs](../lib/web/live/admin_enrichment_jobs.ex),
[AdminShowEdit](../lib/web/live/edit_show/admin_show_edit.ex), and
[AdminShowDetails](../lib/web/live/view_show/admin_show_details.ex).

## Voter: Open and Submit a Ballot

```mermaid
flowchart TD
    Home[Open home page] --> Choose[Choose a voting-enabled show]
    Choose --> Credentials[Enter email, password and optional ballot name]
    Credentials --> Action[Choose to vote or view]
    Action --> Firebase[Firebase creates an account or signs in]
    Firebase -->|Success| Find[Find ballot by user ID and show]
    Firebase -->|Error| AuthError[Display sign-in error]
    Find -->|No ballot| Create[Create ballot]
    Find -->|Existing ballot| Reopen[Reopen ballot]
    Create --> Destination{Chosen action}
    Reopen --> Destination
    Destination -->|Vote| Edit[Choose or clear predictions by category]
    Destination -->|View| View[View ballot]
    Edit --> Submit{Within voting time?}
    Submit -->|Yes| Save[Save ballot and broadcast update]
    Submit -->|No| Closed[Show deadline message]
    Save --> View
    Closed --> View
```

- The home page lists published shows and links to their scoreboards. Published
  shows with voting disabled are read-only; unpublished shows are unavailable
  through public URLs. Admins can preview saved shows without saving votes.
- The ballot form uses Firebase email/password authentication in the browser.
  The resulting user ID and show ID are used to find an existing ballot; if
  none is found, the application creates one. An optional ballot name is used
  for display; a new ballot falls back to the email when it is blank.
- The voter can choose **Start Voting!** or **View My Ballot**. In the editor,
  selections can be changed or cleared before submitting the ballot.
- Submission checks the show air time, allowing a ten-minute buffer after the
  configured start. A `nil` air time imposes no deadline in this check. A
  successful submission saves the ballot and broadcasts `ballot_updated`.

The normal form reopens an existing voter/show ballot; this lookup is not a
database uniqueness constraint. Sources:
[BallotNew](../lib/web/live/new_ballot/ballot_new.ex),
[BallotEdit](../lib/web/live/edit_ballot/ballot_edit.ex), and
[browser hook](../assets/js/app.js).

## Voter: Follow Results and Compare

```mermaid
flowchart LR
    Winner[Admin saves a winner] --> Show[(Current show)]
    Ballot[Voter saves ballot] --> Ballots[(Ballots)]
    Show --> Scoreboard[Scoreboard]
    Ballots --> Scoreboard
    Show --> Summary[Ballot summary]
    Ballots --> Summary
    Scoreboard --> Compare[Compare two ballots]
    Show --> Compare
```

- The scoreboard displays ballot names, vote counts, correct counts, and
  percentages. Scores compare selected nomination IDs with the current
  show's recorded winners.
- The summary presents category-level ballot information. The scoreboard can
  link to ballot viewing or comparison once its ballot-view condition is met:
  no show air time is set, or the voting window has passed.
- While pages are connected, show-topic broadcasts tell the scoreboard and
  summary to reload changed show or ballot data. The comparison view reloads
  show data on winner updates. The scoreboard reloads its ordering on ballot
  updates; a winner update refreshes show data but does not explicitly re-sort
  the ballot list.

Sources: [Scoreboard](../lib/web/live/summaries/ballots_scoreboard.ex),
[BallotsSummary](../lib/web/live/summaries/ballots_summary.ex), and
[SummariesView](../lib/web/views/summaries_view.ex).

## Automated: PostgreSQL Startup

The application starts its PostgreSQL repository, then runs migrations in
production before accepting requests. Show and ballot operations use the
repository. The legacy DETS/S3 backup service is not started and does not
protect PostgreSQL; Gigalixir's free database has no automatic backups.

Sources: [Application](../lib/context/application.ex) and
[runtime configuration](../config/runtime.exs).
