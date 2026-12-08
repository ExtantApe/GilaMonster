# GilaMonster: plan

A free, unsigned, native Mac wrapper for Minecraft Java servers. It should be the obvious step
up from `java -jar paper.jar`, and cost about as little to run.

Open work isn't tracked here. Every open item is a task in the ops task log (D22, D26): K61 to K73 as of 2026-11-10, listed by `~/Code/ops/scripts/task.py list --owner "Minecraft: GilaMonster App"`. This file keeps the design and the decisions.

## What's out there, and where this fits

| Tool | Shape | Takeaway |
|---|---|---|
| [Pterodactyl](https://pterodactyl.io) | Web panel + Docker daemon | Great for hosts; far too heavy for one Mac |
| [Crafty Controller](https://craftycontrol.com) | Python web panel, plain Java processes | Scheduled backups and in-browser config; still a web server you babysit |
| [MCSManager](https://mcsmanager.com) | Web panel + daemons | Multi-machine; no plugin catalog |
| AMP | Paid, proprietary, Windows/Linux | Polished, but not free and not on Mac |
| A `start.sh` | One line of shell | Lean; no backups, no updates, no safety |

The panels solve *remote multi-tenant hosting*. None is a native Mac app, and none makes
plugin compatibility its central concern. GilaMonster takes those two gaps as its job. It stays
a single local app with no web server, no daemon and no container.

## Decisions

| Decision | Why |
|---|---|
| **SwiftUI + SwiftPM, zero dependencies** | Truly native and accessible; idle cost near zero; builds with just the Command Line Tools. A Tauri stack would add Rust and a web view for no gain here. |
| **macOS 14+** | `@Observable`, `.inspector`, `Table` are all solid there. |
| **The server folder stays yours** | Everything we add lives in `<server>/.gilamonster/`. Deleting it (or GilaMonster) leaves a normal server. Importing changes nothing else. |
| **The Change Queue is the core idea** | Nothing that needs a restart touches disk while the server runs. See below. |
| **No AI at runtime** | Rules are a data table with a tested sample per rule. Anything unmatched is still catalogued and grouped. "Copy report" lets a person paste it wherever they like. |
| **Unsigned, GitHub Releases only** | Ad-hoc signed; the README explains first launch. In-app "update available" notice links to the release; no self-updater. |
| **Allow for today (2026-11-23, K721)** | The owner chose "Same action, same server (Recommended)" and "Now, as part of today's push", then "It should work for all servers". One click on a session's prompt allows that kind of action on every server until local midnight. It never covers deletes, restores, world resets, removing a pack address or naming a player. Each action still checks nobody is online and refuses when that can't be told, with a notice and a record entry. A menu bar item revokes them all, and the grants are kept only in memory, so quitting clears them. |

### Owner decisions

Settled by the owner. Follow them without asking again.

| Date | Decision |
|---|---|
| 2026-11-07 | The repo lives at `ExtantApe/GilaMonster` (one word, D185; the app was renamed GilaMonster on 2026-11-23, D271 and D272), MIT, "Copyright (c) 2026 EXTANT APE". The bundle identifier stays as it was. |
| 2026-11-07 | v0.1.0 is the plugin links work only. Everything else was merged into `main` after it. |
| 2026-11-07 | Three commit messages pushed by mistake (`cb44c87`, `afd4ce8`, `b345332`) stay. No history rewrite, no force-push. A pre-push hook checks messages from now on. |
| 2026-11-07 | Plugins target Paper 26.1 and later only, so the real tests boot 26.x. 1.21.11 is only for tests that upgrade from it. |
| 2026-11-07 | One test server per session at a time, stopped when the run ends, with no copies left between runs. |
| Before 2026-11-07 | A player sees a world's map only if they can enter that world. If that can't be read reliably, they see no maps. |
| Before 2026-11-07 | The map stays open directly until the gateway ships on a real server. That server's BlueMap change is made separately. |
| Before 2026-11-07 | An exact pack can be served unchanged under its own SHA-1. The screen states both risks: it's offline while GilaMonster is closed, and New Address breaks the address. |
| Before 2026-11-07 | Real servers wait for the owner's go. The allowlist screen stays off real servers for children's and adults' groups until Stationmaster exists and GilaMonster calls it. Children's safety and privacy come first. |
| 2026-11-08 | Per-song toggles: a pack can list its songs in `songs.json`, and each recipe can leave any song out so Minecraft's own track plays. Each choice is a new build with its own SHA-1 and per-build address. A private pack that uses this stays unserved until the owner's in-game test. |
| 2026-11-08 | Plugins on upgrade: build it, after the per-song toggles. It shows the plan and asks for a yes, works only on a stopped server with a backup, and every step can be undone. Which plugins don't fit comes from Preflight's report on a throwaway copy booted on the target version, not from version metadata. Tested on throwaway copies only. |
| 2026-11-08 | The upgrade helper's logic moves into Preflight, as a command-line tool in its jar (plan, apply, restore, with JSON output), so people without GilaMonster can use it. GilaMonster keeps the screens and the test-copy boot, and calls the tool once Preflight 0.3.0 is out. Its own planning code is then removed, and the real 26.3 run happens against the tool. Done with Preflight 0.3.0 the same day. |
| 2026-11-08 | Server icons can be rotated: choices live in `<server>/server-icons/`, picking one copies it over `server-icon.png`, and nothing in the folder is ever moved or deleted. The one in use is found by its contents. Added images must be square, and are scaled to 64×64 with nearest-neighbour. A change shows after the next restart. |
| 2026-11-09 | Player browser sessions belong to Latchkey, not GilaMonster, so servers without GilaMonster get them too. When Latchkey's side is built, the links page and map gateway check sessions through its local admin API, and GilaMonster keeps no player sessions of its own. Session length is a setting from 1 to 30 days, default 1. Anything GilaMonster shows or sets stays in that range. |
| 2026-11-09 | Commands are the API. Plugins work without GilaMonster in any combination. GilaMonster sends the same commands through the console of a server it started (`<plugin> <subcommand> … --json <id>`, answered by one `ea-result <id> <json>` line), and no secret ever goes through the console: it comes in a one-time file the plugin writes and GilaMonster deletes. Screens are decided per feature. |
| 2026-11-09 | The Players page invite flow is built by hand and filled from each plugin's `describe`. It says plainly that invites from the app only work while GilaMonster is running that server. |
| 2026-11-09 | The links page and map gateway check a player's session through a file per session that Latchkey keeps, named by the cookie's hash and deleted on revoke. |
| 2026-11-07 | On a server with Usher, the Allowlist page goes through Usher (profiles, questions, change log) and never around it with raw LuckPerms or `whitelist add`; if Usher can't be reached, it refuses. Built 2026-11-10 behind Plugin commands, off by default. |
| 2026-11-10 | Built: invites through Latchkey 0.2.0 on the Allowlist page (code shown once, from Latchkey's once-file), and the links page and map gateway accepting Latchkey's session file alongside GilaMonster's own sign-in, which goes once the owner has checked the screens (T24). |
| 2026-12-08 | Built (K62): GilaMonster's own player sign-in is retired. The links page and map gateway accept only WelcomeWagon's session file (renamed from Latchkey, D197; checked against WelcomeWagon 0.7.0's source: `sessions/<sha256 of the cookie>.json`, cookie `welcomewagon_session`, still written there), with the 2026-11-09 rules: no file, an unreadable file, `expires` not after `since`, `expires` more than 30 days after `since`, or a file deleted on revoke means no entry. GilaMonster keeps no player sessions, sign-in log or sign-out of its own. An old `.gilamonster/sign-in-log.json` is left on disk, unread. Done ahead of T24 by the lead's brief; the owner's hand test of the screens is still pending, and the README and CHANGELOG say so. |
| 2026-12-08 | Known limit, recorded after the K62 security review: losing `welcomewagon.signin` doesn't end an open session. WelcomeWagon checks the permission only when it makes a link (`WelcomeWagonPlugin.java`, the `/login` registration), its periodic recheck covers the whitelist and bans only, and GilaMonster doesn't recheck it, so a session lasts until it expires (up to 30 days). Revoke, allowlist removal, a ban and `online-mode` off do end it. No check was added here, by the coordinator's direction; the README and CHANGELOG say so plainly. |
| 2026-11-09 | A session lasts one day and is extended by a day while its player is playing: at most 7 days in a row, and never past 30 days from sign-in. Latchkey's session file gains `since`, the sign-in time, and rewrites `expires` atomically when it extends. GilaMonster rereads the file rather than keeping `expires`, and refuses a file whose `expires` isn't after `since` or is more than 30 days after it. |
| 2026-11-09 | The Advisor is merged into `main` now, off by default, after one more independent review against `docs/ADVISOR-SECURITY.md`, instead of waiting for the real-data trial. The trial (Check Now on the overhauled server after its first boot) and encrypting the key file come later. |
| 2026-11-10 | The Advisor's token list is sealed with a key in the Keychain. Owner's words, through Helm: "Use Keychain because I'm going to buy the Apple Developer stuff soon and then it will be signed". Built the same day (`b9a1f87`): `key.sealed` (AES-GCM, a 256-bit key in the login Keychain), the helper never prompts and fails closed, and Allow Keychain Access on the Advisor page lets macOS ask. While GilaMonster is unsigned, macOS asks again after each rebuild. Those prompts go away once the app is signed with an Apple Developer ID (Apple Developer Program, ops N21). Switching to signing is a later step, after the owner enrolls. |
| 2026-11-10 | Served packs go only to players joining. Owner's words, through Helm: "I'm fine if an authorized player just uses the standard pack URL. It's more than I don't want a random person to hit pack and be able to download it". One address stays. A request needs the game's X-Minecraft-Username, -UUID and -Version headers, for a whitelisted player the server's own log shows connecting in the last 5 minutes or online now. Anyone else gets the same 404 as a wrong address. On by default, with a switch. The docs say headers can be faked. The app's own Check uses a one-time pass. No plugin hook was needed: Paper logs "UUID of player" on its login thread in both online and offline mode. Before this is used on a real server, a real 26.x client has to load a pack through it (owner test T28). |
| 2026-11-14 | GilaMonster holds the config for the server's tunnels and services, agnostic where possible. Owner's words, through Helm: "Make sure GilaMonster has config for the playit and any other services we had (if possible make them agnostic, but a playitt thing is fine too)." Built the same day: `.gilamonster/connections.json` with a provider (`playit`, `tailscale`, `other`), what it carries (`game`, `web`, `dns`, `access`), an on or off switch, addresses, and where its secret lives. Real addresses and secrets stay on this Mac, in that file or the Keychain, never in the repo. A missing secret shows the service as not ready. The Server lead enters the real values. |
| 2026-11-14 | The connections file also holds the web map and the website sign-in page. Owner's words, through Helm: "Does GilaMonster need to know the server map URL or the main login URL? Or... wait... yeah, because it helps issue the code in the UI after we do the account lookup". Each gets a check and a plain status. The invite code screen shows the sign-in page beside the code; with none set it says so and still shows the code. Real domains stay in local config; the README and checks use example.test. |
| 2026-11-14 | A full UX audit with a WCAG color evaluation, enforced in code. Owner's words, through Helm: "Please have them do a full UX audit while they're under the hood. ... WCAG color evaluation." Done the same day: `docs/ux-audit.md`. The palette moved to GilaMonsterCore, where `gilamonster-check` holds every pair to AA in four appearances and five kinds of color vision. |
| 2026-11-14 | Safe console access for sessions, ASAP. Owner's words, through Helm: "That should be done ASAP so they can talk and get meaningful status updates without compromising security." Built the same day: a private Unix socket plus a Keychain token, off by default; status and a redacted log; only commands on the owner's list, starting with `latchkey reload`, `save-all` and `list`; every call recorded and shown in Settings. Status gives a count of players, never names, and the log drops chat and replaces names, UUIDs and addresses, because children play on these servers. |
| 2026-11-14 | Group the sidebar. Owner's words, through Helm: "Menu are good on the left but it's such a long list. Let's make a hierarchy and group "like" things together, and then alphabetize them within the groupings." Built: Overview, then Server, Content, People, Upkeep, alphabetical within each, collapsible and remembered, badges rolled up. The Advisor sits in Upkeep. |
| 2026-11-14 | No Tailscale for the game (owner, through Helm: "We're getting rid of Tailscale for the game, not adding it"). The connections config builds playit only, plus the map and sign-in addresses, and stays open to another tunnel type later. The Tailscale check was removed the same day. |
| 2026-11-21 | Backups to MCBackups only (D250, replaces D213's WDSSD cap). Owner's words, through Simon: "Copy to MCBackups -- everything should be using that and not WDSSD or the internal Mac drive", then "MCBackups (Recommended)". Cap on MCBackups: "800 GB" (Simon chat dialog, 2026-11-21, after hearing the three play backups take about 190 GB there). Built: drive-only backups never fall back; a missing, full or capped drive skips and reports; the 20 GB free floor and the in-flight watch stop a write and remove its partial file if the drive fills, whoever filled it. GilaMonster prunes only its own backups. |
| 2026-11-15 | Backup caps (D213). Owner's words, through Simon: "Probably good for GilaMonster to keep track of backup folder size so that it can dynamically compensate. We need to set an upper limit on the amount it can store because that drive is shared", and for WDSSD, "150 GB (Recommended)". Approved rule: a cap per drive, set on the Backups page; before a backup that would pass it, prune the oldest first within D186's tiers; always keep the newest good backup and never delete the only copy; warn before the cap; if it can't make room safely, skip and say so. Also: count a `.partial` in progress, and clean up a partial left by a quit. Built in `BackupCaps.swift`, with checks in `BackupCapChecks.swift`. Pinned backups are never removed to fit a cap. |
| 2026-11-14 | Smart backups (D186). Owner's words, through Helm: "a dynamic backup system that only backs up when things actually change" and "It should be able to use multiple storage devices, so long as they're there. If they aren't it'll default to another, or try it's its local folder. Rsync might be worth considering ... Try to compress as much as you can ... worth trying and then doing a quick scratch server to see." Built: after-play timing with a minimum gap, tiered keeping, ordered storage targets with a fallback and per-server folders, and a disk guard after a drill nearly filled a disk. Stronger compression and rsync copies were tried on a throwaway server (`--trial-backups`, `docs/backup-trial.md`) and aren't adopted until the owner decides. Existing servers keep their schedule until switched. |
| 2026-11-14 | Printed invite tickets (D187): the server name, join address, code, expiry and a QR code whose link carries the code after #, printable and accessible, from Latchkey 0.5's ticket. No secrets beyond the invite's own code. Built the same day; a ticket whose join address isn't plain https, or whose link adds anything, is dropped and the code shown as before. |
| 2026-11-14 | GilaMonster publishes each pack build to the folder Caddy serves on the join host, under a long random path that changes with every build, and gives Packmule the new link and SHA-1; old builds are cleaned up once players are on the new one (D189). Built the same day. Telling Packmule came with Packmule 0.2.1's `pack set` (the Plugins lead built it on request, since commands are the API, 2026-11-09). An old build is only removed once Packmule is known to use the new link: its answer confirms the SHA-1, or the owner marks it updated by hand. |
| 2026-11-14 | Only open-licence fonts in brand work, always. Owner's words: "please only should me open license fonts. Like in general, always". SF Pro's licence only allows interface mock-ups, and the licences of other fonts bundled with macOS couldn't be confirmed. Fonts live in `brand/fonts/<family>/` with their licence text, and builders load fonts only from there. The app's own interface still uses the system font through Apple's APIs. |
| 2026-11-14 | Brand kit adopted (K628). Owner's words, through Helm: "Adopt it". Then, in this repo's chat: the tagline "A little pulp goes a long way.", Lilita One for the name and Fredoka for the tagline, a two-tone wordmark, the mark on a pistachio square on banners, the square's ring in the tagline's colour, and the tagline set to the wordmark's exact width. Every colour pair is WCAG-checked by `scripts/brand-kit.swift`. |
| 2026-11-14 | At a Mac shutdown, restart or log out, skip the quit question, stop every server with a save, and let the Mac carry on (K650). Owner's words, through Helm: "Yes, please add that to the LJ app". Built the same day: GilaMonster reads the reason on macOS's quit request ('shut', 'rest', 'rlgo', 'logo') and its power-off notice. An ordinary quit still asks. |
| 2026-11-25 | An allowlist add that differs from an existing name only in capitals (Steve when steve is listed) is refused on an offline server too, through Sheriff, never around it. Owner, via Simon: "Yes, offline too (Recommended)" (K755). |
| 2026-11-25 | A full redesign of the look, keeping the bones (K786). Owner: "we need a full UX redesign of GilaMonster. The bones are good, but the display is lacklusted and boring." After two mockup rounds he picked "B: desert base, calmed down": a basalt spine with five section beads and a trail of pages, pale sand, hairline cards and no textures except the bead band on the Allow prompt. Nothing about how servers run changes: the Allow prompts and their wording, stop and start, and backups stay as they were. Game-like is out. Every shortcut from before still works. |
| 2026-11-26 | A server is called by its server message, and the owner can change that (K824). Owner's words, in Simon's chat: "MOTD, editable (Recommended)". The name shown is the owner's own name for the server when there is one; otherwise the first line of the motd in `server.properties` with its colour and format codes removed; otherwise the folder's name, which is also used when the message is empty, only codes, longer than 40 characters or the default "A Minecraft Server". Rename… in the Overview's More menu sets the owner's name, and its **Reset to Server Message** drops it. The name is kept in GilaMonster's own settings for the server (`customName` in `.gilamonster/server.json`), never in `server.properties`, and only the motd line of that file is read for it. The folder's name stays in sight under the headline and in the window's subtitle. A name given before this change counts as the owner's. Backups and sessions still go by the stored name, which is the folder's name until the owner renames the server. |
| 2026-11-26 | The server's name shows under its icon and in the switcher, readably (K824). Owner's words, in Simon's chat: "The server name should show in the dropdown though and below it so you don't have to guess." The label under the icon takes up to two lines and breaks between words; a name that still doesn't fit keeps its whole words and ends in an ellipsis, and the whole name is in the tooltip and the VoiceOver label. Every switcher row shows the name with the folder's name small beneath it, read as "name, folder folder-name". |
| 2026-11-26 | Pixel type (K820). Owner: "Gila monster should have more pixelated but readable text. It should feel like an old video game console." Picked "Build it as shown" and "On by default". Pixel type for titles, labels, buttons and numbers, with the system font kept for wrapping text, and a setting to turn it off. The rest of the 2026-11-25 look stands: no textures beyond the bead band, and no game-style effects. |

### From the ops decision feed

Settled decisions reach this repo through `~/Code/ops/decisions/all.md` and `decisions/gilamonster.md`, read at startup and after a context summary. Acknowledged through D29 on 2026-11-10. D7 to D21 are in other areas' feeds, none in this one.

| ID | Decision | What it means here |
|---|---|---|
| D1 | Decision feeds for every area (2026-11-10) | Settled entries are acted on, not re-argued. One may be raised once, with evidence, only under `ops/rules/decision-feeds.md`. |
| D2 | Agnostic plugins, best architecture first (2026-11-10) | GilaMonster talks to plugins (Usher, Latchkey, Preflight and the rest) only through their own commands and files, never as a hard dependency, and each works without it. New capabilities are built on the right structure from the start, cutting scope rather than structure. |
| D3 | Owner steps and tests go through `ops/inbox` (2026-11-10) | New owner items go to `~/Code/ops/inbox/<ID>-<slug>.md` with a one-line note to Helm, never straight into `needs-you.md` or `tests.md`. T24, T25 and T28 went in before this. |
| D4 | Priority order (2026-11-10) | The owner set an order across all his projects. GilaMonster work serves the Minecraft server and follows that order. |
| D5 | No private repos because of CI minutes (2026-11-10) | This repo stays public. CI follows `ops/rules/actions-minutes.md`. |
| D6 | Plugin names need the owner's approval (2026-11-10) | GilaMonster uses only plugin names in `ops/plugin-names.md`. It creates no plugins of its own. Any new one would go to the owner through Helm first. |
| D22 | One task log for every open task (2026-11-10) | GilaMonster's open work is K61 to K73 in `ops/tasks/log.jsonl`, written only through `task.py`. Nothing is deleted. Moves need an ack, and closes need a reference. |
| D23 | Leads own their helpers (2026-11-10) | GilaMonster is a helper under the Minecraft Server lead and reports to it. |
| D24 | Helpers are subagents first (2026-11-10) | Helper work here runs in subagents of this session. A separate session only for long parallel work on its own branch. |
| D25 | Retire finished sessions only after handover (2026-11-10) | The GilaMonster AI Advisor, Wiki and Mac server wrapper sessions retire once their tasks are moved here and acked. |
| D26 | No separate backlogs (2026-11-10) | No "next" or "later" lists live in this repo. Each is a task with a priority and a category, and this file points at the task log. |
| D27 | Three "now" tasks at a time (2026-11-10) | Whoever works GilaMonster keeps at most three tasks in "now", takes the next when one is done, and blocks a stuck one while working the others. |
| D28 | Pause after the current task for a brief (2026-11-10) | This helper finished K47's check (no change needed: GilaMonster already speaks Usher 0.4, and passes against 0.4.1) and took nothing new. |
| D185 | GilaMonster everywhere (2026-11-14) | The product is spelled GilaMonster in the app, docs and release notes. The repo becomes GilaMonster with or after the ExtantApe transfer, which has happened. The bundle identifier and the data folder on disk keep their old names, so permissions and settings carry over. |
| D29 | Helpers hand over and bow out (2026-11-10) | The GilaMonster App helper handed everything to the Minecraft Server lead (its handoff file is in the ops repo), and every task moved. That lead now owns GilaMonster. |

## The Change Queue

Every change falls into one of two cases, decided by whether the server is running:

- **Stopped:** applied immediately (with a config history copy).
- **Running:** staged in `.gilamonster/staged/` and listed as a pending change. They are applied in the
  gap between stop and start, by a restart the user picks: *now*, *when the last player leaves*, or
  *at a set time*, with in-game countdown warnings. A daily restart can be scheduled too.

Config files have a per-file policy:

- **Staged while running:** `server.properties`, `bukkit.yml`, `spigot.yml`, `paper-*.yml`, plugin configs.
- **Locked while running:** `ops.json`, `whitelist.json`, `banned-*.json`, which the server rewrites
  itself and would clobber. The editor points at the console command instead.

If a file changes on disk after staging, `.properties` files merge key by key. Others are held back and
flagged as a conflict rather than overwriting anything.

## Settings screens

Forms are generated from the file, not from a schema that could go stale. Whatever keys the file has become rows; the control
comes from the value (true/false, number, text). A small table adds friendly titles, help, limits and sections for well-known
settings, but anything else still works with a plain label. Comments in the file become help text, which is where plugin
authors already document things.

Edits replace one value on one line, so comments and layout survive. Anything the simple reader isn't sure of (lists, inline
maps, multi-line text) is shown read-only and edited in the Full File view. Rows show "Not saved yet" and "Applies at next
restart". JSON, TOML and HOCON files use the Full File view. Each installed plugin gets its own group, discovered from its
folder, skipping data folders such as `userdata` and `lang`; folders with no installed plugin are listed separately.

## Software

`Paper` (default), `Folia`, `Purpur`, `Vanilla`, or a custom jar (Spigot and Bukkit, which can't be
downloaded directly).

- Paper and Folia use the Fill v3 API, which also supplies the **minimum Java version** and **recommended
  JVM flags** for each version. Channels: `STABLE` by default; `BETA` and `ALPHA` opt-in.
- Every download's hash is verified.
- **Same-version builds** are routine and can install automatically at the next restart.
- **Minecraft version changes** always take a backup first. **Downgrades are blocked**: a world can't be
  opened by an older version, so the route back is restoring a backup.
- Replaced jars are archived for rollback.
- **Upgrade readiness:** before changing version, check every plugin against the *target* version.

Year-based versions (`26.3`) and old ones (`1.21.11`) compare correctly.

**Java:** detects installed runtimes (`java_home`, Homebrew, SDKMAN), picks one that meets the
requirement, and can download Temurin into GilaMonster's own folder with a checksum check.

## Plugins

Reads each jar's `plugin.yml` / `paper-plugin.yml`, and tracks by plugin *name* since filenames change.
Each plugin has an editable **source**. Paste a URL and it's recognised:

| Source | Version-awareness | Evidence |
|---|---|---|
| Modrinth | Per version, exact | `game_versions` + `loaders` |
| Hangar | Per version, exact | `platformDependencies` for the platform |
| SpigotMC (via Spiget) | Per *resource*, author-maintained | `testedVersions`, so "likely" at best. Premium/external: notify only |
| GitHub Releases | Only when tags say so | `mc1.21.4`-style tags in tag, title or asset name |
| Jenkins | None up front | `lastSuccessfulBuild`, filtered by artifact pattern |
| Other site | None up front | Direct URL (ETag/Last-Modified) or page + link regex |

**Every downloaded jar gets the same final check**, whatever the source:
hash matches, `plugin.yml` declares the expected plugin name (catches the wrong artifact from a
multi-module Jenkins job), and `api-version` isn't newer than the server. This is what makes "no
metadata" sources safe to watch.

Per plugin policy: **notify** (default), **auto-install** (only with `compatible` or `likely`
evidence), or **pinned**.

Sources are auto-detected: an exact Modrinth hash match is applied. Other matches (the plugin's
website field, Hangar and Spigot name search) are only suggested.

## Upgrade safety

A world that has run on a newer Minecraft can't open on an older one, so swapping the jar back is no undo. Any Minecraft
version change or software switch therefore goes through these steps:

1. **Restore point:** a whole-folder archive, read back to prove every world's `level.dat` is inside, then pinned. It
   ignores the "back up before updates" setting. If it fails, the upgrade is held back and the server stays as it was.
2. **Decision:** the app asks you to keep or roll back until you answer, and remembers across relaunches.
3. **Roll back:** rechecks the restore point first, so a missing or damaged one refuses without changing anything. Then
   it restores server, plugins, settings and jar.
4. **Shelf:** rolling back moves the upgraded state here. It isn't a backup: it's stored apart, retention never touches
   it, and it stays until you resume or delete it. Resuming makes a fresh restore point, so you can go back and forth.

Routine builds of the same Minecraft version skip all this, since they don't change the world format. A start check also
refuses a jar whose name says it's for another version, so a restored world can't be upgraded again by accident.

## Worlds and Multiverse

The Worlds page lists worlds from disk merged with Multiverse's `worlds.yml`, and offers to install Multiverse-Core
through the normal vetted plugin path. Actions are sent as Multiverse's own console commands while the server runs.

Syntax comes from Multiverse's source:

| | 4.x | 5.x |
|---|---|---|
| `worlds.yml` | nested under `worlds:` | worlds at top level |
| Create flags | `-s`, `-t`, `-a` | `--seed`, `--world-type`, `--no-structures` |
| Modify | `mv modify set <prop> <value> <world>` | `mv modify <world> set <prop> <value>` |
| Success messages | older wording | newer wording |

`--remove-players` is only used from 5.2, the earliest tag confirmed to have it. `/mv confirm` needs the one-time code in
its prompt, so the app reads it from there. World and seed names are validated, because a newline in a console
command could run something else.

**Both world layouts are supported.** Before 26.1: `world`, `world_nether`, `world_the_end` and other worlds as top-level
folders. From 26.1: inside `<level>/dimensions/<namespace>/<key>`. The server's own worlds can't be unloaded or deleted.
Deleting any other world takes a backup first and requires typing its name.

## Backups

- Compressed `.tar.gz` with a sidecar JSON (version, build, trigger, scope, pinned).
- While running: `save-off` → `save-all flush` → wait for confirmation → archive → `save-on`, always.
- Interval schedule, retention (keep last N, and anything newer than D days), pinning, free-space check.
- Default scope is the whole server folder, jars, libraries and caches included, so a restore can start straight away, even offline. Only `.gilamonster` stays out. Restoring removes anything added since, and returns the jar and launch settings.
- Default location is beside the servers: `<servers folder>/GilaMonster/backups/<server name>/`. The path is stored when
  first used, so changing the servers folder can't lose track of backups. Renaming a server moves its folder, and servers with the same
  name get separate ones. Any other folder or external drive can be chosen instead.
- Restore: stopped only, takes a safety backup first, extracts to a temp folder, then swaps.

## Issues (the side panel)

A rule engine over console output and `logs/latest.log`:

- Built-in rules for Java, memory, ports, EULA, lag, world corruption, plugin load failures, and so on.
  Each has an explanation, steps to try and optionally a button to the relevant page.
- Users can add rules as JSON in the app's `rules/` folder.
- **Unmatched warnings and errors are still catalogued**, normalised (numbers, UUIDs and paths removed)
  so repeats group with a count, with stack traces attached.
- Plugins are identified from the `[Name]` log tag or from stack frames against each plugin's `main` package.
- Crashes add an entry with exit code and the newest crash report.
- Open / ignored / resolved state, saved per server. Copy as Markdown, or search the web by click.

## Scaling

- Several servers side by side, with port conflict checks.
- Presets (friends, community, large) that set heap, view and simulation distance, shown as staged changes.
- Warns if the heap crowds out the Mac's memory.
- Keeps the Mac awake while running. Menu bar status stays when the window is closed.
- Live CPU and memory from `proc_pidinfo`; console is a capped ring buffer.

## Design

See [brand/README.md](../brand/README.md). Rounded tiles and controls (8 and 10 point radii), an icon with every
label, shape as well as colour for state, and 3:1 outlines, in its own pastel palette:
cream and basalt surfaces, turquoise for structure, red-orange as the single bold pop of color (GilaMonster, D272 and D277).

## Deep changes

These change many files at once, so they share one engine: **scan, preview every change, make a verified restore point, apply with the
server stopped, offer undo**. If a step fails, everything is put back. Only files on a finite list are edited; anything else that mentions
a name is listed, never changed. The plan is worked out again after the server stops, because plugins save files on the way down.

**World rename:** folders (or `dimensions/` keys from 26.1), `level-name`, `level.dat`, `bukkit.yml`, `spigot.yml`, `purpur.yml`; Multiverse `worlds.yml`
keys, `read-only.legacy-world-name` (which Multiverse uses to find the folder), config and anchors; Portals, NetherPortals, Inventories groups and
folders; WorldGuard folders; Essentials spawn, warps, jails and homes; Citizens; Dynmap. The list lives in `WorldRename.knownFiles`. Plugin databases
such as CoreProtect's can't be changed, so a note says so.

**Server rename:** for a server named Riverbend Mountain, offers `riverbend-mountain`, `riverbendmountain`, `RiverbendMountain`, `riverbend_mountain`. Covers the folder, backup folder, motd, start scripts and absolute paths.
LuckPerms' `server:` value decides which permissions apply, so it's opt-in with that explanation.

**Test copies:** an APFS clone of the server on its own port, with outward-facing plugins (Discord, votes, web maps, proxies) off and outside databases flagged. The change
is applied and booted there, then reported. On success the copy is removed and the app offers to back up and proceed. Plugins can't be switched on reliably in
a running server, so **Find Which Plugin** boots the copy with half of them at a time, along with their dependencies.

**Player snapshots:** every 15 minutes of play and as players leave, copying the saved data (the server saves about every 5 minutes), including each
Multiverse-Inventories world and group. Can also pull one player out of any backup. Restoring leaves the world alone, and waits for a restart whenever the server could overwrite it.

**Player merge:** player data paths differ by version (`world/playerdata` before 26.1, `world/players/data` after). Online-mode name changes keep the UUID, so a second
profile usually comes from offline mode or a mode switch. Multiverse-Inventories keys files by *name*, so a rename can orphan them even in online mode. Inventory and position
come from the chosen side, advancements combine, stats add up, and each conflicting world or group is chosen separately.

**Cleanup:** known leftovers are preselected; orphan plugin folders and unmanaged worlds need a decision. Anything a current config mentions is left out. Items move
to `CleanedUp` beside the backups and can be brought back.

**Backup diff:** settings key by key, plugins, server jar, chunks changed per world (from region file timestamps) and each player's item changes.

**Testing limit:** tests have no Minecraft client, so no real player data exists in them. Player features are tested against generated files only.

## History and analytics

Only what leads to a decision, kept in `.gilamonster` as small append-only files, and **never sent anywhere**. Five-minute rows of TPS, MSPT, memory, CPU, players and the
longest Java pause; one row a day of world, backup and free disk sizes; a timeline of starts, crashes, updates, config changes, backups, restores, renames and lag.

**Backup drill:** unpacks a backup to a throwaway folder and boots it. Weekly when nobody's on, skipped if a plugin uses an outside database.

**Players:** failed joins explained in plain words, regulars from the logs, and leaderboards and per-player stats from Minecraft's own stats files.

## The Lab

`~/Minecraft/lab`, marked `isLab` in its profile. Wiping needs both that mark, read from disk, and that exact folder, so a server merely named `lab` is moved aside rather than deleted. The seed is a script, not bundled files: any version, nothing of Mojang's shipped. Offline mode lets bots in, so it binds to `127.0.0.1`. Saves live in `GilaMonster/rehearsals/`.

The screen is a status board: one switch and light per station, in order, each green unlocking the next. Runs are fingerprinted by version and plugin hashes, so a light goes out of date when they change. Stations: plugins (exact jars in themed groups, fresh settings), settings (optional), upgrade, fresh, new version with settings (optional). The upgrade and fresh lights are independent of each other's result, because the pair is the diagnosis.

A plugin and the plugins it requires go in one group, however long the chain, read from `depend` in a `plugin.yml` and from `dependencies` in a `paper-plugin.yml` (required unless it says `required: false`). Optional plugins don't move anything. A plugin whose required plugin isn't in the run (left out of the lab, not installed, turned off or skipped itself) isn't installed, and is reported as skipped with what it needs. A skipped plugin never turns a light red. Each group's console from its restart step, from the stop to the bot player rejoining, is kept with that group's result in `lab.json`, newest 400 lines, because the lab itself is deleted when the run ends (K804).

Rehearsal runs an upgrade path (the Lab's existing data if it's older than the target, otherwise a new seed on the current version) and then a wiped fresh install, with the same checks on each. Both always run, because the pair of results says more than either alone. It ends on the new version, so the next rehearsal has last time's data to migrate. EULA acceptance is asked for in the app, once, for the Lab and its rebuilds.

Bots make it practical: `Bot.swift` speaks just enough of the protocol to log in and stay connected, with packet numbers from Mojang's own data generator for each version.

What's been learned from real runs is in [FINDINGS.md](FINDINGS.md).

## Modules

Built-in features with an on/off switch, not a plugin system. An unsigned app loading third-party code would be a real risk, and Swift has no stable way to do it. `modules.json` stores only what's off, so anything added later starts on. A module going off hides its pages and buttons and stops its background work, and keeps its data. Lifecycle, console, plugins, software, configs, backups, issues and the Change Queue are the base and can't be turned off.

Plugin links is one: `PluginLinks.swift` lists each plugin with a link to its documentation, in the app only. It replaced a generated wiki before the first release, because tables of commands and ranks were more to maintain and more to leak than a link.

Ideas for later modules: scheduled announcements, a player whitelist manager, a Discord webhook for crashes and restarts (off by default, since it reaches outside), offsite backup targets, chunk pre-generation, a world map preview.

## Resource packs

`GilaMonster/resource-packs/`: `library/<pack>/<version>.zip` with a `pack.json`, `recipes/`, `my-changes/` and `combined/<recipe>/<sha1>.zip` with its lock file. Packs have stable ids, and recipes pin a version by hash, so an update is always a choice and never loses your ranking.

Most specific wins: My changes, then a pick for one file, then a pack for a category, then rank. Builds fix file times, order and permissions so identical inputs give an identical SHA-1. A git submodule was considered and left out: many packs aren't in git, binaries don't diff, and every user would need git. Lock files give the history that was wanted, and a GitHub source covers packs that are in git.

Zip work uses the system's `unzip` and `zip`, so there are still no dependencies. 
Serving is a separate read-only listener on loopback, with settings per server in `.gilamonster/pack-hosting.json`, not in the recipe, so an exported recipe never carries an address. It answers `GET` and `HEAD` for `/<token>/pack.zip` and `/<token>/pack.zip.sha1`, and 404 for everything else. It streams in 256 KiB pieces, allows 32 connections, drops a connection that sends nothing for 10 seconds or stalls for 60, and doesn't log addresses. It works out the build per request: `resource-pack-sha1` if `server.properties` points at this address and Packmule isn't installed, otherwise the build chosen with Serve This Build. A tunnel and Caddy aren't part of GilaMonster and haven't been tested.

### Handoff to per-world pack plugins

Packmule (called Resource Pack Butler before 0.2.0, 2026-11-09) and WorldResourcepacks are treated the same way. What GilaMonster offers either one:

- **An address per build,** `/<token>/<sha1>.zip`, which only ever gives that build. A config holding that address and its SHA-1 can't fall out of step, because publishing a new build doesn't change what the old address gives. Old builds stay reachable while their file is kept. This is what the Hosting card shows when one of these plugins is installed.
- **A stable address,** `/<token>/pack.zip`, plus `pack.zip.sha1`, a plain text file with the current hash. This one switches when you press Serve This Build, so a plugin using it has to re-read the hash.
- With a plugin named `Packmule`, `ResourcePackButler` (Packmule 0.1.x) or `WorldResourcepacks` present, enabled or not, GilaMonster refuses to write the pack settings, and warns if `server.properties` still sets a pack.

For Packmule: per-build addresses are the suggested format. A new build then means changing the address and the hash in Butler's config together.

## Later

- Login item (`SMAppService` is unreliable when unsigned).
- Remote/offsite backup targets.
- Velocity proxy networks.
- Log history scan across rotated `.log.gz` files.
- Proper YAML validation (only basic checks today, to stay dependency-free).
