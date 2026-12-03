# slopcoder-mobile

The iOS client for slopcoder, a self-hosted coding agent. It creates sessions and watches
them run — and, when the agent stops to ask permission, lets you answer from wherever you
are.

It is native Swift, one SwiftPM package, and **it builds on Linux**: `swift test` for the
logic, [xtool](https://github.com/xtool-org/xtool) for the app. There is no Xcode project
and nothing here needs a Mac.

It is a **thin client**. The server owns the session; the phone never executes repository
code or session commands. Sessions it creates run in the server's Docker sandbox, the same
as the web cockpit's. Self-contained HTML artifacts are the deliberate exception: they
run in an OS WebView under the server's opaque-origin sandbox, without an app bridge or
access to the device credential.

> **Status of the port.** This was a React Native app until commit `3c8a82f`; that tree is
> the reference if a behaviour here looks wrong. `SlopcoderCore` — about 17,000 lines, every
> rule about what the app says and does — is compiled and tested on Linux, largely against
> fixtures recorded from the TypeScript it replaces. The SwiftUI layer and the notification
> extension (about 13,000 lines) compile against the iOS 27.2 SDK and package into a
> well-formed `.ipa` on Linux — but the app **has not yet been launched on a device**, so
> nothing visual or interactive has been seen working. See
> [What has and has not been verified](#what-has-and-has-not-been-verified).

## What it does

- Sign in with a password, or by scanning a pairing code from the web UI
- Create a session: repo search, remote nodes, model, facet, thinking level, approval mode — the
  thinking dial offers what the chosen model offers (no Off on a model that always thinks)
- Attach photos to a message, from the library or the camera, and see them in the transcript;
  attach any other file or a video too (from Files or the photo library), uploaded into the
  session's workspace
- Watch a turn stream in, steer it mid-flight, stop it; open the session's terminal
- Answer permission approvals and agent questions: pick one option or several (the card
  shows which kind it is), and write your own answer in the blank every question has,
  instead of a choice or beside it
- Use what the agent puts in the transcript as an A2UI surface — a form, a choice, a
  panel — drawn natively from the 18 basic-catalog components; type into its fields and
  press its buttons, and the press reaches the agent as your own turn
- Read a session's code reviews: findings with the lines they anchor to, dismiss or reopen
  one, start a session to fix one, and publish to the forge behind a preview of exactly what
  will be posted
- Look at what the agent is modelling in 3D: a session's scenes in the Studio — orbit, zoom
  and pan the model, tap an object for its size, position, material and mesh counts, see
  what validation found wrong, step back through every revision with the script behind it,
  and restore one. The session's panel shows the newest revision live, and a render in the
  transcript or a modeler's card opens the scene it is of
- Keep an eye on routines: what has run, what failed, what is next — pause one, run it
  now, retry a failure, fix its prompt, close a trigger, rotate a webhook's secret
- Write a routine: describe it in a sentence and the model drafts the form, or fill it in
  yourself; edit an existing one; set the heartbeat's cadence, hours and model
- Read and interact with what the agent published: reports, logs, self-contained HTML mini
  apps, and full-screen photos with pinch/double-tap zoom; share an unlisted link
- Usage, a page of Settings (it was a tab): whether a ChatGPT (Codex), Claude (Claude Code) or Kimi Code plan is about to run
  out — a pace-aware meter per window, with a mark where an even pace would be, the reset
  ("resets Thu 03:00 · in 2d 4h") and a forecast ("At this rate it runs out Wed 21:00, 6h
  before reset") — and alerts on a threshold or a forecast. Under one range picker (7d, 30d,
  90d, All): API spend and plan usage as two figures, never summed (plan usage is what the
  subscription absorbed, priced at API rates, not money owed), new tokens, cache hit rate,
  each against the period before; a daily stacked chart by billing or by model, in cost or
  tokens; a ranked breakdown by model, connection, source or session; and the hours of the
  week it is used. Against an older server it falls back to the old routes and shows what
  they can say
- Settings, laid out as iOS's grouped settings are: the account, then a card per part —
  monitoring (Usage, and Storage for admins), models and tools (connections, MCP servers,
  remote nodes), the agent (facets, hooks and permission rules, memory, skills), workspace
  (terminal defaults, git identity) and access (channels, API keys) — the same eleven pages
  the web has, plus Usage and Storage; then appearance (Light, Dark or System, and OLED black)
  and signing out
- Storage, for admins: how full the disk slopcoder lives on is and what is free — shown at
  once, before the first measurement finishes, and said out loud when it is filling up (80%
  used, or under 25 GB free) or nearly full (90%, or under 10 GB); where the server cannot
  read the disk, why — what slopcoder takes up in
  all, broken down by part, each owner's shared agent workspace, and the largest things in
  every other part; measure again, and the page follows the measurement until it is done.
  An owner's shared workspace or a session's workspace opens: browse it folder by folder,
  biggest first, with a treemap of what is taking the space (each child a rectangle by size,
  its own children nested inside it, coloured by child), a breadcrumb back up, and a rescan
- Read a sub-session's reply as Markdown where it lands in the parent's transcript, cut at a
  dozen lines with "Show more"; a sub-session's card keeps to a few lines of its prompt and
  the newest end of what the partner is doing

Two settings stay web-only for a reason other than effort: the account's profile and SSO
sign-ins are Identity's cookie pages, which a device key cannot reach, and connecting a
git account through OAuth is a round trip that lands on a cookie session. The phone lists
and disconnects git accounts, says where to sign one in, and connects one with a personal
access token instead (Settings → Connections → Add a token): the kinds the server lists in
`GET /git/kinds` — GitHub, a Forgejo, GitLab (gitlab.com when the instance is left empty,
any https instance otherwise), a plain git host (a repository URL or a prefix, with a
username and a password or token), and an Azure DevOps organization (its URL, in any of
the server's spellings, including the legacy `{org}.visualstudio.com`) —
with the form built from each kind's descriptor (whether an instance is fixed, optional or
required, whether a username goes with the token, the token hint). An older server without
that route gets GitHub and Forgejo, as before. A connection's `capabilities`, when sent,
say what its forge can do (`GitCapabilities`, falling back on the kind). A row says when it is a
token connection, and a troubled one offers "replace token", which swaps the token in
place; a troubled OAuth one says "reconnect", on the web. The token is a secure field's
text for as long as the sheet is open and nowhere else — not logged, not stored, not in an
error (`GitTokenForm`). Where the server has Tangled (tangled.org, the ATProto forge;
`GET /git/tangled` is not null), "Connect Tangled" signs in with a handle and an app
password (`TangledSignInForm`): an account password is refused once the PDS says that is
what it was (the server ends that session at once), the password leaves the form the
moment it is sent, and a troubled Tangled row offers "sign in
again". Tangled's own OAuth is a browser form post on a cookie session, like GitHub's and
Forgejo's, so the form says where on the web to do it.

Repo links join a repository to its mirror on another of your git connections, so the
agent reads CI from both (`docs/repo-links.md` in the slopcoder repo). A session offers each
unlinked mirror the server finds over its transcript — "Link for CI", "Not now", "Never";
one whose host has no connection says which to add and offers only "Not now", since the
server refuses a link and a dismissal alike there — with what limited the search in small
type under it; a directory that isn't an attached repository shows only the server's note
saying so. Settings → Connections lists the links (once a git account is connected):
which host's CI counts, write-back of the combined verdict to the code host (disabled, with
the server's reason, where the code host takes no commit statuses), unlink after a
question, and a link's `problem`. The session panel's workspace rows lead to a repository's
CI across its links (the code host's default-branch head): the verdict, then every host with
its role, whether it counts, what it said, its runs, checks and deployments, and the push
mirror's sync; write-back's sentence as the server gave it; links open only when absolute
http(s). The web has no such page, so this one is modest; "not mirrored yet" and
"unavailable" are amber, never green (`RepoLinkWords`). `sync_repo_mirror` and
`dispatch_ci_workflow` ask like any always-ask tool: the approval card with the server's
preview, one yes or no.

## Layout

```
Package.swift                 one package: iOS 17+, no third-party dependencies
xtool.yml                     how xtool wraps the products into slopcoder.app
App/                          Info.plists, entitlements, icon — everything that is not code
Sources/
  SlopcoderCore/              Foundation only. Builds and is tested on Linux.
    API/                      the seam client — read this first
      Contracts.swift           wire types, ported from SlopCoder.Contracts
      UsageContracts.swift      the Usage page's: costed analytics, plan limits, limit alerts
      StorageContracts.swift    the Storage page's: the storage report, and who is signed in
      Seam.swift                HTTP; every command the app can issue
      Hub.swift                 SignalR, with its own WebSocket and long-polling transports
      Stream.swift              reassembling a transcript from deltas
      Transcript.swift          folding events into renderable items
    A2UI/                     the A2UI 1.0 core: catalogs, validation, data model, processor,
                              expressions and functions, resolved trees, actions, RPC
    Presentation/             what each screen says: tool cards, routines, reviews, usage, settings, markdown,
                              and the surface renderer's decisions (icons, media URLs, dates)
    Terminal/                 a VT emulator for the session terminal
    Scene/                    3D scenes: the geometry format, the camera and grid arithmetic, a
                              manifest's two readings, and the viewport's stage (what is loaded,
                              where a drag moves the camera, what a tap hits)
    State/                    auth, the hub connection, one session's live view, navigation,
                              the models behind the session, sessions and routine-editor screens,
                              and a session's surfaces (SurfaceBook)
  SlopcoderPush/              Web Push decryption (RFC 8291), shared by the app and the extension
  Slopcoder/                  the app: SwiftUI. Compiles only against Apple's SDK.
    Kit/ Theme/               the design system
    Screens/                  one file per screen; Settings/ has the hub and its pages
    Transcript/               transcript rows
    A2UI/                     the SwiftUI renderer for A2UI surfaces: the basic catalog, and the
                              transcript catalog tool cards are drawn with
    Platform/                 Keychain, push registration, camera, haptics
    Intents/                  Siri and Shortcuts
  NotificationService/        the extension that decrypts a push before iOS shows it
Tests/SlopcoderCoreTests/     Swift Testing; Fixtures/ holds the recorded cases
```

Everything in `Slopcoder` and `NotificationService` sits inside `#if canImport(UIKit)` (or
the framework it needs), so `swift build` on Linux parses those files and compiles the rest.

## The protocol, in the five facts that matter

Everything here is enforced by a test, because each one fails *silently* in production.

1. **`X-Slopcoder-Client: 1` on every request.** `SameOriginFilter` guards the whole
   `/api/seam` group and answers a missing header with a bare 403 and no body — bearer
   callers included.
2. **Enums travel as integers.** The server uses `JsonSerializerDefaults.Web`, which adds
   no string-enum converter. An unknown value has to survive a round trip, so each is a
   struct around its raw value rather than a Swift `enum`. `ApprovalMode` reserves `3` for a
   retired member; never renumber it.
3. **`payloadJson` is a JSON *string*.** Parse it twice. `SubagentEvent` nests a second
   envelope inside the first.
4. **`Delta` takes exactly four arguments.** A SignalR arity mismatch never throws — the
   client cannot bind the invocation, drops it, and every live update dies while the tests
   stay green.
5. **Approval liveness comes from `state.pendingApprovalIds`**, never from the transcript.
   An approval answered on a laptop is still sitting in the scrollback here.

A missed push is expected, not exceptional: `SessionStream` notices a gap in the ordinals
and pulls scrollback; `LiveAccumulator` notices when it has fallen behind the sender and
asks for a fresh seed. Backgrounding a phone produces both constantly.

## Developing

Open the folder in the dev container (`.devcontainer/`): the `swift:6.4.2-noble` image, plus
a setup script that adds xtool and the libimobiledevice tools. Or install
[Swift 6.4](https://www.swift.org/install/linux/) and run `scripts/install-xtool.sh` yourself.

The container is an image and a script rather than a Dockerfile on purpose: that is the
subset of Dev Containers slopcoder's own sandbox accepts, so an agent session on this
repository gets the same toolchain an editor does. Because a container is thrown away and
made again, the script also installs the iOS SDK from the owner's shared copy of Xcode
(see below), which outlives it.

```bash
swift build          # the core, and a parse of everything else
swift test           # 600 tests; needs no SDK and no network
```

### Building the app

The app compiles against Apple's iOS SDK, which Apple does not let anyone redistribute — so
it is the one thing you bring, and it is never committed. Download Xcode (`Xcode_*.xip`)
from [developer.apple.com](https://developer.apple.com/download/all/) with your own account,
then:

```bash
scripts/install-darwin-sdk.sh ~/Downloads/Xcode_27.2.xip   # once per machine or container
scripts/build-app.sh                 # → xtool/Slopcoder.app, unsigned
scripts/build-app.sh --ipa           # → xtool/Slopcoder.ipa
```

`scripts/build-app.sh` is `xtool dev build` with one check in front: that an SDK is
installed. Without one, xtool asks for the path to Xcode.xip on standard input, and in a
shell with no terminal (an agent's, CI's) it aborts with `epoll_ctl … Operation not
permitted`, which looks like a sandbox problem and is not.

**Where the archive is kept.** In slopcoder, every session of the same owner shares one
directory, `./home`, beside the repositories. The archive lives there, at
`../home/xcode/Xcode_<version>.xip`: outside the repository, and outliving the containers
that the SDK itself is installed into. `scripts/install-darwin-sdk.sh` with no argument
installs from that copy, the build script does so when the SDK is missing, and the dev
container's setup script does so when a container is created. `AGENTS.md` tells agent
sessions the same.

The install script also takes an `https://` URL, or a `darwin.xtoolsdk` (what `xtool sdk
build` unpacks from the `.xip` — larger than it, 3.3 GB against 2.0 GB). CI needs none of
this; see [CI](#ci).

To run it on a phone plugged into the machine:

```bash
xtool auth login                # your Apple ID
xtool dev run                   # builds, signs for development, installs, launches
```

A free Apple ID can sign an app for your own phone, but not this one as it stands: push
notifications and the App Group both need a paid Developer Program membership. Inside a
container the phone is only visible if the host's `usbmuxd` socket is shared with it
(`-v /var/run/usbmuxd:/var/run/usbmuxd`), which is yours to add when running it locally.

### What xtool cannot do (yet), and what that costs

- **No asset catalog.** There is no `actool` off a Mac, so the bundle carries one icon PNG
  (`App/AppIcon.png`) and no dark or tinted variants, and the launch screen is the system's
  plain background rather than the logo. `App/Assets.xcassets` keeps the full icon set for
  the day something can compile it.
- **No App Intents metadata.** Siri and Shortcuts find intents through a file Xcode's build
  extracts. The intents in `Sources/Slopcoder/Intents/` compile, but a Linux build does not
  list them with the system. Deep links (`slopcoder://session/<id>`) are unaffected.
- **Development signing only, and no upload.** `xtool dev run` signs for a registered
  device. A TestFlight build is therefore made by Xcode on a Mac runner (`release.yml`),
  which also gets the full icon set; see [docs/testflight.md](docs/testflight.md).

### Layout: one app, any width

The window is not assumed to be a phone held upright. It may be an iPhone in landscape,
the outer or inner display of an iPhone Duo, an iPad, or half of a Split View, and it changes size
while the app is running. The rules the code follows, which are Apple's
([Preparing your app for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo),
[Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)):

- **Two layouts, chosen by size class, never by device.** Compact width is a list that
  pushes what it opens; regular width is the list with what it opened beside it. Each tab
  is one `NavigationSplitView` (`SplitTab` in `App.swift`) that does both, so opening or
  closing a Duo mid-sentence keeps the draft, the scroll position and the screen you were
  on. `Router.select` is what a list row calls: beside a list, a second pick replaces the
  first instead of stacking on it.
- **Regular both ways, a sidebar instead of a tab bar.** A window regular in width and
  height — the inner display of a Duo, or an iPad — is laid out as an iPad's is. Each page gets a
  column of its own (the tabs are told the width is compact, so their split views
  stack) and their bar is hidden. A sidebar lists the pages instead (`Drawer.swift`):
  docked beside the page in landscape, and slid over it in portrait from a sidebar
  button at the leading end of every bar, beside which root titles sit large. Session
  usage is a popover from the context ring there. It is the same tabs either way, so
  turning or folding changes only the chrome. Regular width with compact height — a
  large iPhone in landscape — keeps the tab bar and the list beside what it opened.
- **No orientation lock and no full-screen requirement** in `App/Info.plist`; either gets
  an app scaled instead of laid out. A test holds that.
- **The bars are the system's.** It stands them on their side on a Duo, so every bar
  button has a symbol and a title (`BarButton`, `ConfirmBarButton`, `CancelBarButton`),
  and per-screen menus go into the system overflow menu on iOS 27.
- **Reading has a measure.** `readingWidth()` caps a column at 760 points and centres it,
  so a transcript does not run the width of an unfolded display.
- **The terminal uses an `ArrangementView`** (iOS 27.1): screen above keys, or beside
  them in landscape, and — on a Duo folded like a laptop — screen on the upper half, keys
  on the lower, nothing in the fold. Earlier systems get the same two views in a stack.
- **iOS 26**: Liquid Glass on what floats over content (the composer, the jump button), a
  tab bar that minimises on scroll, soft scroll edges under the composer, and the system's
  confirm and cancel buttons in sheets.

It compiles against the iOS 27.2 SDK and has been used on a real iPhone Duo. CI does not
exercise the Duo layouts: the Duo simulator is too slow on a hosted runner to be worth
the wait.

### Design notes

- **The 3D viewport is Metal, and only the pixels are.** `Kit/SceneViewport.swift` draws a
  `SceneStage` (core), which holds everything decidable: which geometry to fetch and keep,
  a stale load, the camera under a drag or a pinch, the object under a tap (a ray, on the
  CPU). The stage is a port of the web's `viewport-core.mjs` and `viewport.mjs` and is held
  to the same test cases and the same engine-written bytes. The fragment shader is the
  engine rasterizer's `Shade`, term for term, as the web's is, so a person sees what the
  agent was shown. Shaders are compiled from source on the device at first use — there is
  no Metal compiler off a Mac — so a mistake in them cannot fail the build: it shows the
  revision's thumbnail instead of the viewport, and a debug build prints why. Geometry is
  checked before it is drawn (a blob is the size it declares, no index leaves its
  vertices, a hash is a hash): it came out of a process that runs agent-written scripts.

- **Icons are Kubai's, the web's set.** Content icons — a settings row, a state, a scene's
  outliner — come from the Kubai Icons sprite the web draws (`assets/icons/kubai/sprite.svg`,
  a byte-for-byte copy of the slopcoder repo's, MIT; the notice ships in the bundle under
  `Resources/Licenses/`). The rule is the web's: a fitting icon from the Kubai library, added to
  the shared sprite through its build if the sprite lacks it; where Kubai has none, a new one
  drawn with the Kubai duotone skill — never an SF Symbol. `scripts/embed-kubai-icons.py`
  turns the sprite into drawing instructions in the core; `KubaiIcon` draws them on the device
  at the size shown, in two tones as `KubaiIcon.razor.css` does on the web — the ink in the
  foreground style, the light body at 40% of it by day and 55% by night — so
  `foregroundStyle` tints both, red on Sign out included. The platform's own affordances
  (chevrons, disclosure arrows, bar items the system draws) stay SF Symbols, as do screens
  older than this rule; see `AGENTS.md`.
- **Fonts.** Allo (sans) and Geist Mono, static cuts under SIL OFL 1.1, in
  `Sources/Slopcoder/Resources/Fonts/` and registered at launch — see
  [docs/fonts.md](docs/fonts.md). Pick a family from `AppFont`, never a weight.
- **The transcript is a `UICollectionView`** (`Transcript/TranscriptList.swift`) of
  SwiftUI rows, each measured exactly so that nothing about the list's length is a guess.
  Each row keeps its hosted view for as long as it is in the transcript; it hangs off a
  window-less view while off screen. The SwiftUI environment does not cross into UIKit, so
  the list hands the app's objects on to its rows itself — a row that reads one it was not
  given crashes. Where rows go, following the end, keeping the reader's place and which
  rows to redraw are `TranscriptScroll.swift` in the core, with tests.
- **Swift 6 language mode**, every target. Shared mutable state lives in `Locked`
  (`SlopcoderCore/Support/Locked.swift`), the one hand-checked lock — `Mutex` needs
  iOS 18. The only other escape hatches are the QR scanner's capture session, started
  and stopped on its own queue, and they say so where they are.
- **Liquid Glass.** The composer and sheets use `glassEffect` on iOS 26 and a plain card
  below it. The fallback is what most of the matrix renders, so it has to look finished.
- **Artwork** is described in [docs/artwork.md](docs/artwork.md);
  `scripts/generate-fold-icons.py` regenerates the app icons from `assets/brand/`.

## Requirements

iOS 17 or later (the React Native app supported 16; the port uses the Observation
framework, which is 17+). iPhone and iPad, in any orientation and at any size the system gives the
window — see [Layout](#layout-one-app-any-width).

Swift 6.4 and xtool 1.24 on the build machine, and an iOS SDK from a current Xcode (the
React Native build used Xcode 27.2's). One API newer than iOS 17 is used — `glassEffect`,
behind an availability check — so an SDK older than iOS 26 will not compile it.

## CI

Nothing to configure: no URL, variable or secret.

Apple's SDK cannot be redistributed and its download needs a sign-in, so a Linux job cannot
fetch it. A macOS runner already has Xcode installed, though. So **`xcode-sdk.yml`**, a
short job on a Mac runner, copies out of Xcode just the parts xtool builds its SDK from
(`scripts/lend-xcode.sh`, about 2 GB) into the repository's own Actions cache; the Linux
jobs restore that and run `xtool sdk install --slim`. It takes seconds when the cache is
warm, and refills it by itself when GitHub has expired it. Apple's files never leave the
repository's cache. This is the pattern other xtool projects use; xtool's own CI goes one
further and runs a Linux VM on a Mac to mount Xcode directly.

- **`ci.yml`**, on every push to `main` (and on a pull request opened on GitHub), except
  one that changes only Markdown or `docs/`. Development happens on Forgejo, which mirrors
  `main` to GitHub, so this runs after a change merges, not on its branch. The jobs run
  side by side, every job and every slow step has a timeout, the actions are pinned to
  commits, and a newer push to a pull request cancels the older run:
  - `test` — builds the package and runs the tests on Linux. No SDK.
  - `ios` — builds the unsigned `.ipa` with xtool, on Linux. The simulator build is made
    only for the `simulator` job below, when a run is started by hand.
  - `ui-tests` — on a Mac runner, runs the XCUITests in `App/UITests` on a simulated
    iPhone: the session list, a session opening on its last words, a message sent and
    coming back, the session panel, and a settings page. The app runs in its stub mode
    (below), so no account or network is involved. About ten minutes: the simulator boots
    while the app compiles; `build-for-testing` and `test-without-building` are separate
    steps with their own timeouts; a failed test gets one more go; a test that hangs is
    stopped after three minutes. The result bundle, a screenshot of every step and
    xcodebuild's full logs are kept as artifacts. A simulator that never boots is a
    warning, not a failure; a build that fails, or anything after the boot, is. It does
    not use the iPhone Duo simulator, which ran these same four tests for over forty
    minutes on a hosted runner without finishing.
  - `simulator` — **only when a run is started by hand.** Opens the app as xtool built it
    on a simulated iPhone and iPhone Duo, fails if it exits within 15 seconds, and keeps
    a screenshot of each display. About a quarter of an hour, most of it simulator boots.

  The jobs' longer shell steps live in `scripts/ci/`, where they can be read and run on a
  Mac by hand. `.github/actionlint.yaml` lets
  [actionlint](https://github.com/rhysd/actionlint) check the workflows.

**Stub mode.** A debug build launched with `-SlopcoderStub 1` signs in from memory and
talks to a canned server in process (`Sources/SlopcoderCore/Stub`) through the same
transport and hub seams the real client uses: two sessions, models, facets, a routine, an
artifact, and the settings reads — and git accounts of both kinds, with token sign-in held
to the server's rules (`StubGit.swift`), and repo links: two links, two offers and the
server's four CI samples plus a plain git code host with no CI of its own (`StubRepoLinks.swift`). It never touches the Keychain or the network and never
registers for push; a release build cannot enter it. The stub is tested on Linux by
walking the UI tests' path through the real screen models.
- **`release.yml`**, started by hand: runs the tests, stamps the version (the date), the
  build number (the run number), the push relay (`SLOPCODER_PUSH_RELAY`, a repository
  variable) and the production APNs environment with `scripts/stamp.py`, then on a Mac
  runner archives with Xcode, signs for distribution and uploads to TestFlight. Secrets
  and setup are in [docs/testflight.md](docs/testflight.md).

A release is the one build made by Xcode rather than xtool: distribution signing, a compiled
asset catalog and the upload are things only a Mac does. It is the same package —
`project.yml` (for XcodeGen) is two empty targets that link `Package.swift`'s products, plus
the UI test target with a scheme of its own (the release's scheme has no test action), and
the generated project is never committed.

Day-to-day compiling is all on Linux; in `ci.yml` the Mac runners lend files, host the
simulator and check the release project.

None of these has run on a runner yet. The Linux half has been replayed by hand — the
lending script run against a real Xcode 27.2, a slim SDK installed from its output, and the
`.ipa` and the simulator build made from a clean copy of the tree. The Mac half (finding
Xcode on the runner, the cross-OS cache, the simulator launch, and the whole Xcode build of
`project.yml` that a release depends on) is what a first run will test. The same goes for
`ui-tests`: the UI tests have never run anywhere. They type-check in Swift 6 against the
iOS 27.2 simulator SDK's XCTest, and what they look for is held to the stub by a Linux
test, but no XCUITest, `xcodebuild test` or `xcresulttool` export has been run.

## Siri

Three App Intents and an entity, in `Sources/Slopcoder/Intents/`:

- **Start a Session** — asks what to work on, and optionally which repository (offered from
  your recent ones).
- **Check Running Sessions** — says what is running, how far into its context, and whether
  anything has stopped to ask you something.
- **Open Session** — brings the app forward on a session, through `slopcoder://session/<id>`.
- **`SessionEntity`** — an intent describes what the app *does*; an entity describes what
  it *knows*. Both of the other intents return entities, so a follow-up or a downstream
  Shortcuts action operates on the sessions rather than on the sentence describing them.

They use the same `Seam` client as the app and read the device key straight from the
Keychain, so they can run without the app being launched. There is **no approve-a-tool-call
intent**, on purpose: approving a command by voice is a capability worth adding deliberately
rather than by default. As noted above, a Linux build does not yet register them with the
system.

## Push

Native push works without the server ever holding an Apple key. The app trades its APNs
token for a Web Push endpoint at a *relay* — the slopcoder deployment that publishes this
app (`SlopcoderPushRelay` in Info.plist, stamped at release) — and subscribes on whichever
instance it is signed in to with that endpoint and a keypair it made, exactly as a browser
would. The instance sends ordinary Web Push; the relay forwards the ciphertext to Apple; the
notification service extension decrypts it on the phone. The endpoint is kept with the token
it was minted for and reused across launches.

The app and the extension share the push keys through the App Group
`group.codes.sand.slopcoder`, used as the Keychain access group. The React Native build used
the app's own identifier group instead; xtool's signer rewrites that entitlement per bundle,
which would leave the extension unable to read what the app wrote. The App Group has to be
registered in the developer portal and enabled on both App IDs. Keys written by the old
build are still read from where it left them.

The sign-in itself is the same Keychain item the React Native app used (service
`codes.sand.slopcoder`), so an update over the old app stays signed in.

## What has and has not been verified

Verified, on Linux, by `swift test`:

- The wire client, the SignalR hub (handshake, reconnect, long-polling fallback), stream
  reassembly and transcript folding — ported tests plus the original server fixtures.
- Tool cards, routine and settings wording, the routine editor, markdown, and the terminal
  emulator — replayed against some 4,200 cases recorded from the TypeScript implementation
  (`Tests/SlopcoderCoreTests/Fixtures/*-differential.json`). The recorder needed that
  TypeScript, which is gone from this tree; the fixtures are now the specification.
- The bundle's plists, entitlements and `xtool.yml` agree with each other and the sources;
  `project.yml` keeps the UI tests out of the release's scheme.
- The Usage page's figures and sentences (money, deltas, resets, forecasts, tiles, chart
  series and ticks, the hour grid) against a pinned clock and zone, and its fallbacks to an
  older server's dashboard and plan-quotas routes. Its decoding tests read the server's own
  output, recorded by its serializer (`Fixtures/*.recorded.json`), and pin its values; the
  wording tests use JSON composed from the contract (`Fixtures/*.composed.json`).
- The Storage page's decoding, against the server's own output (`Fixtures/storage-report.recorded.json`,
  a copy of the slopcoder repo's `tests/fixtures/storage-report.json`) with its values pinned,
  and JSON composed from the contract for the cases it lacks; the page's
  byte sizes, shares and the breakdown's colour slots, the disk's fullness and its
  thresholds, every state the page can be in (loading, not an admin, an older server, nothing
  measured, measuring with nothing yet, measuring over old figures, measured, failed) and the
  polling while a measurement runs, against scripted servers and the stub. Which Settings
  pages are on the hub and in which card, Storage only for an admin, and that `/usage`
  (a plan-limit alert's push) lands on Settings → Usage with the hub underneath.
- Where a sub-session's reply and card are cut, in lines, and what the control says.
- The storage browser: the tree's decoding against the server's own output
  (`Fixtures/storage-tree*.recorded.json`, copies of the slopcoder repo's) with its values and
  sums pinned, and the treemap laid out from its real proportions; the two 404s (a workspace
  gone, a folder not in the latest scan), the 400 and the path rules it mirrors, a folder whose
  contents the scan did not keep, a queued scan and one dropped while the page was open; names
  shown safely (control characters made visible, bidirectional overrides neutralised, cut in
  the middle), paths built only from names and percent-encoded whole, the squarified treemap
  (areas in proportion, inside their parent, no overlap, deterministic, no NaN for nothing, a
  cap on what is drawn) and hit-testing, colour by size rank with names on every shade at
  4.5:1 or better, every state and the polling, twenty levels of routes and Back, and the
  stub's trees walked open, down and back.
- The icon set: the SVG path reader (every command, relative forms, shorthand curves, arcs
  and terse numbers), that the embedded table is the copied sprite (its symbols, its hash),
  that every icon parses and is two-tone, that the licence ships, and that every icon name the
  app uses is in the set.
- The stub server answers every request the UI tests' path makes, through the real screen
  models and seam, and a message sent to it comes back over the hub.
- The A2UI core against upstream's 1.0 conformance suites (every case run or skipped with
  a reason; `swift test --filter A2UI` prints the counts) and slopcoder's shared fixtures,
  copied byte for byte from the slopcoder repo and replayed by the C# core too.
- Tool cards as surfaces: the adapter (`ToolCardSurface`) reproduces the web's output byte
  for byte for all 162 surfaces of `Fixtures/tool-card-surfaces.json` (a copy of the
  slopcoder repo's), each valid under strict validation with both catalogs.
- Surfaces in the transcript: folding `SurfaceMessages` in order, refolding without losing
  what was typed, fetching a surface made before the loaded window, an old server without
  the routes, and a press built, sent, refused and recorded — through the real
  `SessionModel`, against the stub as well.
- Held presses: a press the server held (`queued`) is delivered only by its own
  `SurfaceActionReceived` (same surface, component and context, neither steered nor
  answering a wait), and is said to be undelivered when the session
  goes idle without one. Each refusal code, `NOT_STARTED` included, has its own wording.
- Renderer errors are reported to the server once per surface, code and path, capped.
- 3D scenes: the geometry format against the file the engine's own test pins it to
  (`Fixtures/scene/box.sgeo`, a copy of the slopcoder repo's) and refusals of everything
  malformed; the camera, projections (to Metal's depth range as well as WebGL's), framing,
  grid spacing and named views, replaying the web's `viewport-core.test.mjs`; a manifest
  the engine wrote (`Fixtures/scene/scene-desk.manifest.recorded.json` and its blobs) read
  as the inspector's words and as the viewport's draw list, and hostile ones read without
  trusting a field; loading, sharing and letting go of geometry; picking; and the Studio
  following, stepping back, restoring and switching scenes, against the stub and a
  scripted server.
- Token sign-in for git accounts: rows decoded with `credential`, without it (OAuth) and
  with a value this build does not know; the request as the server's `GitTokenSeamTests`
  pins it (GitHub sends no `baseUrl`); which fix a troubled row offers; the form's checks,
  its busy and error states, that it sends once, and that the token is in no description,
  error or stub record; and the stub's port of the server's rules (replace in place, the
  OAuth duplicate, an unregistered private Forgejo refused, a registered one allowed).
- Tangled: the kind and credential decoded, the sign-in options (`null` and a 404 as none),
  the app-password request and its redaction, what a Tangled row says and offers, tangled.org
  recognised from a URL, the form's checks (the server's handle and app-password
  sentences, before anything is sent), its busy and error states and the password dropped
  either way, and the stub's sign-in rules (in place by account, the refusals).
- Git kinds: `/git/kinds` decoded (the server's own GitLab line) with unknown instance,
  method and username words kept, a 404 as an older server; the token form per instance
  mode (fixed sends none, optional sends none when empty, required insists) and per
  username mode; the web sign-in pointed at only where an app is registered; capabilities
  from the server or the kind; gitlab.com recognised; no review "Fix it" where the review's
  identity is no path (GitLab, Tangled); the stub's GitLab token rules and sentences (its
  API address refused) and plain git's (`PlainGitScope`'s refusals, a registered origin
  on a private network); only OAuth kinds' apps offered to sign in through; a code host
  with no CI of its own (`noCi`) drawn neutral and left out of the verdict, and a plain git
  counterpart refused; the stub's Azure DevOps organization forms and
  sentences (`AzureDevOpsForgeTests`' cases), dev.azure.com and *.visualstudio.com
  recognised, no review "Fix it" for it, and its work-items refusal (like plain git's)
  shown as a plain tool result.
- Repo links: the server's output (`Fixtures/repo-links.json`, a copy of the slopcoder repo's
  `tests/fixtures/repo-links.json`) decoded with its values pinned — the links, a refused and
  an accepted update, the suggestions and the four CI samples; words a newer server might
  send kept as unknown; the seven routes (404s, the SHA check before the server's 400); every
  verdict's words and that only a read `passing` looks like a pass; the banner's and rows'
  sentences, the web's; the offer, list and CI models; and the stub, whose samples equal the
  fixture's.
- Questions: what a tap does on a single- or multiple-choice question, when the card may
  answer, and the answers it sends (the options chosen verbatim and in order, the text
  written, and the combined `answer` older servers read), through `SessionModel` and `Seam`;
  how an answer reads back, structured or plain.

Verified, on Linux, with xtool 1.24 and the iOS 27.2 SDK:

- `xtool dev build` and `xtool dev build -c release --ipa` succeed from a clean tree, in
  about a minute, with no warnings in the app or the extension.
- The bundle holds what it should: the app binary and its resource bundle, the extension
  under `PlugIns/` with its principal class linked in, both Info.plists merged as intended,
  and each binary carrying its own entitlements.

Not verified:

- Anything at run time. The app has never been launched: no screen has been seen, no
  sign-in made, no push received. The screens follow the React Native ones in structure
  and wording, not pixel for pixel; the session switcher is a sheet rather than a drawer,
  and code blocks are not syntax-highlighted. The wide and folded layouts are new and have
  no React Native counterpart to compare with.
- Signing with a real identity, and installing on a phone (`xtool dev run`).
- The dev container image, and the workflows on an actual runner (see [CI](#ci)).
- The UI tests (`App/UITests`): written and type-checked, never run. Their first run on a
  Mac runner will be the first time anything has driven the app's screens automatically.
- The surface renderer at run time: every component, the SF Symbol each icon name maps to,
  how a surface sizes in its row, the keyboard and focus handling around a field, the date
  pickers, video playback, VoiceOver's reading of `@accessibility`, and whether the stub's
  seeded surface leaves the session opening on its last words as the UI test expects. It
  type-checks against the SDK; nothing more is known.
- Tool cards drawn as surfaces, at run time: in the transcript, on approvals and in a
  sub-session's tail, and whether what a card holds (opened, "show more", the peek sheet)
  survives a call finishing on screen.
- The peek sheet's chips.
- The Studio and the 3D viewport at run time. The Metal shaders have never been compiled:
  nothing off a device can. They pass a C++ syntax check against stand-ins for Metal's
  types, which catches a misspelt name and not much else. Unseen: whether anything is
  drawn at all, that it matches the web viewport's colours, which way faces wind (inside-out
  geometry should be magenta, and only that), depth between surfaces, edges and the grid,
  the gestures (one finger orbits, two pan and pinch, a double tap frames, a tap picks),
  the three layouts, and the panel's small viewport inside a scrolling sheet.
- The Settings hub's new look at run time: the grouped cards, the rows' symbols (an SF
  Symbol name that does not exist draws nothing, and the build cannot tell), the open row
  marked beside a page in a wide window, the appearance thumbnails, and Light / Dark /
  System applied to the window — sheets, alerts, the keyboard and the transcript's UIKit
  rows included. Usage as a pushed page rather than a tab, and the Storage page (its meter,
  its stacked bar, its expanding parts, polling while a measurement runs). The Storage page
  has only met the stub and the server's recorded output: nothing about it has run against a
  live server (the first read measuring, polling to the end, a refresh, `me` deciding the row).
- The token sheet with GitLab and the descriptor-driven fields at run time (the optional
  instance field and its placeholder, the username field), and GitLab, Azure DevOps and
  plain git against a live server.
- Repo links at run time: the offer over the transcript (and how it shares the top inset
  with the connection banner), the Connections rows' counting menu, write-back switch and
  unlink question, the CI page reached from the session panel, the approval card for
  `sync_repo_mirror` and `dispatch_ci_workflow`, and any of it against a live server.
- The Connections page's Tangled sheet at run time, the generic Git mark standing in for
  Tangled's (neither the web nor the app has one yet), and Tangled sign-in against a live
  server.
- The Connections page's token sheet at run time: the service and instance lists, the
  secure field (and whether iOS offers to save the token as a password, which nothing here
  asks it to), "replace token" from a row's tap and its menu, the note after the sheet
  closes, and any of it against a live server.
- How the Kubai icons draw on a device: the two tones over each ground (the page, a grouped
  card, OLED black), the knockout gaps and clips, their weight beside Allo at 18 and 22
  points, and the tint through `foregroundStyle` in light, dark and on the red Sign out row.
  The rasteriser runs only on iOS; Linux tests the instructions, not the pixels.
- The storage browser at run time: the treemap's drawing and labels, a tap on it, the
  breadcrumb scrolling sideways, the selection shared by the map and the list, and how it sits
  beside the hub in a wide window. Its decoding is held to the server's recorded output, and it
  has met the stub; nothing about it has run against a live server.
- Sub-session replies as Markdown and cut to a dozen lines, the card's prompt and tail cut
  likewise: how the fade looks, that opening one re-measures the row without a jump, and
  that a cut row first measured whole does not move the reader when it shrinks.
- The question card on screen: radio buttons and checkboxes, the blank under them, the
  answered card, and how VoiceOver reads a choice and its kind.

Two deliberate differences from the TypeScript, both of which were bugs there: a schedule
confirmation never says "Invalid Date" or "null", and U+0085 is trimmed as whitespace, as
the server does.
