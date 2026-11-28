# Fork additions (iOS)

This fork adds twenty-one things on top of upstream OpenMinis. All of them are iOS-first;
the Android tree is untouched.

## 1. Agent plugins  `[T-agent-plugins]`

A plugin is a folder with a `plugin.json` that contributes tools to the agent.
Plugins live in the app-group `plugins/` directory and are bind-mounted into the
Shell Container at `/var/minis/plugins`, so a plugin's scripts are available to
the command it declares.

```
<plugins>/<plugin-id>/
  plugin.json
  forecast.py
```

```json
{
  "schemaVersion": 1,
  "id": "com.example.weather",
  "name": "Weather",
  "version": "1.0.0",
  "description": "Forecasts for the model.",
  "author": "Example",
  "tools": [
    {
      "name": "weather_forecast",
      "description": "Return the forecast for a city.",
      "command": "python3 forecast.py",
      "timeoutSeconds": 60,
      "parameters": {
        "city": { "type": "string", "description": "City name" }
      },
      "required": ["city"]
    }
  ]
}
```

* Install: Settings → Plugins → **+** → pick a `.zip` or a folder. The folder name
  must equal the manifest `id`.
* Execution: `/bin/sh -c <command>` in the Shell Container, working directory =
  the plugin folder. Arguments arrive as JSON in `$MINIS_TOOL_ARGS`; the same JSON
  is also written to the file named by `$MINIS_TOOL_ARGS_FILE` and removed after
  the call. `$MINIS_PLUGIN_ID`, `$MINIS_PLUGIN_DIR` and `$MINIS_TOOL_NAME` are set.
* Validation: id, version, tool-name syntax, parameter types (string, integer,
  number, boolean, array-of-scalar), unique names, and a refusal to shadow a
  built-in tool. A broken plugin stays visible with its error so it can be deleted.
* Source: `src/ios/Agent/Plugins/`, `src/ios/Views/Settings/PluginsManagementView.swift`.

## 2. Package-manager coverage in Rootfs Management  `[T-mirrors-more-package-managers]`

* Registry mirrors now cover **pipx, cargo, go, gem and composer** in addition to
  APK, pip and npm. Each writes the file that manager actually reads:
  `~/.config/pip/pip.conf`, `~/.cargo/config.toml` (sparse source replacement),
  `~/.config/go/env` (`GOPROXY`), `~/.gemrc`, `~/.config/composer/config.json`.
* A new **Package Managers** section probes `pip3/pipx/npm/cargo/go/gem/composer`
  in one guest call, shows each version, installs missing ones with
  `apk add --no-cache …`, and links to that manager's mirror screen.
* Turning a mirror off removes a config file Minis created instead of leaving a
  stale registry behind.

## 3. AOJIT: family-served versions are “Ready”  `[T-aojit-ready-family]`

* A module installed in the image's family (a newer build than the recorded one)
  now shows **Ready** instead of **Partial**: the runtime does serve it, with the
  unchanged code coming from the image.
* The downgrade path is gone for that case. Previously the row offered
  `apk add <pkg>=<old build>`, which replaced a healthy, newer package for a
  marginal gain and could pull dependent packages back with it.
* A failed pinned install now retries unpinned, so a mirror that has dropped the
  recorded build no longer dead-ends: the current build runs through family
  matching.
* Tests: `src/ios/MinisTests/Standalone/AOJITTests.swift`.

## 4. Always-on SSH server on port 2222  `[T-ssh-server]`

Rootfs Management → **SSH Access**. The app installs `openssh-server` once,
generates host keys, and manages **`/etc/ssh/sshd_config` — the file sshd
actually reads**. The settings screen is populated from that file, so an edit
made in the terminal shows up after **Reload from sshd_config**. Minis rewrites
only the directives it owns (at the top, because sshd takes the first value)
and preserves any line you add yourself.

* On by default, port 2222, root user. **Any password length, including an
  empty password** (no password). Empty passwords set `PermitEmptyPasswords
  yes` and clear the root shadow entry; a real password switches that off.
* **Proof it runs in the rootfs**: the daemon is started with
  `-f /etc/ssh/sshd_config` from a guest shell, and the UI shows the guest PID
  and `/proc/<pid>/cmdline` as reported inside the container. Reachability is
  still proven by reading the SSH banner off `127.0.0.1:<port>`.
* **Reachable from other apps and other devices**: `ListenAddress 0.0.0.0`
  with `AddressFamily any`; the UI shows both `ssh -p <port> root@127.0.0.1`
  and the Wi-Fi address. Password auth, empty passwords and root login are
  separate toggles mirroring `PasswordAuthentication`, `PermitEmptyPasswords`
  and `PermitRootLogin`.
* The watchdog re-probes every 20 s while the app is active and restarts after
  a failure. Foreground return restarts it; iOS suspends the whole process in
  the background, which stops the daemon with it — the UI says so.
* Restart/stop use `pkill -x sshd`, not `pkill -f <config path>`: the latter
  also matched the `/bin/sh -c` running the start script (its command line
  contains the pattern) and killed the script before it could start sshd.
* Source: `src/ios/Agent/SSH/SSHServerManager.swift`,
  `src/ios/Views/Rootfs/SSHServerView.swift`.

## 5. Terminal redesign  `[T-terminal-font-size]`, `[T-terminal-alt-key]`

* Text size is a user setting (9–28 pt): **pinch to zoom** on the terminal, or the
  toolbar text-size menu (⌘+ / ⌘-). Cell metrics are recomputed and the UIKit view
  is rebuilt for the new size while the session survives.
* A sticky **Alt/Meta** key on the accessory bar sends the ESC prefix that
  readline and vim expect.
* New Home / End / PgUp / PgDn keys for shells and pagers on a touch keyboard.
* `COLORTERM=truecolor` is exported to every guest process alongside the existing
  `TERM=xterm-256color` / `LANG=C.UTF-8`.

## 6. Hosted MCP server  `[T-mcp-host]`

The app can now act as an MCP **server** (the reverse of MCP Integrations, which
configures MCP clients). Streamable HTTP:

```
POST /mcp      JSON-RPC 2.0
GET  /health   plain status
```

Tools: `shell_execute`, `file_read`, `file_write`, `list_dir`, `app_info`. They
run in the same Shell Container as the on-device agent, so paths, bind mounts and
permissions match exactly.

* On by default, port 8099, bound for on-device clients. **Allow LAN** exposes it
  to other devices; every request except `/health` needs
  `Authorization: Bearer <token>` (32 characters, Keychain, regenerable).
* Settings → MCP Server shows the endpoint, token, a ready-to-paste client JSON
  block and a cURL smoke test.
* Source: `src/ios/Agent/MCPServer/MCPHostedServer.swift`,
  `src/ios/Views/Settings/MCPHostSettingsView.swift`.

## 7. Rate limits for stock Claude / OpenAI API keys  `[T-quota-passive-api-key]`

Upstream reports quota for an *OAuth subscription* (Pro/Max, ChatGPT) but shows
nothing at all for a plain API key: `openAIPlatform` and `anthropicPlatform` were
mapped to "only reports quota alongside replies; showing it isn't supported yet".

Both vendors publish the key's throughput limits on **every** response, a 429
included, so there is nothing to query — only something to read:

* `anthropic-ratelimit-{requests,tokens,input-tokens,output-tokens}-{limit,remaining,reset}`
  (`reset` an RFC 3339 timestamp);
* `x-ratelimit-{limit,remaining,reset}-{requests,tokens}`
  (`reset` a Go duration: `1s`, `20ms`, `6m0s`).

What that gives you:

* **A row that fills itself in.** No request of Minis's own, no polling,
  foreground-only like the rest of quota. Until the first reply the section says
  "This provider reports its rate limits alongside replies. Send a message to see
  them." and offers **no refresh button**, because there is nothing to ask.
* **Rate limits stay rate limits.** Each metric is its own `.rateLimit` pool on a
  rolling minute — `Requests 980 / 1000`, `Input tokens 39 000 / 40 000` — a kind
  that never headlines the account and never draws a percentage bar. A key at
  200-of-200 requests-per-minute is not "plenty of credit".
* **A 429 reads as rate limited**, not as an exhausted balance: remaining `0`
  with a reset still in the future is the `.rateLimited` state.
* **Two instances on one key share the pools** — the subject is the hashed
  credential, exactly as for the querying vendors.
* **Nothing is guessed.** A metric without a usable `limit`/`remaining` is
  dropped, an unrecognised metric name is dropped rather than mislabelled, and a
  subscription's `anthropic-ratelimit-unified-*` / `x-codex-*` headers are never
  read as platform limits.
* Gemini API keys move to "doesn't offer a balance or quota lookup": that API
  reports neither a balance nor rate-limit headers, so the old wording overpromised.
* Plumbing: the Anthropic API-key and manual-token `URLProtocol`s tag their
  session with `X-Minis-Quota-Instance` (a random id, resolved and stripped
  before the request leaves) because Foundation hands a `URLProtocol` nothing but
  the request; the OpenAI provider reads the headers off the response it already
  holds, in `sendMessage`, `streamMessage` and `streamRaw`.
* Source: `src/ios/Providers/Quota/QuotaAdapters.swift` (`PassiveRateLimitHeaders`,
  `AnthropicPlatformQuotaAdapter`, `OpenAIPlatformQuotaAdapter`),
  `src/ios/Providers/Quota/QuotaStore.swift` (`observeResponseHeaders`),
  `src/ios/Providers/Anthropic/OAuthHTTPClient.swift`.
* Tests: `src/ios/MinisTests/Standalone/ProviderQuotaTests.swift`.

## 8. `set_cookies` keeps SameSite, and the backup restores it  `[set-cookies-samesite]`

The browser tool documented `sameSite` as "accepted but NOT applied: HTTPCookie
has no public SameSite property key honored by WKHTTPCookieStore". That premise
was wrong — `HTTPCookiePropertyKey.sameSitePolicy` (`NSHTTPCookieSameSitePolicy`)
has been public since iOS 13, and `HTTPCookie` round-trips `lax` / `strict` /
`none`. So a Playwright / EditThisCookie export restored cookies with the right
expiry, HttpOnly and Secure but no SameSite at all.

* Every spelling real exports emit is normalised: `Lax`/`lax`, `Strict`, `None`,
  Cookie-Editor's `no_restriction` (= None), and `unspecified` (no policy stated —
  not an error). Anything else is reported back to the caller instead of being
  dropped silently.
* The policy is read back off the built `HTTPCookie`; when Foundation did not keep
  it, the result says which cookies lost it instead of implying the export was
  applied verbatim.
* `CookieBackupStore` records each live cookie's policy and writes it back on
  restore, so an ITP-evicted or session-expired login comes back with the same
  cross-site behaviour it had. Backups written before the field existed still
  decode (it is optional), and the restore log names `SameSite=` so a missing
  policy is visible.
* Source: `src/ios/Agent/BrowserUse/BrowserUseManager.swift` (`sameSitePolicy(_:)`),
  `src/ios/Agent/BrowserUse/CookieBackupStore.swift`.
* Tests: `src/ios/MinisTests/Standalone/SetCookiesSameSiteTests.swift` — the
  normaliser is extracted from the shipping source and compiled, so it cannot
  drift.

## Build note: `AIChatView.body`  `[T-ios-body-typecheck]`

The 1.16 tree did not compile at all: `AIChatView.body` failed with "the compiler
is unable to type-check this expression in reasonable time" — on `body` itself,
not on one sub-expression. The ~80-modifier chain plus every closure written
inline in it exceeded the type-checker's budget. The scene-phase handler had
already been moved out; the rest now follow it:

* `.onAppear` → `handleAppear()`, `.onDisappear` → `handleDisappear()`;
* the iPad floating-keyboard `onReceive` → `handleKeyboardFrameChange(_:)`;
* the end-of-turn auto-focus `onChange(of: vm.isProcessing)` →
  `handleProcessingChanged(_:)`, whose delayed half is
  `focusComposerAfterReplyIfAppropriate()`;
* the long `+`-concatenated log messages are built with `+=`;
* `keyboardUndocked` is no longer `private`, because its only writer now lives in
  the `AIChatView+ComposerControls.swift` extension.

Behaviour is unchanged. One latent bug in that block was fixed on the way:
`AlwaysOnController.chatAppeared(key:)` takes an optional, and the in-flight
refactor assigned `vm.draftId` (optional) to a non-optional local.

## 9. The App Group container can be missing without killing the app  `[T-appgroup-container-not-fatal]`

The app crashed on launch on device (SIGTRAP, `Minis-2026-10-29`):

```
MinisApp.init()                     MinisApp.swift:174
  SoulStore.refreshCache()          SoulStore.swift:922
    SoulStore.load()                SoulStore.swift:900
      minisAppGroupRoot             AIChatViewModel+RequestBudget.swift:424  ← trap
```

`containerURL(forSecurityApplicationGroupIdentifier:)` was force-unwrapped. That
call returns nil whenever the signature does not carry the group entitlement — a
wildcard provisioning profile silently drops App Groups — when the group is
revoked, and briefly on a fresh install. So a provisioning accident was a
startup crash with no way out for the user.

* `SharedContainerStore.containerURL` is the optional lookup;
  `fallbackContainerURL` is a private Application Support stand-in used when it
  is nil. `AIChatViewModel.appGroupContainerURL` resolves between them, so
  `minisAppGroupRoot`, `minisConfigRoot`, skills, memory and shared files all
  keep working — privately, and without appearing in iOS Files.
* `MinisApp.reportAppGroupAvailability()` states the condition once at launch, so
  "shared folders stopped showing up" has a diagnostic instead of being silent.
* The legacy `MinisShared` migration skips when there is no container instead of
  trapping; the FileProvider extension falls back too, because the system
  restarts a crashing extension in a loop.
* Provisioning: the exported profile must carry
  `com.apple.security.application-groups = [group.com.r0gueee.minis]`. The
  bundle-id rename is what made a wildcard profile drop it.
* Tests: `src/ios/MinisTests/Standalone/AppGroupFallbackTests.swift` — the store
  is compiled as shipped, and the suite fails if any app source force-unwraps a
  group lookup again.


## 10. Plugin import that works, and a marketplace  `[T-plugin-import-robust]` `[T-plugin-marketplace]`

**Import.** `Import .zip` and `Import Folder` were two menu entries deciding
what the picked item was. Picking a zip under "folder" (or the reverse) failed
with "plugin.json not found", and an item owned by another app's FileProvider
(Downloads in Files, iCloud Drive, Dropbox) was read uncoordinated — which fails
outright on providers that only materialise on demand.

* One entry, **Import File or Folder…**: `PluginStore.isZip(_:)` decides from the
  item (extension, then UTType), so the wrong pick is no longer possible.
* Reads go through `NSFileCoordinator`, with a recursive `copyTree` fallback, and
  the security scope is held for the whole copy.
* A folder already dropped into `plugins/` via Files is adopted in place instead
  of being copied onto itself.
* `install(downloadedArchive:)` is the shared entry the marketplace uses, so a
  downloaded plugin is validated by exactly the same `plugin.json` parser.

**Marketplace.** A catalogue is an https URL returning JSON — `{"plugins":[…]}`
or a bare array — so a GitHub raw file, a gist or any static host works; the fork
has no server to run. Each entry names a `.zip` in the layout the importer
accepts.

* Add/remove catalogue sources in the sheet; the default list is empty on
  purpose. A GitHub repo can also be installed with **no catalogue at all**
  (`github.com/<owner>/<repo>` → its `main`, falling back to `master`), and a
  plain `.zip` URL works too.
* A catalogue is untrusted input: `download_url` must be https, an entry's
  `sha256` must match the bytes when present, the archive is size-capped at
  40 MB, the manifest inside it is re-validated locally, and its `id` must match
  the row the user clicked (otherwise nothing is installed).
* Search over name, id, description, author and tags; installed/update state per
  row; per-source errors are shown instead of an empty list.
* Source: `src/ios/Agent/Plugins/PluginMarketplace.swift`,
  `src/ios/Views/Settings/PluginMarketplaceView.swift`,
  `src/ios/Agent/Plugins/PluginStore.swift`.
* Tests: `src/ios/MinisTests/Standalone/PluginImportTests.swift` — the extractor
  and manifest parser are compiled as shipped and run against deflated, stored,
  GitHub-wrapped and `__MACOSX`-noisy archives.

## 11. Rootfs screen no longer queues probes on every scroll  `[T-ssh-menu-hang]`

The Rootfs Management screen felt hung — most visibly around SSH. A `Section`
inside a `Form` runs `.onAppear` again every time it scrolls back into view, and
each appearance queued another guest probe (`executeCommandSync`, 10 s timeout)
plus a 3 s SSH banner check, on top of the 20 s watchdog. Scrolling up and down
piled work onto one container faster than it drained.

* The SSH section uses `.task` (cancelled when it leaves) and
  `SSHServerManager.kickFromAppearance`, rate-limited to one kick per 30 s.
  Appearing is not evidence that anything changed; the watchdog and the user's
  Refresh / Restart buttons are not rate-limited.
* `verifyOrRestart` is single-flight: without it, the watchdog crossing an
  appearance kick could restart the daemon on already-stale evidence.
* The package-manager probe is rate-limited the same way (`refresh(force:)`),
  with the post-install re-probe passing `force: true` so it is never swallowed.

## Building this fork

**Building the IPA is a CI job, not a local one.** Push to `main` on
`R0GUEEE/OpenMinis` and the **Build iOS IPA** workflow runs on the pushed commit:

```sh
git push fork main
gh run list --repo R0GUEEE/OpenMinis --workflow "Build iOS IPA" --limit 1
gh run watch <run-id> --repo R0GUEEE/OpenMinis
gh run download <run-id> --repo R0GUEEE/OpenMinis -n ios-ipa   # OpenMinis-unsigned.ipa
```

Without signing secrets the workflow produces an **unsigned** IPA (useful for
verifying the build). A signed development IPA needs `xcodebuild archive` +
`-exportArchive` on a Mac with the team's certificate and
`build/ExportOptions.plist` (team `V5GXMU3HC2`, method `development`); that takes
~2 h here because Release builds the whole app module in one whole-module
`swift-frontend`.

Two project settings matter for CI and are easy to get wrong:

* `IPHONEOS_DEPLOYMENT_TARGET` must stay an explicit value. Using
  `$(RECOMMENDED_IPHONEOS_DEPLOYMENT_TARGET)` makes the minimum follow the Xcode
  version — 16.x locally, **15.0 on the runner** — and `MinisFileProvider` then
  fails on iOS 16 APIs (`NSFileProviderRequest` and friends).
* The App Group entitlement must be in the profile, not just the entitlements
  files (see item 9).

The normal first-build steps from `BUILDING.md` apply for local work. On this
machine the toolchain needed one extra piece for the iSH VDSO:

```sh
brew install ninja llvm lld libarchive pkg-config go meson
export PATH="/opt/homebrew/opt/lld/bin:/opt/homebrew/opt/llvm/bin:$PATH"
./deps/build_lame.sh && ./deps/build_ffmpeg.sh && ./deps/build_ish.sh
./deps/prepare_alpine_rootfs.sh
GOTOOLCHAIN=go1.25.5 ./deps/build_rclone_ios.sh   # Go 1.27 breaks rclone's json lib
xcodebuild -project src/ios/Minis.xcodeproj -scheme Minis \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## 12. Plugin manifests v2: declared env, user settings, and the export fix  `[T-plugins-v2]`

`plugin.json` gained two fields (schemaVersion 2; a manifest that says `1` still
loads and behaves exactly as before):

```json
{
  "schemaVersion": 2,
  "env": { "WEATHER_UNITS": "metric" },
  "settings": [
    { "key": "API_KEY", "title": "API key", "description": "From example.com.", "default": "", "secret": true }
  ],
  "tools": []
}
```

* `env` — literal `KEY=VALUE` pairs exported to every tool command. Names are
  validated (`[A-Za-z_][A-Za-z0-9_]*`, max 32 variables, 4 KB per value) and the
  `MINIS_` prefix is reserved, so a manifest cannot forge another plugin's
  identity or its own arguments.
* `settings` — values the user fills in on the plugin's detail screen. Each one
  is exported as `MINIS_SETTING_<KEY>`; while it is still empty the companion
  `MINIS_SETTING_<KEY>_UNRESOLVED=1` is exported too, so a command can answer
  "configure this in Settings" instead of failing on a blank credential.
  Stored per plugin in `UserDefaults` (`minis.plugins.settings.<id>`), never in
  `plugin.json`, and removed with the plugin.

The companion fix matters more than either field: the runner assigned
`MINIS_PLUGIN_DIR`, `MINIS_TOOL_ARGS`, … as **plain shell variables**, which a
POSIX shell does not pass to the `exec /bin/sh -c` child. Every plugin command
therefore saw an empty environment, and the documented argument contract did not
work at all. They are exported now.

## 13. Skill marketplace  `[T-skill-marketplace]`

Skills → **+** → *Skill Marketplace*. A marketplace is any https URL serving a
JSON catalogue; several can be added and their entries are merged, so the
catalogue expands without an app update.

```json
{
  "skills": [
    {
      "id": "pdf-tools",
      "name": "PDF Tools",
      "description": "Extract, merge and OCR PDFs.",
      "url": "https://github.com/OpenMinis/MinisSkills/blob/main/skills/pdf/SKILL.md",
      "version": "1.2.0",
      "tags": ["documents"]
    }
  ]
}
```

`url` may be a GitHub blob/tree URL or a raw URL. Installation goes through the
existing SKILL.md importer, so the marketplace cannot write anything the manual
importer would have rejected. Duplicate ids keep the higher `version`; a
malformed entry is dropped instead of failing the whole catalogue; only https is
accepted.

## 14. OpenCode as a native local server  `[T-opencode-native-server]`

Settings → Advanced Developer → **OpenCode Server**. Minis manages the process:

* finds the CLI (`PATH`, then the official installer's directory) and can run
  the installer itself;
* launches `opencode serve` on `127.0.0.1:<port>` with a per-install random
  password kept in the Keychain, logging to `/var/log/minis-opencode.log`;
* proves it works by calling `/api/info` — the launcher exits immediately by
  design, so an exit code proves nothing;
* stops the whole process family (the leader alone leaves the port and its
  SQLite lock behind, which makes the next start fail with "Storage is in use");
* re-probes every 20 s while the app runs and restarts a server that died.

The agent gets two tools while the service is enabled:

| tool | effect |
|---|---|
| `opencode_status` | status, version, port, log tail; `action` = `start` / `stop` / `restart` |
| `opencode_task` | create or continue a session, prompt it, wait for the answer |

Sessions live in the server, so `opencode_task` with a `session` id continues the
same conversation. iOS suspends the whole app — and the server with it — so
"always on" means "while Minis is running".

## 15. Advanced Developer settings  `[T-advanced-developer]`

Settings → **Advanced Developer**. Two halves:

* **Container snapshot** — kernel, distribution, shell, package count, disk,
  memory, process count and uptime, read from the guest (`uname`, `/proc`, `apk`,
  `df`), not from cached state.
* **Linux system** — hostname (+ `/etc/hosts`), DNS resolvers, timezone, apk
  repositories and a login-shell snippet at `/etc/profile.d/minis-dev.sh`. Every
  field is validated before it reaches a root-owned file (a hostname with a `;`
  is a rejected hostname, not a command), nothing is written until Apply, and
  each Apply reports the container's own output. The screen also installs a
  developer toolchain (git, curl, ripgrep, jq, bash, nano, less, ssh) and links
  to tool visibility, environment variables, the config audit and the logs.

## 16. AOJIT reports what the runtime is actually doing  `[T-aojit-report-size]`

* `+aojitStatusReport` asks `jit_describe` for its size, grows and retries, and
  NUL-terminates the buffer. It used to truncate at a fixed 16 KB — a truncated
  report silently drops module rows, so coverage looked fine while being wrong.
* `+applyAOJIT` logs accepted vs **REFUSED**, and the settings section parses the
  runtime's own `AOT: on|off` line, warning when the toggle is on and the
  runtime disagrees. Previously every row showed green while AOT did nothing.
* `refresh()` carries a generation token (overlapping probes cannot publish a
  stale map) and builds its states dictionary with an explicit loop:
  `Dictionary(uniqueKeysWithValues:)` **trapped** on a duplicated catalogue row,
  which is exactly what adding an image produces.
* Each run persists a validation snapshot (ready/mismatch counts, abi, runtime
  mode, report head) and the section shows when it was taken.
* `AOJITShellStats` warns once when a non-empty report no longer matches the
  parser, instead of logging `blocks=+0` forever.

## 17. "Recently Used" in the model picker  `[T-picker-recents]`

The picker is sorted for *finding* a model you have never used, which is the
wrong order for the one you keep coming back to. The last five models picked
**by hand** — a tap in the picker; group binds, automatic fallback and the
agent's own `model_choice` are not choices the user made for this session — now
sit at the top under *Recently Used*, most recent first, with a Clear action.

Stored as entry ids in `UserDefaults` (`modelPicker.recentEntryIds`), resolved
against the live store on every open, so a removed provider or a renamed entry
simply drops out instead of leaving a broken row. Hidden while searching and in
multi-select mode, where it would compete with the answer.

## 18. Crop screen for the picture  `[T-avatar-crop]`

Picking a photo for the assistant now opens a crop sheet: a circular viewport
with pinch-zoom and drag, then *Use Photo*. The crop is rendered from the
original image with `UIGraphicsImageRenderer` — not a screenshot of the preview —
capped at 1024 px, and the drag offset is clamped so a transparent corner can
never be saved. Previously a portrait photo was stored whole and then clipped by
the avatar view, which kept the middle band of a face with no way to choose.

## 19. Vietnamese  `[T-locale-vi]`

`vi` is a first-class language: the permission strings, the picker entry
(*Tiếng Việt*), `CFBundleLocalizations`, the pbxproj variant group, and 3,049 of
the catalog's 3,158 keys translated. The remaining 109 are product names,
symbols, format-only keys and 18 entries the catalog has never had a
`localizations` block for; they fall back to English at runtime.

Added with the repository's own tooling (`scripts/register_locale.py`,
`scripts/add_locale.py`), which splices the catalog instead of re-serialising it
and asserts that every pre-existing locale stays byte-identical.

## 20. GitHub repositories as plugin-marketplace sources  `[T-plugin-marketplace-github]`

Plugins → Manage → **Marketplace** → **Add Source…** now accepts a repository,
not only a JSON catalogue. Every shape a person pastes works:

```
github.com/<owner>/<repo>
github.com/<owner>/<repo>/tree/<branch>/<folder>
github.com/<owner>/<repo>/blob/<branch>/plugins.json
raw.githubusercontent.com/<owner>/<repo>/<branch>/plugins.json
```

Resolution is three tiers, cheapest first:

1. **A file URL** (`/blob/…`, `raw.…`) is the catalogue — used as-is.
2. **A conventional catalogue** in the repository or the folder the URL points
   at (`plugins.json`, `plugin-marketplace.json`, `marketplace.json`,
   `catalog.json`, `catalogue.json`, `index.json`, `plugins/index.json`) —
   probed on the URL's branch, or on the default branch the API reports.
3. **The repository tree**, read ONCE via the git-trees API: every directory
   containing a `plugin.json` becomes an entry (id = folder name, author =
   owner, link = the folder on GitHub). The download is the repository zip and
   a new `subdirectory` field tells the installer which folder is the plugin,
   validated as a relative path so a catalogue cannot escape the archive.

A repository source is resolved **before** it is stored, so a typo or a
repository with nothing in it fails with a message instead of leaving a
permanently empty list. Results are cached for ten minutes (unauthenticated
GitHub allows 60 requests/hour per IP, and a 403 says exactly that rather than
looking like a broken catalogue).

The install path also stopped assuming a catalogue's id: a discovered entry is
named after its folder, so its id is a location, not a promise — only entries
that came from a declared catalogue are checked against the installed manifest's
id, and an entry installed from a repository archive is reported with the id the
manifest actually has.

## 21. Nightly-port batch: list search mode, Mark All as Read, Ctrl+Return  `[T-chat-list-search-mode]` `[T-ios-mark-all-read]` `[T-ios-ctrl-enter]`

Three items from the newest nightly notes that the public tree did not have:

* **Two ways to search the chat list** — long-press the search button: *Quick
  Filter* (titles and the last message preview, answered from memory, no debounce
  and no database) or *Full Text Search* (every message, via `ChatStore`).
  Persisted in `chatList.searchMode`, default Full Text, i.e. the old behaviour.
  Both honour the existing keyword rules (multi-term OR) and still pull a
  matching folder's members in with it.
* **Mark All as Read** — the home toolbar menu clears the `.unread` badge on
  every session at once. Only `.unread` is cleared: `.paused` means the agent
  really is suspended and still needs resuming.
* **Ctrl+Return** sends (or newlines) exactly as Return does, following the
  Return-key setting, so a hardware keyboard user is not forced onto Cmd+Return.

Not ported, and why: home-screen widgets and anonymous usage statistics need
product decisions and surfaces this fork does not have; "every avatar is now
round" contradicts `SoulIconSourceTests` (the fork deliberately moved to a
rounded rect); the glass top bars and the compaction-Retry affordance are design
and message-list work rather than a setting.
