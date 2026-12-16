# Agendum for iPad: implementation plan and handoff

This is the single source of truth for building the iPad app. It combines the reviewed plan (three blind review rounds), the agreed UI, and the mockups. Written 2026-12-16; the build runs in a local session on the owner's Mac.

## Handoff: read this first

- **Repo:** `danseely/agendum-neo` (public). Follow `AGENTS.md` exactly: XcodeGen is the source of truth, Swift 6 strict concurrency, Swift Testing, Conventional Commits.
- **Releases:** manual (`release.yml`, `workflow_dispatch`), version bump computed from commit types since the last tag. PRs are squash-merged, so the PR title is the one commit type that lands.
- **Start with PR 1** (see Phases): `refactor:`, Mac only, no iPad target yet, no Mac behaviour change. Branch from the latest `main`. This file and `docs/ipad/mockups/` can go in with PR 1.
- **Verify locally on this Mac:** `xcodegen generate`, then build and test the `AgendumNeo` scheme, and run the Mac app by hand (normal and `--demo`) before opening the PR. CI must be green.
- **Never merge without the owner's go-ahead.** Open the PR, assign `danseely`, and report back.
- **Stop and ask the owner before PR 2** about branch strategy: merge iPad PRs (2 to 4) to main as they go (each `feat(ipad):` makes the next Mac release a minor bump and shows in its notes), or keep them on a long-running `ipad` branch.
- **Before PR 3** the owner must register a GitHub OAuth App with Enable Device Flow ticked and provide the client ID.

### Decided

- Separate `AgendumPad` target, shared `Shared/` folder, Mac code stays in `AgendumNeo/`.
- Sign-in: GitHub OAuth device flow plus a classic-token option; token in the Keychain.
- iPadOS 26 minimum (the owner has not objected; confirm when convenient).
- UI: as in the mockups. Narrow windows use two-line rows (option A). Tapping a row opens the system in-app browser via `.onOpenURL(prefersInApp: true)`.

### Still open

- Branch strategy for PRs 2 to 4 (ask before PR 2).
- OAuth App client ID (needed before PR 3).
- Whether the owner's orgs restrict OAuth Apps; the token path covers them if so.

Add an iPad-only app target to the existing repo that shares the GitHub, model and sync code with the Mac app, signs in with GitHub's OAuth device flow or a pasted token instead of gh, and shows the same single inbox table using stock SwiftUI.

## Code sharing

Keep one repo and one project.yml. Add a `Shared/` folder beside the existing `AgendumNeo/` folder, which stays as the Mac app's folder so paths, entitlements and git history don't churn. Add a second app target, `AgendumPad`, that compiles `Shared/` plus a small `iPad/` folder. The Mac target compiles `AgendumNeo/` plus `Shared/` and should behave exactly as today.

About 45% of today's 2,640 lines move untouched. Roughly 65% ends up shared once the screen-state logic in `RootView` moves to Shared too; without that, the iPad shell would duplicate about 150 lines.

| Code today | Where it goes | Change needed |
| --- | --- | --- |
| `GitHubClient`, `Models`, `Queries`, `InboxOrdering`, `ReviewSectionReconciler`, `SyncStatusLabel`, `DemoData`, `Sections` | Shared | None. |
| `InboxTable` (row model and palette) | Shared | Take `InboxItemID` with it; that type lives in `RootView.swift` today. |
| `AppModel` | Shared | Injected `AuthProvider` instead of `GHCLI`; a real sign-out reset (see Sign-in). `UIFontScale` moves to Shared because `AppModel` stores it; it is unused on iPad. |
| `SyncEngine` | Shared | Same seam: it calls `GHCLI.token` and matches `GHCLIError` today. |
| `AccessRestriction` | Shared | Its copy says "GitHub CLI token" and `gh auth login`; wording depends on how you signed in. |
| `RootView`'s state switch: loading, signed out, restriction, error banner, the inbox `Table`, the toolbar, `RestrictionDisplay` | Shared view (`InboxView`) | Guard macOS-only bits: `.pointerStyle(.link)`, `NSPasteboard`, and `NSColor` in the loading screen. On Mac, keep `ListDoubleClickHandler` and the Return key exactly as they are; iPad uses `contextMenu(forSelectionType:primaryAction:)` for tap-to-open. Moving the Mac to that API is a later, separate `fix:` PR. |
| Mac wrapper: window sizing, 620-point minimum, browser-style zoom, menu bar presentation, `RestorationGuard`, `WindowResizeClamp`, `InboxWindowHeight`, `ListDoubleClickHandler`, `GHCLI` | Mac only (`AgendumNeo/`) | None beyond wrapping `InboxView`. |
| Sign-in, Keychain store, iPad app entry | iPad only | New code. |

The Mac's keyboard handling, double-click and focus depend on the table's own selection and focus state, so they stay inside `InboxView` behind `#if os(macOS)` rather than in the wrapper. The view takes the presentation (window or menu bar) and reports first-sync completion so the Mac wrapper can resize the window. The size frame stays applied before the banner insets, as today, so the Mac window's size doesn't change. `RootViewRestrictionTests` moves with the restriction logic. `AppModel` and `SyncEngine` gain a way to inject the `GitHubClient` (or its `URLSession`), because they build clients internally today and tests can't stub them otherwise.

Separate targets rather than one multiplatform target, because the two apps need different bundle IDs, Info.plist keys, entitlements and signing, and the Mac DMG build should not change when iPad settings do. A local Swift package was the other option; it would force `public` on every shared type for little gain here. Both targets keep the project-level Swift 6 settings, with no per-target concurrency overrides, so shared files compile with the same isolation on both.

## Sign-in

Offer two ways in: GitHub's OAuth device flow through a GitHub OAuth App you register, and pasting a classic personal access token. Both store the token in the Keychain. There is no client secret, so nothing secret goes into the public repo.

The device flow is the same protocol `gh auth login` uses, but it does not get the same access. `gh` is a GitHub-owned privileged app that ignores org OAuth App restrictions. A new Agendum OAuth App does not, and those restrictions are on by default for new orgs. GitHub's authorize screen shows a per-org Request button during sign-in, which is the main way to get approval; the sign-in screen should point at it.

The token option is the way into orgs that won't approve the app, with limits:

- It has to be a classic token with `repo` and `read:org`, authorised for SSO (Configure SSO) in each SAML org. Orgs can also block classic tokens.
- Fine-grained tokens (`github_pat_…`) cover a single owner, so every other org in the picker would look empty. The app warns when it sees that prefix.
- The token field is a plain `SecureField` with system paste; no programmatic pasteboard reads, and neither the token nor the device code is ever logged.

Device flow, step by step:

1. Tap Sign in with GitHub. The app posts its client ID to `github.com/login/device/code` with `Accept: application/json` and gets a short code like `WDJB-MJHT`.
2. The app shows the code with a Copy button and opens the returned `verification_uri` in Safari. Safari already has your GitHub session; the in-app browser would make you sign in again.
3. The app polls `github.com/login/oauth/access_token` at the interval from the last response, which grows on `slow_down`. It stops on `access_denied` or `expired_token`. Network errors from being backgrounded count as retryable, so polling picks up again when you switch back. Codes expire after 15 minutes.
4. The app asks GitHub for `viewer { login }` and stores the token in the Keychain under that login (`kSecClassGenericPassword`, `AfterFirstUnlockThisDeviceOnly`).
5. A 401 later goes through the provider's `invalidate`. On iPad that deletes the token and shows the signed-out screen. On Mac it does nothing, so the Mac never acts on it.

Setup on github.com: tick Enable Device Flow and leave token expiration off. Scopes are `repo` and `read:org`, as with `gh`, because OAuth Apps have no read-only scope for private repos; the sign-in screen says so plainly. The client ID being public means someone could phish with a device code under the Agendum name. That is inherent to the flow; `gh`'s ID is public too.

Sign-out and sign-in need explicit state, not just a reset list. Today the screen is inferred from `hasCompletedFirstSync`, `lastError` and an empty namespace list, so a reset either leaves a stale error behind or shows Loading forever. `AppModel` gets an `authState` (signed out, loading, signed in) that drives the screen, and finishing sign-in calls the load-and-start path directly instead of relying on `.task`, which only runs once. Sign-out stops sync and clears namespaces, snapshot, review section, cached tokens, saved namespace, restriction, error, sync time and loading flag. The signed-out and "no account" copy comes from the provider, so iPad never shows the `gh auth login` message.

Late results need guarding. `refresh()` runs a fetch outside the sync task, so stopping sync can't cancel it, and a fetch that finishes after sign-out or backgrounding would write the old account's data back. A cancelled `URLSession` request also throws `URLError.cancelled`, not `CancellationError`, so today it would show a red "cancelled" error. Fix: treat `URLError.cancelled` as cancellation, and keep a generation counter that sign-out, namespace switch and backgrounding bump; results and 401s from an older generation are dropped, so a stale 401 can't delete a fresh token. The Mac has a milder form of this bug on namespace switch today, and gets the fix too.

The pasted-token path reads the `X-OAuth-Scopes` response header and warns when `read:org` is missing, since private org memberships drop out of the namespace list without it. Every device-flow request, including the polling, sends `Accept: application/json`, and the code lifetime comes from `expires_in` rather than a fixed 15 minutes. `AuthProvider` also gets `signOut()`, which does nothing on Mac. On Mac, `invalidate` clears the cached token so a fresh `gh auth login` is picked up without relaunching.

How GitHub reports an unapproved OAuth App to the API is not documented. It might silently drop private results, which would look like an empty inbox, or return a non-SAML FORBIDDEN error, which today fails the whole fetch. Before building the banner, sign in with the app against a throwaway org (new orgs have restrictions on) and record the real responses, then design detection from what comes back.

In code, `AuthProvider` is a `Sendable` protocol with async methods: list accounts, token for account, invalidate. A small struct wraps the static `GHCLI` on Mac; a stateless Keychain-backed struct does it on iPad. This fits the existing `@MainActor` model and `GitHubClient` actor without `nonisolated(unsafe)`. v1 on iPad is one github.com account. A GitHub App was considered and rejected because it only sees repos where it is installed.

## UI on iPad (agreed 2026-12-16)

The starting point is one window showing the same three-section inbox `Table` in a `NavigationStack`, with the namespace picker and refresh in the toolbar. The owner approved this layout from the mockups ([mockups below](#mockups)), with two-line rows for narrow windows.

| Mac today | iPad starting point |
| --- | --- |
| Window auto-sizes to the row count; 620-point minimum width | Dropped. The system and Stage Manager size the window, and the table has to work in small windows. |
| One window (File > New removed) | One window: turn off multiple scenes in the Info.plist. |
| Menu bar extra | Dropped. |
| Cmd-R and zoom commands | Cmd-R kept, and it shows in the iPadOS menu bar. Zoom is replaced by Dynamic Type. |
| Double-click a row to open; Link column | Tap a row to open it in the system in-app browser, long-press for the menu (Open, Copy Link, Share). Decided: in-app browser, using SwiftUI’s stock .onOpenURL(prefersInApp: true) (iOS 26), scoped to the inbox, with no custom web view. It keeps its own cookies, so you sign in to GitHub once inside Agendum’s browser to see private PRs. The Link column is dropped on iPad because it competes with the row tap. |
| Copy Link | `ShareLink` and `UIPasteboard`. |
| 5-minute timer | Stop syncing when the app goes to the background and restart on return, which fetches straight away (guarded so launch doesn't start it twice). Pull-to-refresh if \`.refreshable\` works on an iPad \`Table\`, which needs checking; otherwise the toolbar button and Cmd-R. A network error caused by suspension should not flash a red banner. |
| `--demo` | Same, in the iPad scheme. |
| `gh` error and empty states | A signed-out screen with both sign-in options. |

Narrow windows: decided, two-line rows (option A). In compact width SwiftUI's `Table` shows only its first column, and that column is Status today, so a narrow iPad window would show only status pills. Options are a compact row layout (title, then repo and status underneath) when the size class is compact, or making Title the first column on both platforms, which would change the Mac app. iPadOS also honours a preferred minimum window size (\`.windowResizability(.contentMinSize)\` with a \`minWidth\`, around 500 points), which keeps most windows wide but doesn't rule out compact width, so a compact layout is still needed.

The Liquid Glass look comes from the current SDK and stock toolbars, so no custom styling is planned.

## Build, CI and Mac release safety

The Mac release cannot pick up the iPad app by accident, because `release.yml` builds only the `AgendumNeo` scheme for macOS. One trap: `release.yml` runs `xcodegen generate` on the whole spec, so any project.yml mistake in the iPad target breaks Mac releases too. The first PR's CI has to prove the spec generates cleanly.

- **iPad target settings.** `iOS: "26.0"` under `options.deploymentTarget`. `TARGETED_DEVICE_FAMILY: 2` at target level, because XcodeGen's iOS preset makes it universal. A generated launch screen (required for the App Store from iOS 27) and all four orientations (required for a resizable scene). Multiple scenes off needs a small committed Info.plist fragment (XcodeGen `info:` properties), because the generated-plist keys can't express it. Its own asset catalog with an iPad icon from the start.
- **Signing.** project.yml sets ad-hoc signing (`-`) and an empty team project-wide, and Xcode team picks are wiped on every `xcodegen generate`. Commit `iPad/Signing.xcconfig` containing only an optional include of a gitignored `Local.xcconfig` with your team ID, and point the iPad target's `configFiles` at it. XcodeGen fails if a `configFiles` path is missing, so the committed wrapper is what keeps CI and the Mac release working. The iPad target must not set `DEVELOPMENT_TEAM` in its own settings, or that would override the file.
- **CI.** An iPad job that builds and runs tests on a concrete iPad simulator picked at run time with `xcrun simctl list devices available`; `xcodebuild test` can't use a generic destination. Pin `runs-on: macos-26` and an Xcode version whose simulator runtime is on that image. `release.yml` is already on `macos-26` and CI is on `macos-latest`, which now resolves to macOS 26 too, so the macOS 15 reason in AGENTS.md's drift note no longer holds; say that in the note rather than quietly deleting it.
- **Tests.** Shared logic tests stay in `AgendumNeoTests`. `AgendumPadTests` covers the device-flow parser, sign-out reset and 401 handling with `URLProtocol` stubs and an in-memory token store behind the same protocol. An unsigned simulator app can't use the real Keychain (error -34018), so the iPad CI job signs ad-hoc; the real Keychain gets one hosted test, plus a check on the device.
- **Releases and commit types.** Releases are manual (`workflow_dispatch`), with the bump computed from commit types since the last tag. `feat(ipad):` commits on main make the next Mac release a minor bump, and `--generate-notes` would list iPad PRs in the Mac release notes. A label exclusion in `.github/release.yml` fixes the notes; a long-running `ipad` branch avoids both.
- **Mac smoke test.** The refactor wraps the Mac window code, so run the Mac app by hand before cutting any release that includes it.
- **AGENTS.md** gets the new folder layout, the iPad scheme, the auth seam and the signing setup in the first PR.
- **Info.plist fragment.** XcodeGen's `info:` defaults include a literal version of 1.0, so the fragment sets `CFBundleShortVersionString` to `$(MARKETING_VERSION)` and `CFBundleVersion` to `$(CURRENT_PROJECT_VERSION)`. A CI step checks the built plist with `plutil -p` for the version, the launch screen and multiple scenes off.
- **Exact iPad CI signing.** The Mac job's `CODE_SIGNING_ALLOWED=NO` must not be copied. The iPad job passes `CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO`, so simulator builds are ad-hoc signed and the Keychain works.
- **CI runs one SDK behind.** The `macos-26` image tops out at Xcode 26.6 with iOS 26.x simulators; no runner image ships Xcode 27 yet. CI pins Xcode 26.6 and an iOS 26.5 iPad simulator, so iPadOS 27 SDK behaviour is only checked on your Mac. AGENTS.md says so, and the pin gets revisited when a newer image ships. The XcodeGen version gets printed in CI, since `brew` installs whatever is current.
- **Scheme and destinations.** The `AgendumPad` scheme is declared explicitly, like the Mac one, with `--demo` as an argument that is off by default. Phase 1 ships a stub sign-in so a non-demo launch shows a placeholder. `SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD` and the visionOS equivalent are off, so Xcode doesn't offer a "Designed for iPad" Mac build next to the real Mac app.
- **Shared tests.** Tests for shared logic (sign-out, 401 handling, stale results) live in `AgendumNeoTests`, which runs on every push. `ModelTests.swift` mixes shared and Mac-only cases, so it gets split rather than shared whole. The release-notes label exclusion only works if iPad PRs are labelled, which is a manual step.

## Phases

Four PRs, each green in CI before the next. PR 2 follows PR 1 straight away, because it is the first proof that the shared code builds for iPad. iPad UI work waits until we have talked the UI through.

1. **Shared code and auth seam** (`refactor:`). Move files to `Shared/` (the Mac code stays in `AgendumNeo/`), add `AuthProvider`, the client-injection seam, `authState`, the stale-result guard, and the shared `InboxView`. Mac only, no iPad target yet. The Mac app should look and behave the same; smoke-test it by hand.
2. **Bare iPad target** (`feat(ipad):`). `AgendumPad` with its settings, signing wrapper, icon, scheme and a plain shell that shows the shared table in demo mode, plus the iPad CI job.
3. **Sign-in** (`feat(ipad):`). Starts by recording what GitHub returns for an unapproved OAuth App in a throwaway org. Then device flow, token entry, Keychain, sign-out, 401 handling, the restriction banner and tests. Needs the OAuth App client ID from you.
4. **iPad UI** (`feat(ipad):`), whatever we settle on: compact layout, toolbar, refresh, background and foreground sync, Cmd-R, Dynamic Type.

PRs are squash-merged, so each PR's title is its one commit type; that is why the refactor and the iPad target are separate PRs. A `refactor:` still makes a patch bump at the next release. PR 1 belongs on main either way so Mac fixes don't drift; the branch-or-main choice applies to PRs 2 to 4.

## Running it on your iPad

With a free Apple Account you can install the app on your iPad from Xcode on your Mac, but it stops launching after 7 days and has to be reinstalled. Nothing in this plan needs a paid capability: the Keychain, networking and the in-app browser all work under a free Personal Team.

|  | Free Apple Account | Paid Apple Developer Program |
| --- | --- | --- |
| Install on your iPad | Yes, from Xcode | Yes |
| How long an install lasts | 7 days | 1 year for development builds; TestFlight builds 90 days |
| Limits (Apple doesn't publish them; these are widely reported) | 3 apps per device, 10 App IDs per 7 days | None that matter here |
| TestFlight, App Store, CI-signed builds | No | Yes |

Setup on your Mac after PR 2 (pick your Personal Team once in Xcode's Signing settings to see its team ID, since free accounts have no membership page): put your team ID in a `Local.xcconfig` at the repo root, run `xcodegen generate`, pick the `AgendumPad` scheme, plug in the iPad and Run. The first time, turn on Developer Mode on the iPad and trust your developer profile under Settings, General, VPN & Device Management. After that, re-run weekly.

The paid-account bridge later: set the team in CI, add a signed archive step, upload to TestFlight, and add a privacy manifest (`UserDefaults` counts as a required-reason API). The bundle ID `net.danseely.AgendumPad` can stay.


## Mockups

Agreed 2026-12-16. Live canvas: [Agendum for iPad mockups](https://claude.ai/artifact/CrGpxbXD864ufZQScuWHoh). Screenshots below; the canvas HTML sources are in `mockups/source/` for reference only (they are not SwiftUI). Content is the app's `DemoData`; styling is stock iPadOS with the Mac app's status colours.

### Wide window (iPad landscape)
Same columns as the Mac minus the #number column; the number follows the title. Account picker top-left, Refresh top-right, glass toolbar buttons.

![Wide window](mockups/wide.png)

### Narrow window: option A, two-line rows (chosen)
When the horizontal size class is compact: title on line one; status pill, repo, author and number on line two.

![Narrow, option A](mockups/narrow-a-chosen.png)

### Narrow window: option B (rejected, for reference)

![Narrow, option B](mockups/narrow-b-rejected.png)

### Long-press a row
Open, Copy Link, Share. A plain tap opens the in-app browser.

![Long-press menu](mockups/long-press.png)

### Signed out

![Signed out](mockups/signed-out.png)

### Device-code sign-in

![Device code](mockups/device-code.png)

## Sources

- [Authorizing OAuth apps: device flow](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps) (GitHub Docs)
- [Choosing a membership](https://developer.apple.com/support/compare-memberships/) (Apple Developer)
- [What's new in iPadOS 27](https://developer.apple.com/wwdc26/guides/ipados/) (Apple Developer)
- [Privileged OAuth apps](https://docs.github.com/en/apps/oauth-apps/using-oauth-apps/privileged-oauth-apps) (GitHub Docs)
- [About OAuth app access restrictions](https://docs.github.com/en/organizations/managing-oauth-access-to-your-organizations-data/about-oauth-app-access-restrictions) (GitHub Docs)
- [Table](https://developer.apple.com/documentation/swiftui/table) (Apple Developer)
- [Upcoming GitHub Actions image migrations](https://github.blog/changelog/2026-05-14-github-actions-upcoming-image-migrations) (GitHub Changelog)
- [XcodeGen spec validation (missing config files)](https://github.com/yonaskolb/XcodeGen/blob/master/Sources/ProjectSpec/SpecValidation.swift) (GitHub)
- [contextMenu(forSelectionType:menu:primaryAction:)](<https://developer.apple.com/documentation/swiftui/view/contextmenu(forselectiontype:menu:primaryaction:)>) (Apple Developer)
- [TN3192: Migrating from UIRequiresFullScreen](https://developer.apple.com/documentation/technotes/tn3192-migrating-your-app-from-the-deprecated-uirequiresfullscreen-key) (Apple Developer)
- [Setting a personal access token policy for your organization](https://docs.github.com/en/organizations/managing-programmatic-access-to-your-organization/setting-a-personal-access-token-policy-for-your-organization) (GitHub Docs)
