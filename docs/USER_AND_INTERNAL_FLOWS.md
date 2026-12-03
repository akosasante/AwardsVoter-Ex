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

Here, **admin** describes someone using the show-management interface, not an
enforced application role. The current `/admin` routes use the browser pipeline
without an admin authentication or authorization plug. Firebase sign-in is
used by the ballot form; it should not be assumed to protect the admin routes.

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

1. The admin visits `/admin/shows` to list shows or upload a JSON show.
   Successful uploads create a show; failures return to the list with an error.
2. On the show details page, the admin can open the editor, change show
   information and voting availability, and add, edit, or remove categories
   and contestants. Editor changes are persisted when the show is submitted.
3. As winners are known, the admin selects a contestant as a category winner.
   The show is saved and a `winner_updated` event is broadcast.
4. The admin can also delete a show. The delete operation removes the show
   record; it does not delete associated ballot records.

Sources: [AdminController](../lib/web/controllers/admin_controller.ex),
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

- The home page lists shows whose `voting_enabled?` flag is true. It also
  links to each show's scoreboard.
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
  percentages. Scores compare selected contestant names with the current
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

## Automated: DETS Recovery and S3 Backup

```mermaid
flowchart TD
    Start[Application starts] --> Enabled{Backups enabled?}
    Enabled -->|No| Local[Open local show and ballot DETS files]
    Enabled -->|Yes| Check[For each table, check local file size]
    Check -->|Missing or small| Download[Attempt S3 download]
    Check -->|Present and above threshold| Open[Open local DETS files]
    Download --> Open
    Open --> Server[Start backup server]
    Server -->|Immediate message| Upload[Attempt upload of existing DETS files]
    Server -->|Schedule at startup| Timer[Timer message after one hour]
    Upload -->|Schedule after each upload| Timer
    Timer --> Upload
```

When `run_backups` is enabled, each table checks its local file at startup and
attempts a download if it is missing or below the configured size threshold.
The backup server then attempts an initial upload and schedules subsequent
uploads with a one-hour interval. Currently, startup and the initial upload
each schedule a timer, creating two recurring timer chains. Download and
upload results are logged; the flow is an attempted backup, not a guarantee
of successful recovery.

Backups are disabled in development and test configuration. The shared
configuration enables them by default, including in production unless
overridden. The service uses environment-specific S3 prefixes and the local
show and ballot DETS files.

Sources: [Application](../lib/context/application.ex),
[BackupServer](../lib/context/tables/backup_server.ex), and
[configuration](../config/config.exs).
