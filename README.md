# x-island

**English** | [简体中文](README.zh-CN.md)

x-island is a floating status island for Codex and Antigravity on macOS. It stays compact by default and expands on hover to show account limits, token usage, and recent sessions with their models, reasoning effort, and context usage.

Codex account details, usage, and the thread index come from read-only endpoints exposed by the local `codex app-server`. Per-thread configuration comes from the latest `thread_settings_applied` event in that thread's local rollout. The profile name and avatar are fetched on demand from the Profile endpoint used by the Codex App. The authentication token stays in memory for the request and is never written to disk or logs. x-island does not parse message bodies or call endpoints that consume reset credits.

## Automatic model data updates

Open **Model scores & prices** in the island. The app reads standard USD API prices from OpenAI and Google, the local Codex `model/list` catalog, and Artificial Analysis (AA) scores without calling a model. In island settings, you can choose a refresh interval from 1 to 365 days or select **Refresh now**. The app checks at launch, on wake, and once a minute while running. A failed scheduled refresh starts the next configured interval, which survives a restart. An early manual refresh starts a new interval on success and preserves the existing schedule on failure.

The writable configuration in `~/Library/Application Support/CodexIsland/CodexConfiguration.json` stores the model catalog, official rates, AA scores, and the refresh schedule. Model availability comes from the account’s Codex catalog. Bundled rates provide defaults on first launch and fill gaps on upgrade. Failed refreshes retain the last valid data.

The former reset-announcement analysis feature has been removed. The dashboard still displays the account API’s next reset time and available reset credits; configuration updates do not create analysis threads.

## Interface Preview

### Compact

| Idle | Consuming tokens |
| :---: | :---: |
| ![x-island compact state](docs/images/ui/compact.png) | ![x-island token consumption animation](docs/images/ui/compact-consuming.png) |

### Expanded

![x-island expanded dashboard](docs/images/ui/dashboard.en.png)

> The built-in offscreen renderer uses demonstration data for limits, usage, plans, dates, and conversations.

### Model scores & prices

![AA scores and USD API prices per million tokens](docs/images/ui/model-info.en.png)

In the app, AA scores and API prices refresh automatically every **7 days** by default.

### Settings

![x-island settings panel](docs/images/ui/settings.en.png)

## Token usage

The header’s daily total combines local Codex and AGY usage. Expand **Usage** to see a shared 30-day or 48-hour chart. Each bar shows Codex as the solid base and AGY as the hollow segment above it. Hover over a bar to see both counts for that time. Hover over a Codex session’s total to see its input, cached input, output, and reasoning counts. [Usage details and pricing sources](docs/token-estimate.md)

## Install and Run

Pulling the latest source and building locally is recommended. You can also download the latest prebuilt release.

> [!IMPORTANT]
> This project is not signed with an Apple Developer ID certificate and has not been notarized by Apple. When you download the DMG directly, macOS Gatekeeper will typically warn that it cannot verify the developer or that the app may pose a security risk. Build locally using the instructions below if you want to avoid this downloaded-app verification warning.

### Recommended: Build the Latest Source Locally

Requirements: macOS 13 or later, the Swift 6 toolchain, and an installed and authenticated Codex CLI.

Clone the repository for the first time:

```bash
git clone https://github.com/daniel-weih/x-island.git
cd x-island
```

If you already have a clone, update it first:

```bash
git pull --ff-only
```

Run directly:

```bash
swift run x-island
```

Package an `.app`:

```bash
./scripts/package_app.sh
open "dist/x-island.app"
```

Package the app, DMG, and mounted-volume icon:

```bash
./scripts/package_dmg.sh
open "dist/x-island.dmg"
```

After a successful DMG build and validation, `dist` keeps only DMG files. The temporary build, staging app, previews, and other non-DMG output are removed; the packaging workspace is cleaned on success or failure. Both packaging scripts forward arguments such as `--sdk /path/to/MacOSX.sdk` to `swift build`.

In newly built disk images, double-click **Install x-island** to install or update the app in Applications. It validates the new app, quits the installed version, replaces it atomically, and opens it again. Account data and preferences are preserved. If validation or replacement fails, the previous app is kept or restored. This also avoids Finder's intermittent duplicate-name error when replacing an app by dragging it. The Applications shortcut remains available for manual installation.

After installation and opening the app, the installer exits and automatically ejects its source DMG without adding a Dock icon. Opening the same installer again only opens the installed app when its contents already match; it does not reinstall or restart that app. The image stays mounted if installation or opening the app fails, and it is never forcibly ejected while another program is using it.

Pushing an annotated `vYYYY.MM.DD` tag (or `vYYYY.MM.DD-N` for a later build that day) matching the app version runs the installer checks and builds the DMG on an Apple Silicon GitHub runner. The release uses the tag annotation as its notes and is published only after the uploaded DMG's SHA-256 matches the build output.
If a release needs to be retried, push a `release/<tag>` branch. The workflow still checks out the existing tag and leaves published assets intact.

### Download the DMG (Alternative)

**[Download DMG](https://github.com/daniel-weih/x-island/releases/latest)**

The latest published DMG supports Apple Silicon Macs running macOS 13 or later. The package uses an ad-hoc signature. If macOS blocks the first launch, Control-click the app in Finder and choose **Open**.

### Launch at Login

Launch at login can be enabled in x-island settings and is disabled by default. Once enabled, the app writes only its own launch agent under the current user's `~/Library/LaunchAgents/` directory and starts automatically from the next macOS login. The launch agent starts x-island directly, so macOS does not identify the background item as the generic `open` command. Legacy launch items are migrated automatically while preserving the enabled state. This mechanism requires neither an Apple Developer certificate nor administrator privileges. Turning it off removes only the x-island launch agent and does not affect other login items.

### AGY activity

For first-time setup, register the bundled Antigravity CLI plugin after installing x-island in Applications. On upgrade, x-island updates the previous bundled activity hook and plugin display name when it starts.

```bash
agy plugin install "/Applications/x-island.app/Contents/Resources/AgyActivityPlugin"
```

Start a new AGY session to load the plugin. The status dot pulses while Codex or AGY is executing a turn. The plugin writes only temporary local activity markers.

Codex and AGY sessions share the dashboard list. Active sessions appear first, and recent sessions are ordered by last update. Scroll to see the rest of the list.

### Development and Validation

If `codex` is not in a common executable path, specify it explicitly:

```bash
CODEX_CLI_PATH=/path/to/codex swift run
```

Run the offline checks for resources, installation, parsing, screenshots, configuration refresh and migration, runtime behavior, and packaging:

```bash
./scripts/test.sh
```

Configuration checks use offline fixtures by default. The following command checks current official pricing, the signed-in Codex catalog, and live AA scores. It exits with an error if fetching or parsing fails. An unlisted model or an explicitly null score is a valid AA result.

```bash
./scripts/test-configuration.sh --live
```

Real DMG ejection and desktop application launch checks run separately in a desktop session:

```bash
./scripts/test-installer.sh --integration
```

Ordinary checks do not launch desktop test apps. Integration launch fixtures stay under the ignored `.build/installer-launch-fixtures` directory so Finder never receives an immediately deleted application path.

Packaging also runs `--check-resources` on the built app to decode its bundled images and sounds without starting services or playing audio. Runtime resource loading uses the installed app's own paths: unavailable background images are omitted, and unavailable task sounds fall back to the system alert.

Probe the local App Server connection in read-only mode (without printing tokens, email addresses, or thread content):

```bash
swift run x-island --probe
```

Render the offscreen preview matrix for compact and expanded states, hover cards, narrow layouts, notchless displays, 1x/2x scales, and data-boundary cases:

```bash
swift run x-island --render-preview dist/previews
```

## Features

- A centered, borderless floating panel visible across all Spaces, adapted for both notched Mac displays and standard external displays
- Automatic expansion when the pointer enters the physical notch area, followed by automatic collapse after the pointer leaves both the notch and expanded panel
- Today's token increase across all locally triggered model calls in the left side of the compact island; while tokens are being consumed continuously, particles flow from the notch toward the daily-token total; the status dot is green while any thread is running and gray otherwise
- Remaining primary rate-limit percentage, next reset time, and reset-relative usage pace
- Available reset credits from `rateLimitResetCredits.availableCount`, with all expiration times available on hover
- Profile avatar and name, lifetime account tokens, and a shared Codex and AGY usage chart for the latest 30 calendar days or 48 hours
- Activation of the Codex App by clicking a non-thread area in the expanded island; the top-right actions copy a screenshot, open model scores and prices, open x-island settings, or quit x-island
- Settings for status animation, token-consumption animation, task-completion sound, color theme, interface language, target display, and launch at login; the completion sound and launch at login are disabled by default; target display defaults to automatic and can be pinned to the built-in display or any connected external display, with temporary fallback after disconnection and automatic restoration after reconnection
- The Background switch beside the color themes defaults to on and is saved independently, so any theme can keep its colors without showing the background image.
- Codex account plan, plus the compact model name (for example `5.6-Sol`), reasoning effort, and speed tier for recent Codex sessions. Running sessions appear first, with GPT and Gemini logos identifying the provider.
- Near-real-time execution state for the three most recent threads: running, idle, interrupted, or failed
- Cumulative token usage for the three most recent threads, with input, cached-input, output, and reasoning-output details on hover
- Opening a thread in the Codex App by clicking its row through the official `codex://threads/<thread-id>` deep link
- Thread list and execution state refresh every second, and limits and account statistics refresh every 5 minutes; there is no menu bar icon or manual-show entry point
- Expanding the island also refreshes limits if at least 1 minute has passed since the last refresh

> Execution state is derived from local rollout lifecycle events written by both the CLI and App, and normally updates within one second. If a Codex process exits abnormally without writing a terminal event, an unclosed task with no activity for an extended period is downgraded to **Unknown** instead of being reported as running indefinitely.

## Data Boundaries

The app launches a local `codex app-server` child process over stdio. After `initialize`, it periodically calls:

- `account/read`
- `account/rateLimits/read`
- `account/usage/read`
- `thread/list`

Configuration refresh reads pricing from `developers.openai.com` and `aistudio.google.com`, and model scores from `artificialanalysis.ai`. It uses a separate, short-lived local App Server connection for paginated `model/list` requests. It closes that connection after the refresh and never starts model inference.

All business-data calls are read-only. To obtain the Codex App profile name and avatar, x-island temporarily requests the current token from the local App Server through `getAuthStatus`, then calls the `/wham/profiles/me` endpoint used by the Codex App. The network session uses an ephemeral configuration with no cookies or disk cache; after a 401 response, the token is refreshed and the request is retried at most once. This Profile endpoint is not a public contract. If it fails, the UI falls back to **Codex User** and an initial-letter placeholder without reading the local account name or system avatar, and limits, usage, and thread status remain unaffected.

x-island also discovers local CLI/App threads, forks, and sub-agents read-only under `$CODEX_HOME/sessions` and `$CODEX_HOME/archived_sessions`, then scans the corresponding `.jsonl` files. It extracts model settings, timestamped cumulative `token_count` values, and the `task_started`, `task_complete`, `turn_aborted`, and `error` lifecycle events. Today's and hourly 48-hour usage is calculated from positive deltas after each model call, so repeated notifications are not double-counted. Token charts always use actual counts. Forks begin contributing at their own `session_meta` creation time, while sub-agents begin at their first `inter_agent_communication_metadata` activity boundary, avoiding parent history copied with rewritten timestamps.

Local rollout parsing uses a rolling in-memory cache: unchanged files only require a metadata check, appended files are parsed from the previous end offset, and hour/day boundaries trim expired buckets without rescanning the previous 30 days. Codex usage uses local records for today and combines account history with local records for earlier days. The recent-thread list, execution state, cumulative tokens, and hourly usage refresh every second; the complete local thread index refreshes every 15 seconds; limits are polled every 5 minutes; account statistics use a 5-minute cache; and profile identity uses a 15-minute cache. Child processes exit together with the app.

For Antigravity, x-island reads account information and quota windows through the installed `agy` CLI. It reads the status line first and falls back to `agy usage --json` for quotas. Token counts come from local transcript logs under `~/.gemini/antigravity-cli/brain`, session titles from `conversation_summaries.db`, and context usage from the local `conversations` databases. The optional activity plugin writes temporary session markers under `~/Library/Caches/CodexIsland/agy-activity`. On upgrade, x-island updates the bundled hook and display name of the installed plugin while preserving its registration and custom commands.

## Third-party Assets

The completion sound has an adjustable volume limit of 20% by default. It plays at the lower of the current system volume and the limit, and respects system mute. With a 20% limit, system volume at 1%, 10%, and 50% gives a completion sound at 1%, 10%, and 20% respectively. The app skips playback if it cannot verify the requested limit. The task-completion sound is “8-bit Jump 001” by EdR via Pixabay. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for its source and license details.
