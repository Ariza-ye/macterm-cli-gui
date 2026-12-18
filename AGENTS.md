# Macterm Codebase Guide

A macOS terminal emulator built with SwiftUI and libghostty. It provides a project-based sidebar, split panes, persistent sessions, remote (ssh) projects, a quick-terminal overlay, desktop widgets and a control CLI across any number of windows on one shared model.

This file is the root map: build, architecture, folders and conventions. Each area has its own `AGENTS.md` (with `CLAUDE.md` as a symlink to it) that loads when you work in that folder. Rules carry no backstory: put the rationale in the symbol's doc comment and PR. Update the doc comment whenever you change a rule.

`scripts/check-agents.py` verifies every backticked symbol and path in every `AGENTS.md` (CI job `Checks / Agents Map`). Run it after renaming or removing named symbols. `scripts/check-words.py` rejects the old word for a project outside its exceptions; always use "project" (`WRITING.md`).

## Area files

| Folder | What its `AGENTS.md` covers |
| --- | --- |
| `Macterm/App/` | windows, hotkeys, tab names and activity, password prompts, pinned tabs, desktop widgets, first-run seed, color tags, Finder services and text files, Dock menu |
| `Macterm/Views/` | tab switcher previews, window frame and sidebar persistence, capture commands |
| `Macterm/Views/Terminal/` | surface rules, copy mode, Explain Output, read-only panes, animations |
| `Macterm/Memory/` | Project Insights |
| `Macterm/Search/` | the one search engine |
| `Macterm/Server/` | the local server client, the session endpoints, local panes as v2 sessions |
| `Macterm/Remote/` | remote projects, a host's server, the roaming link's app part, one ssh connection for each host |
| `Macterm/System/` | system helpers |
| `Macterm/Protocol/` | the v2 protocol and its generated code |
| `Macterm/Control/` | the app's side of the CLI: the app actions |
| `Macterm/Intents/` | App Intents, Shortcuts, Spotlight |
| `Macterm/Palette/` | the palette, its screens, and extensions |
| `Macterm/Config/` | the ghostty config pipeline |
| `Macterm/Ghostty/` | the GhosttyKit header, bundled resources, adaptive background |
| `Macterm/Persistence/` | the GUI state, the v1 files, projects, layouts |
| `Macterm/Settings/` | Settings panes |
| `IconRenderer/` | the adaptive icon and its helper |
| `server/` | the session server: build key, macOS attribution, the roaming link |
| `scripts/` | setup, e2e, older-macOS smoke, session benchmark, the macOS VM |
| `scripts/record-demos/` | the demo clips of the website, the takes in the VM and on the desktop |
| `.github/` | CI, required checks, releases, the website |
| `MactermTests/` | unit test conventions |

## Build & Run

```bash
mise install          # Install pinned tools, including Node.js
mise run setup        # Download terminal resources and build Agent web resources
mise run web-build    # Build Agent web resources after frontend changes
mise run run          # Build and launch (debug)
mise run logs         # Stream live logs from the debug app (--release for release app)
mise run format       # Auto-fix formatting with swiftformat
mise run lint         # swiftlint
mise run test         # Run the unit test suite
mise run e2e          # Debug build + end-to-end suite against the real app
mise run build        # Release build + DMG
mise run install      # Copy the built app to /Applications
```

`format`, `lint`, `test` and `e2e` show a spinner and print output only on failure. **Always pass `--verbose`** (`mise run test --verbose`) to stream raw output.

**Debug signing and TCC permissions** (see `CONTRIBUTING.md`, "Keeping macOS permissions across Debug builds"):

- Debug builds sign ad-hoc unless git-ignored `Configs/Local.xcconfig` sets `CODE_SIGN_IDENTITY = <name>` (included via `#include?` in `Configs/Debug.xcconfig`). Ad-hoc builds change cdhash on each build, causing TCC to reject `Macterm Debug.app`. `scripts/embed-server.sh` signs the bundled server with the same identity.
- Keep `CODE_SIGN_IDENTITY` out of `settings.base` in `project.yml` (project settings override xcconfig and hide the local identity). Release sets it in `settings.configs.Release` and reads `MACTERM_CODESIGN_IDENTITY` (`scripts/build.sh`).
- Use a separate development certificate locally, never the release certificate.
- `codesign` reads the private key on every build; headless builds (`ssh`, agents) cannot answer keychain dialogs, and a locked login keychain fails with `errSecInternalComponent`. A checkout without `Configs/Local.xcconfig` signs ad-hoc. A missing named identity fails the build immediately (`No certificate matching …`) rather than falling back silently.

Macterm requires macOS 14+ and Swift 6.0+. Liquid glass and macOS 26 (Tahoe) chrome features live behind `#available` and `WindowAppearance.glassSupported`.

### The terminal core

- **"libghostty" means `ghostty-internal`**, which upstream marks unsupported. `libghostty-vt` has no surface API and is not a fallback. Treat every `ghostty_*` symbol as unstable: pin, probe and diff it.
- Git ignores build/download artifacts: `GhosttyKit.xcframework` and `Macterm/Resources/{ghostty,terminfo}` (`macterm/ghostty` fork), the bundled server (`Macterm/Resources/server/`, installed as `Contents/Resources/bin/macterm`, built from `server/`), and the frozen v1 session client (`Macterm/Resources/v1/`, zmx 0.8.1). **Run `mise run setup` in every new checkout or git worktree.** Never symlink them across checkouts or setup will skip refreshes.
- `GHOSTTYKIT_TAG` in `scripts/setup.sh` pins GhosttyKit and writes `.ghosttykit-tag` (git-ignored). Pin bumps get their own commit.
- `server/` is a fork of zmx v1.0.1; see `server/AGENTS.md` for build rules.
- If artifacts look stale, run `rm -rf GhosttyKit.xcframework Macterm/Resources/terminfo && mise run setup`.

## Architecture

```
MactermApp (SwiftUI @main)
  └─ WindowGroup                       one scene, N windows (#353)
       └─ MainWindow  ── WindowState   per window: project, tab per project, sidebar, sheets
            ├─ SidebarContent          SidebarOutline: NSOutlineView with native selection
            └─ TabContentView
                 └─ SplitTreeView      recursive
                      └─ TerminalPane
                           └─ TerminalSurface (NSViewRepresentable)
                                └─ GhosttyTerminalNSView   owned by PaneSurface, not SwiftUI
```

### Pane and PaneSurface

- **`Pane`** holds terminal identity, session and session-derived state (titles, foreground, run state, bells). It holds no view and exposes no passthrough getters to a surface.
- **`PaneSurface`** is one host's view of a `Pane`. `SurfaceRegistry.shared` owns all surfaces keyed by `(SurfaceHost, paneID)` (`SurfaceHost`: `.window(id)`, `.incubator`, `.quickTerminal`, `.widget(id)`, design 010 §5) and manages their lifecycle. Each surface owns its `GhosttyTerminalNSView`, scroll view and view UI state (search, copy mode, read-only, hover link, adaptive background, closing ghost).
- **View lifetime**: A Ghostty surface is bound to its `NSView` and `CAMetalLayer`, so SwiftUI must never recreate it across tree or tab changes. `TerminalSurface.makeNSView` returns the cached `surface.ensureScrollView()`. `dismantleNSView` is a no-op. Views die only via `PaneSurface.destroy()`, called by `SurfaceRegistry.destroySurfaces(of:)`.
- **Hosting & lookup**: `SurfaceIncubator` is a hidden window that sizes off-screen panes so `createSurface()` succeeds early. Views call `SurfaceRegistry.surface(for: pane, in: host)` using `\.paneHost` (default `.incubator`); the first real host adopts the incubator's surface. That creates only the model object — no view or client exists before `ensureNSView`. Hostless callers (CLI, intents, persistence) use `SurfaceRegistry.view(of:)` or `preferredSurface(of:)` (key window → visible window → first surface with a view).
- **Session vs view callbacks**: A `Pane` receives session events from its link (`Pane.receiveLinkEvent`, `PaneLink`) — foreground, title, marks, state, status and attention — so undrawn panes (e.g., `tab new --no-focus`, warmed background tabs) stay current in `pane list`. `Pane.connectViewCallbacks` (from `PaneSurface.ensureNSView`) wires notifications and project memory for sessionless surfaces. `TerminalSurface.configure` wires only window-dependent callbacks (focus, splits, zoom, process exit, tab titles, links, adaptive background).

### State

- **Server-owned model** (design/010): The Mac server owns projects, tabs, split trees, focus and zoom, persists `model.json` beside v1 files (`MACTERM_STATE_DIR`), and broadcasts change batches to clients. The GUI stores only per-window state (`gui-state.json`, `GUIStateStore`).
- **`AppState`** is the single `@Observable` root injected via `.environment()`. It exposes `AppState.model` (`ModelMirror`) and `AppState.writer` (`ModelWriter`). Non-model state lives in `WindowRegistry` (open/key windows, `NSWindow` map), `TabCycler` (Recent Tab cycle, switcher previews) and `LayoutFileService` (project layout files).
- **`ModelConnection`** (`Macterm/Server/`): **Requests block the main actor until reply** (`ModelConnection.send`). The server delivers the request's batch before its reply, so callers immediately see their own change (local RTT < 1 ms, issue 0223). Batches from other clients (CLI) arrive on separate main-queue turns.
- **`ModelMirror`** (`Macterm/Model/ModelMirror.swift`): Local read copy of the model (`Project`, `TerminalTab`, `SplitBranch`, `Pane`). Stable object identity across batches lets SwiftUI animate tree changes and keeps pane surfaces intact. `SplitBranch` and `TerminalTab` live in the same file with `fileprivate` setters so only the mirror mutates them. Removed panes fire `ModelMirror.onPanesRemoved`.
- **`ModelWriter`** (`Macterm/Model/ModelWriter.swift`): The sole mutator; each verb sends a design 010 §3 request. The app generates IDs and registers new `Pane`s with the mirror before sending so they retain start command and environment. Rejected requests change nothing and show a toast. All tree mutations live on the server (`server/src/model/`), never in Swift.
- **`ProjectStore`**: Ordered read view of tree projects (`Project.isTreeProject`) whose mutators send requests. v1 `projects.json` is read only during import.
- **One project type** (design/010 §11): Pinned (`alias: pinned`, `sidebar: top`), Scratch Tabs (`alias: scratch`, `sidebar: bottom`), quick terminal (`alias: quick`, `sidebar: none`, `single_tab`) and desktop widgets (`id = widget id`, `sidebar: none`, `single_tab`) are hidden projects in the same list. Branch on capabilities (`sidebar`, `singleTab`, `removable`, `alias`, `isTreeProject`, `isSelectable`, `hasFolder`). An alias is for lookup only; never test an ID or kind.
- **`TerminalTab`** holds a `SplitNode` tree plus focused and zoomed pane IDs. **`SplitNode`** (`.pane(Pane)` or `.split(SplitBranch)`) provides read-only helpers (`allPanes`, `paneFrames`, `nearestPane`, `nearestBranch`).
- **v1 import** (design/010 §8, `AppState.importV1Files`, `ModelConversion`): Runs once when the server model lacks `imported_v1`; converts `projects.json` and `workspaces_v3.json` and sends `model.import`. Never write v1 files.
- **`WindowState`** (`Macterm/App/WindowState.swift`): One per window. Holds selected project, per-project active tab (`activeTabIDs`), `showsProjectScreen`, sidebar width/visibility, and palette/sheet flags. Persisted as `WindowSnapshot`.
- **`Preferences`**: Observable `UserDefaults` wrapper. Never touch `UserDefaults.standard` in app code; tests resolve `Preferences.defaults` to a wiped side suite.

## Layout

- `Macterm/App/`: `AppState` (+ `AppState+…` extensions), `WindowState`, `WindowRegistry`, `TabCycler`, `Preferences`, `Hotkeys`, `KeyRouter`, `Responders`, `KeybindPassthrough`, `GlobalHotkeys`, `AppCommand` (`AppCommandActions`, `AppCommandMenu`, rendered from `AppCommand.allCases`), `FocusRestoration`, `Updater` (Sparkle), `FirstRunSeed`, `Tutorial`, `FinderServices`, `OpenFolder`, `TextFileDefaults`, `DockMenu`, `BellBadge`, `AdaptiveIcon…`, `PasswordPromptMonitor`, `BenchmarkControl`, `PollCadence`, `RecencyStack`.
- `Macterm/Views/`: `MainWindow`, `Sidebar…`, `SplitTreeView`, `AnimatedSplitView` (`SplitLayout`), `TerminalPane`, `TerminalSurface`, `PaneDragDrop`, `CommandPalette`, `TabSwitcherOverlay`, `QuickTerminal`, `DesktopWidgetWindows`, `SurfaceIncubator`, `QuitConfirmation`, `RemoteServerConsent`, `Toast`, `PasswordBubble`, `WindowAppearance`. `Terminal/` contains `GhosttyTerminalNSView`, `PaneSurface`, `SurfaceRegistry` and pane view helpers.
- `Macterm/Ghostty/`: `GhosttyApp`, `GhosttyCallbacks`, `ThemeResolver`, `Theme`, `AdaptiveTerminalBackground`, `AdaptiveTerminalChrome`.
- `Macterm/Model/`: `ModelMirror` (`TerminalTab`, `SplitBranch`), `ModelWriter`, `ModelConversion`, `SplitNode`, `Pane`, `Project`, `ProjectPath`, `PinnedTabs`, `ScratchTabs`, `DesktopWidget`, `ForegroundSample`, `TerminalExecutionState`, `CopyMode`, `OutputExplanation`, `PasswordPrompt`, `FileLink`, `TextFileEditor`.
- `Macterm/Persistence/`: `GUIStateStore`, `V1TabsFile` (import-only), `ProjectStore`, `LayoutFileService`, `ProjectFileStore`, `PinnedLayoutStore`, `WidgetLayoutStore`, `PasswordStore`.
- `Macterm/System/`: `ProcessInspector`, `SSHWrapper`, `OnDeviceModel`, `ProcessRunner` and system wrappers.
- `Macterm/Config/`: `MactermConfig`, `MactermConfigFile`, `GhosttyConfigSource` and ghostty key readers.
- `Macterm/Server/`: `ServerEndpoint`, `PaneSession` and local server client.
- `Macterm/Remote/`: `RemoteHosts`, `RemoteHost`, `RemoteServers`, `SSHConnections`, `SSHPrompt`, `LoginUI`, `HostCommands`.
- `Macterm/Protocol/`: `MessagePack`, `ProtocolFrame`, generated `MactermProtocol`.
- `Macterm/Link/`: roaming link packet layer.
- `Macterm/Palette/`: palette engine, `Scopes/` and `Custom/` extensions.
- `IconRenderer/`: `macterm-icon-renderer` adaptive icon helper.
- `server/`: session server + `macterm` CLI in one Zig binary (`Contents/Resources/bin/macterm`) and `server/host/` scripts.
- `extensions/`: user-installable Settings extensions.
- `Macterm/{Memory,Settings,Control,Intents,Search}/` and `scripts/`: see Area files above.
- User docs live in `macterm/website` (see `.github/AGENTS.md` for pairing feature and docs PRs).

## Tests

- Unit tests: `MactermTests/`, one `XxxTests.swift` per production type (`MactermTests/AGENTS.md`).
- E2E, smoke and benchmarks: `scripts/e2e/`, `scripts/older-macos-smoke.sh`, `scripts/session_bench.py` (`scripts/AGENTS.md`, CI checks in `.github/AGENTS.md`).
- Server tests: `server/test/*.bats` and Zig tests (`server/AGENTS.md`).

## Conventions

### Writing style

- **Write all generated text in ASD-STE100 style** (docs, website, README, CONTRIBUTING, Settings text, CLI output, errors, comments, commits, PRs).
- Use `.claude/skills/asd-ste100/` and lint Markdown with `python3 .claude/skills/asd-ste100/scripts/ste-lint.py <file>`.
- Use **Strict** mode for procedures, errors, CLI output, Settings captions and agent skills; **STE-flavored** mode for README, docs prose and PRs.
- Follow the glossary in `WRITING.md`.
- The linter checks sentence structure only, not the official ASD dictionary — never claim dictionary compliance.
- Preserve all facts, conditions, hedges, product terms, commands, keys, paths and code identifiers.

### Localization

GUI strings live in three String Catalogs: `Macterm/Localizable.xcstrings`, `Macterm/InfoPlist.xcstrings` and `Macterm/ServicesMenu.xcstrings` (Finder → Services, keyed by display title per build). Source language is English; translations are Korean (`ko`) and Simplified Chinese (`zh-Hans`). See `TRANSLATING.md` for glossaries.

- **Define GUI `String` values with `String(localized: "…")`**. SwiftUI literals (`Text("…")`, `Button("…")`) localize automatically; `Text(someString)` displays verbatim. Keep each sentence in one interpolated string — never concatenate localized fragments. Add `comment:` when meaning is ambiguous.
- **Entries are keyed by text, not comment.** When one English word has two meanings, give the second a semantic key (`String(localized: "toolbar.tabSwitcher.show", defaultValue: "Show", comment: …)`). `mise run strings` warns on mismatched comments for the same key.
- **Use `Text(verbatim:)` for non-language text** (paths, config keys, numbers, symbols).
- **Never compare, persist or parse localized strings.** Separate raw/English values for logic from localized display labels (e.g. `HotkeyRegistry.isUnbound`, `AppCommand.Category.title`).
- **Keep English-only**: CLI, protocol, agent skills, logs, `macterm tutor`, first-run seed, YAML validator errors (`macterm palette list`), ghostty config text, and text typed into or matched against pane output.
- **Never log or send `error.localizedDescription` to the CLI** (Foundation localizes its errors). Use `EnglishErrorText.describe(error)`. Custom localized errors adopt `EnglishDescribedError` (`LayoutFileError`, `CustomPaletteError`), defining each message once as `LocalizedStringResource` (`String(localized:)` for GUI, `String(english:)` for CLI). Use `BilingualMessage` when one value goes to both an alert and a log.
- **Command search matches English titles too** (`AppCommand.searchAliases` via `PaletteItem.searchAliases`), resolved once so queries like `split` work in every language.
- **Catalog sync**: `xcodebuild` does not update catalogs. Run `mise run strings` (`scripts/strings.sh`), which builds Debug, syncs `arm64` `.stringsdata` for existing Swift files via `xcstringstool sync`, and prunes unused entries in Xcode's exact format. CI enforces `mise run strings --check --no-build`.
- `LocalizationTests` verifies every entry has complete translations and matching placeholders. Tests run in English (`language: en` in `project.yml`).
- **Settings → General → Language** (`Preferences.appLanguage`) lists **System** and `AppLanguage.available` in native names. It mirrors Foundation's `AppleLanguages` in Macterm's persistent domain (never read the global domain); changes apply on next launch.

### Code style

- SwiftFormat and SwiftLint are enforced; run `mise run format`, `lint` and `test` before committing. SwiftFormat owns trailing commas. Never write `static weak var` (the tools conflict).
- Use `@MainActor @Observable` on all state classes, injected via `@Environment(AppState.self)`. Never use `@Published` or `ObservableObject`.
- Use `os.Logger` only: `private let logger = Logger(subsystem: appBundleID, category: "TypeName")` per file, with `.public` on every interpolation. Stream logs with `mise run logs`.

### Commits and PRs

- **Never add a `Co-Authored-By: Claude` trailer or any AI sign-off.**
- Subject lines explain why. Split independent changes into separate commits.
- **Squash merge only** (PR title is the squash subject). Resolve conflicts by merging `main`; never rebase.
- Edit `AGENTS.md` (`CLAUDE.md` is a symlink). Put area-specific rules in their folder's `AGENTS.md` and keep this root file under 300 lines. Merge `main` often when editing these files.

### UI principles

- **No unloading concept in GUI.** Macterm starts project shells on selection; never add an Unload command, menu item or badge. Remove ends project sessions permanently. Folder projects get their first tab on creation (`AppState.projectAdded`), so `project list` has no `loaded` field.
- **Pane dimming applies only to unfocused splits** (`unfocused-split-opacity`, `unfocused-split-fill`), never mirrors, lost remote panes or tab switcher cards. Dimmed sidebar rows are separate.
- **Use native SwiftUI and AppKit components only.** Accept native limitations rather than mimicking them. Exception: Agent transcript may use `WKWebView` with static local resources and no external requests, keeping its native renderer as fallback; header, composer, permission cards and attachment preview stay native.
- **Terminal theme colors only the terminal and window frame.** App UI (sidebar, palette, Settings, toasts, panels, badges, plus text/rows/buttons/icons inside the frame) uses system colors and materials (`.primary`–`.quaternary`, `Color.accentColor`, `Color(nsColor: .separatorColor)`, `.background`, materials) — never read `MactermTheme` in app UI. The window frame (title bar, sidebar background, pane strip, split lines) is tinted by the terminal background (`MactermTheme`) and follows adaptive background when enabled. Light/dark appearance comes from `window-theme` (default: terminal background), never adaptive tint.
- **Fixed identity colors** stay invariant across themes: `ProjectColor` and `PaletteRowStateDot` use system colors; agent logos use `AgentIcon.brandColor`.
- Gate Tahoe-only APIs with `#available(macOS 26.0, *)` and controls with `WindowAppearance.glassSupported`.
- **Settings casing**: Title Case for section headers, buttons and `AppCommand` titles; sentence case for controls.
- **Settings captions** (System Settings convention):
  - **Description** (explains one control): second `Text` in the control label with `.settingsDescription()` (dims when disabled, 2 pt `SettingsDescription.gap`). Rows without native subtitles (sliders, custom `HStack`) stack with `.settingsSecondaryText()` and the same gap.
  - **Footnote** (explains whole section): its own final row using `.settingsSecondaryText()` (also used for pane status lines).
- **Hover-revealed row controls mutate values, never view structure. Never use `.onHover`.** Drive padding, opacity and hit testing via a single Bool (e.g. `isRevealed` in `SidebarProjectHeader`); `if/else` tears down hosted row state. Source hover from `NSTrackingArea` (`RowHoverTracker`, `.activeInActiveApp`).
- **Mouse input over a pane requires an AppKit view.** `GhosttyTerminalNSView` wins hit testing, blocking SwiftUI gestures. `PaneDragSource` and `ResizeDragBand` are `NSViewRepresentable`s forwarding unowned events to `viewBeneath`. `NSHostingView` swallows hit tests even with `allowsHitTesting(false)` — override `hitTest`.

### Adding a new feature

**First ask "does ghostty already do this?" and answer the user before writing code.** Check ghostty's config reference and `ghostty.h` first; never duplicate a ghostty key in Macterm Settings. Then pick one path:

- **Ghostty key exists**: Read it live from loaded config (`Macterm/Config/AGENTS.md`) with **no Settings UI**. Put Macterm-specific defaults in `MactermConfig.defaultsBody`, never `Preferences` fallbacks. If naming the key answers the request, stop there.
- **Custom shader or fork patch fits**: Prefer that over a Swift reimplementation; add it under Settings → Animations, off by default.
- **Macterm-specific concept** (projects, per-project tabs, sidebar, layouts, windows, CLI, sessions): Build it here and follow *Adding a new setting*.

User-visible doc changes require a paired PR in `macterm/website` (`.github/AGENTS.md`).

### Adding a new action

1. Add an `AppCommand` case (Title Case title, category, optional linked `HotkeyAction`). Palette, menus and Settings render from it.
2. If bindable, add the `HotkeyAction` and default in `Hotkeys.swift`, **plus the matching `MactermKeybind` case and label** (App Intents repeats them; `MactermIntentsTests` checks parity).
3. Handle it in the appropriate `KeyResponder` in `Responders.swift`.
4. Add `HotkeysTests` coverage for new parsing or display behavior.

### Adding a new setting

Macterm settings go through `Preferences`. Ghostty-shaped settings (theme, font, palette) stay in the user's ghostty config — add no UI for them.

1. Add a `Preferences` property whose `didSet` writes `UserDefaults`.
2. Only if libghostty must reload: call `notifyConfigChanged()` in `didSet` and update `MactermConfig.regenerate()`.
3. Add UI in `Macterm/Settings/` (new panes also need a `SettingsPane` case and `SettingsView.detail` entry).

## Known Limitations

- **Local sessions do not survive Mac reboot; remote sessions do.** Every pane (project, pinned, quick terminal, widget) persists on the local server and reconnects after app quit.
- **Remote sessions require Macterm's server on the host** (auto-installed after one consent on Linux x86_64/aarch64 and macOS). Other hosts or declined consent fall back to plain ssh shells that end on disconnect. **Windows hosts are unsupported**: on empty non-255 attach failure, `HostCheck.windowsProbe` probes for `Windows_NT` (ignoring localized error text), fails with `Failure.windowsHost`, logs it, and shows `Connection Lost` without plain-shell fallback.
- **Remote sessions closed while disconnected stay on the host** (no remote reaper).
- **A second window showing the same tab** blurs its surface when the pty matches the other view's size.
- **Adaptive background inference relies on ghostty's private BGRA8 IOSurface layout** and fails closed. Program-rendered selections (e.g. helix, vim with mouse capture) remain unsupported.
- **Not Developer ID signed**: first launch requires `xattr -cr /Applications/Macterm.app` or Homebrew. The stable self-signed certificate preserves TCC grants across updates.
- **`macos-hidden = always` removes the menu bar** (Settings, Quit, About, Check for Updates become unreachable); configure Macterm preferences beforehand.
- **Desktop widgets are not in the system widget gallery** (`Macterm/App/AGENTS.md`) and do not adopt system monochrome tint when an app is focused.
- **Password prompt detection** works only where Macterm reads the prompting tty: local panes and remote panes reporting `tty_mode` (protocol level 3). It cannot see prompts behind manual `ssh` or raw-mode prompts drawing their own `*` mask.
