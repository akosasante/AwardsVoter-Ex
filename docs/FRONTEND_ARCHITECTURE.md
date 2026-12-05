# Frontend Architecture

## Overview

AwardsVoter uses **server-rendered Phoenix HTML and Phoenix LiveView**, not a
standalone JavaScript single-page application (SPA). Controllers serve ordinary
HTML pages; LiveViews provide interactive pages and live updates over a
WebSocket. Some LiveView navigation and URL patches avoid full page reloads,
but page rendering and most application state remain on the server.

```mermaid
flowchart LR
    Browser[Browser] -->|HTTP request| Endpoint[Phoenix endpoint and router]
    Endpoint -->|controller route| Controller[Controller and Phoenix view]
    Endpoint -->|LiveView route| LiveView[LiveView]
    Controller --> HTML[Server-rendered HTML]
    LiveView --> HTML
    HTML --> Browser
    Browser <-->|LiveView WebSocket| LiveView
    LiveView --> Context[Admin and Ballots contexts]
    Context --> Tables[(PostgreSQL)]
    PubSub[Phoenix PubSub] -->|show events| LiveView
    Browser <-->|email and password| Firebase[Firebase Authentication]
```

The browser runs a small JavaScript bundle for LiveView connectivity, Firebase
authentication, and a few UI behaviors. It does not own a client-side router
or a separate frontend domain model.

## Routing and Rendering

The [Phoenix router](../lib/web/router.ex) uses a browser pipeline with HTML
acceptance, sessions, LiveView flash, a root layout, CSRF protection, and secure
browser headers. Its routes are a mixture of:

- **Controller routes** (`get`, `post`, `delete`): a controller processes the
  request and renders HTML or redirects. For example, `/` renders the home
  page, `/ballots/:id` renders a ballot, and `/admin/shows` lists shows.
- **LiveView routes** (`live`): Phoenix renders the initial page and then
  connects the browser to a server-side LiveView. The ballot editor and
  scoreboard are examples.
- **An embedded LiveView**: `/admin/shows/:id` is a controller route, but the
  controller uses `live_render` to embed `AdminShowDetails` in its response.

The router defines an API pipeline, but does not currently mount API routes.
LiveDashboard is routed only in development and test.

### Views and pages

| Page or flow | Route | Handler |
| --- | --- | --- |
| Home and enabled shows | `/` | `BallotController.home` and `BallotView` |
| View ballot | `/ballots/:id` | `BallotController.get_ballot` and `BallotView` |
| Create or reopen ballot | `/ballots/:show_id/new` | `BallotNew` LiveView |
| Edit ballot | `/ballots/:id/edit` | `BallotEdit` LiveView |
| Compare ballots | `/ballots/:first_ballot/:second_ballot` | `BallotCompare` LiveView |
| Scoreboard and summary | `/show/:id/scoreboard`, `/show/:id/summary` | `Scoreboard` and `BallotsSummary` LiveViews |
| List and upload shows | `/admin/shows`, `/admin/shows/json` | `AdminController` and `AdminView` |
| Fetch and review nominations | `/admin/shows/import` | `AdminNominationImport` |
| Show details and winners | `/admin/shows/:id` | `AdminController` with embedded `AdminShowDetails` LiveView |
| Edit show | `/admin/shows/:id/edit` | `AdminShowEdit` LiveView |

The admin controller also handles show deletion. `LayoutView` supplies layouts,
`ErrorView` renders errors, and `SummariesView` provides presentation helpers
for results. Phoenix view modules live in [`lib/web/views/`](../lib/web/views/);
templates are in [`lib/web/templates/`](../lib/web/templates/). The project
uses EEx and LEEx templates, with small `~H` wrappers in LiveComponents.
[`lib/web.ex`](../lib/web.ex) supplies shared imports and layout conventions.

### From HTTP to LiveView

```mermaid
sequenceDiagram
    participant B as Browser
    participant P as Phoenix endpoint/router
    participant L as LiveView
    participant C as Context and PostgreSQL

    B->>P: HTTP request for LiveView page
    P->>L: Disconnected mount and render
    L->>C: Load initial data
    L-->>B: Initial HTML
    B->>P: Connect LiveSocket at /live
    P->>L: Connected mount
    L->>C: Load state for connected view
    B->>L: Event such as selecting a nominee
    L->>L: handle_event and update assigns
    L-->>B: Rendered change over WebSocket
```

The initial HTTP request is **not converted into** a socket. It returns HTML;
the browser's LiveView client separately connects to `/live`, and the LiveView
mounts again for the connected session. LiveView events are handled on the
server and rendered changes are sent back to update the page. A reconnect can
remount the view, so transient assigns are not durable storage.

Normal links and controller redirects can still perform conventional HTTP
navigation. LiveView navigation is also used: for example, `BallotNew` uses
`push_navigate` to open the editor, and `BallotEdit` uses URL patches to switch
categories within the same LiveView. These interactions are SPA-like, but do
not make the application a client-rendered SPA.

The [endpoint](../lib/web/endpoint.ex) exposes `/live` for LiveView and a
separate `/socket` for `UserSocket`. A Phoenix user socket can be used to
connect a custom client to application channels for real-time messages. Here
it is only a placeholder: it accepts anonymous connections, declares no
application channels, and the app's JavaScript does not connect to it. The
current UI instead uses `/live` and server-side PubSub; `/socket` is not an
authentication mechanism.

## Authentication and Sessions

The ballot form's [`newBallotForm` hook](../assets/js/app.js) calls the
[Firebase client](../assets/js/firebase.js) with an email and password.
Firebase first attempts to create an account; if the email already exists, the
client attempts sign-in. On success, the hook sends the Firebase user UID,
email, optional ballot name, and requested destination to `BallotNew` as a
LiveView event. The server uses the UID and show ID to find or create a ballot.
Authentication failures are passed to the LiveView for display.

```mermaid
sequenceDiagram
    participant U as User
    participant B as Browser hook
    participant F as Firebase Auth
    participant L as BallotNew LiveView
    participant D as Ballots context

    U->>B: Email, password and optional ballot name
    B->>F: Create account or sign in
    F-->>B: User credential or error
    B->>L: submit_new_ballot with UID, email and destination
    L->>D: Find or create ballot for UID and show
    L-->>U: Navigate to ballot editor or view
```

**Boundary:** this flow sends a client-provided UID, not a Firebase ID token,
to the server. `BallotNew` does not verify a Firebase token in this handler.
The browser-side Firebase sign-in therefore must not be treated as server-side
authorization of the submitted UID or ballot access.

Phoenix separately uses a signed cookie session; its contents are signed, not
encrypted by the endpoint configuration. The `/admin` routes require shared
server-configured HTTP Basic credentials and validate admin LiveView sessions.
A read-only ballot view is a UI option, not proof of an authenticated permission
system.

## Live Updates

LiveView events are distinct from PubSub events:

1. A browser action such as selecting a vote reaches its LiveView through
   `phx-click` and `handle_event`. The LiveView updates its own assigns.
2. On ballot submission, `BallotEdit` saves the ballot and broadcasts
   `ballot_updated` on `show:<show_id>`. When an admin records a winner,
   `AdminShowDetails` saves the show and broadcasts `winner_updated`.
3. Subscribed LiveViews receive broadcasts in `handle_info`, reload the
   relevant data through the contexts, and render changes to their browsers.

```mermaid
flowchart LR
    Edit[BallotEdit] -->|save ballot| Ballots[(BallotTable)]
    Admin[AdminShowDetails] -->|save winner| Shows[(ShowTable)]
    Edit -->|ballot_updated| PubSub[PubSub show topic]
    Admin -->|winner_updated| PubSub
    PubSub --> Scoreboard[Scoreboard]
    PubSub --> Summary[BallotsSummary]
    PubSub --> Compare[BallotCompare]
    Ballots --> Scoreboard
    Ballots --> Summary
    Shows --> Scoreboard
    Shows --> Summary
    Shows --> Compare
```

`Scoreboard` and `BallotsSummary` handle both events; `BallotCompare` handles
winner updates. These are server-side subscriptions, not browser subscriptions
to PubSub. `broadcast_from!` excludes the broadcasting process. The
scoreboard refreshes its show on winner updates but does not explicitly re-sort
the ballot list in that handler.

See [BallotEdit](../lib/web/live/edit_ballot/ballot_edit.ex),
[AdminShowDetails](../lib/web/live/view_show/admin_show_details.ex), and the
[summary LiveViews](../lib/web/live/summaries/).

## Components, Layouts, and Styling

There are reusable **Phoenix LiveComponents**, primarily for the admin
interface:

- `EditShowDetails`, `EditCategoryDetails`, and `EditContestantDetails`
  render show-editing forms.
- `AdminCategoryDetails` and `AdminContestantDetails` render nested show
  details.

They are composed inside parent LiveViews and render existing templates; they
are not separate browser-side components or independent processes.
[`ErrorHelpers`](../lib/web/views/error_helpers.ex) also supplies form error
markup. Shared root, controller, and LiveView layouts are in
[`lib/web/templates/layout/`](../lib/web/templates/layout/).

Styling is primarily **Tailwind CSS utility classes in templates**, supplemented
by [`assets/css/app.css`](../assets/css/app.css), inline styles, a local
Limelight font, and static images. The [Tailwind configuration](../assets/tailwind.config.js)
extends the theme and enables the forms and typography plugins. The repository
has shared layouts and domain-specific components, but no evident standalone
design-system package or general-purpose component library.

## Browser JavaScript and Assets

[`assets/js/app.js`](../assets/js/app.js):

- imports CSS and `phoenix_html`;
- creates a `LiveSocket` with the CSRF token and the ballot form hook;
- handles the Firebase-backed ballot form and forwards results to LiveView;
- starts/stops NProgress on Phoenix page-loading events;
- installs a handler for dismissing controller-layout alerts.

[`assets/js/firebase.js`](../assets/js/firebase.js) initializes Firebase Auth
and implements account creation/sign-in. Voting selection, show editing,
scoring, and LiveView event handling are primarily Elixir-side logic. Note that
the NProgress CSS import in `app.css` is commented out, even though its
JavaScript is used.

Webpack bundles JavaScript and extracts CSS; PostCSS runs Tailwind and
Autoprefixer. Static files from `assets/static/` are copied to `priv/static/`,
which the Phoenix endpoint serves. Development config runs a webpack watcher;
the asset package also provides a production `deploy` build.

See [webpack configuration](../assets/webpack.config.js),
[PostCSS configuration](../assets/postcss.config.js),
[asset package scripts](../assets/package.json), and
[development configuration](../config/dev.exs).
