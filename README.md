<img src="brand/icon-1024.png" width="128" alt="GilaMonster's icon: a pixel-art Gila monster.">

# GilaMonster

A free, native Mac app for running a Minecraft Java server. It's the easy step up from
`java -jar paper.jar`: about 40 MB and no measurable CPU at idle, with no web panel, daemon or container.

> **Status: early.** Works against real APIs and real plugin downloads, but it's young. Keep your own
> backups of anything you can't replace until it has more miles on it. The players' page now takes only
> WelcomeWagon's sign-in (K62). The owner hasn't hand-tested 0.8.0 yet: that change (T24), the pack gate, the
> console tiers and the console paste sheet were checked only by the self-test and stand-in servers.

Not affiliated with Mojang or Microsoft.

## What it does

- **Runs your server**: start, stop, a real console with history (paste up to 50 lines and they go one at a time,
  half a second apart, after you've seen every line; a stop or restart line goes last, and your own next command
  waits for the block, though a session's or GilaMonster's own command can land between two lines), CPU and memory, automatic restart after a
  crash (with a limit, so it can't loop), and keeps your Mac awake while running. Quitting asks first. When the Mac
  shuts down, restarts or logs out, it doesn't ask: it stops every server with a save and lets the Mac carry on.
  Opening GilaMonster starts nothing, even a server that was running when it quit, unless that server's **Start when
  GilaMonster opens** box (Launch page) is on. It's off for every server until you turn it on.
- **Keeps servers together**: on first launch it offers to create `~/Minecraft`, or to use another or an existing
  folder (changeable in Settings). Add Server lists what's there, and new servers are created there.
- **Uses your existing server**: pick one from the list, or point it at a folder. It detects the software, version, and the memory and
  flags in your start script. Everything it adds goes in `.gilamonster/`; your files aren't touched. Delete that
  folder and you have a normal server again. Works with servers from before Minecraft 26 and after.
- **Keeps server software current**: Paper (recommended), Folia, Purpur, Vanilla, or your own jar. Hashes are
  checked, and it uses the Java version and flags Paper recommends for that exact Minecraft version.
- **Knows which plugins fit**: each plugin has a source you can edit (Modrinth, Hangar, SpigotMC, GitHub
  Releases, Jenkins, or any web address). Releases tagged for another Minecraft version are skipped, and every
  download is checked before it replaces anything.
- **Settings screens built from your files**: `server.properties`, Bukkit, Spigot, Paper and every installed plugin's
  config get a form generated from the file itself, so they can't go out of date and new plugins just work. Comments become
  help text, and edits change only that line. Ops, allowlist and bans have their own screen.
- **Never changes a running server underneath its players**: edits wait for a restart you choose: now, when
  the last player leaves, or at a set time with in-game warnings.
- **Protects you on upgrades**: see below.
- **Manages worlds with Multiverse-Core**: create, import, load, unload, copy and delete worlds from the app.
- **Backs up when the world has changed**: after people have played, once the server has been empty for 10
  minutes; during a session longer than six hours; and at most once a day when it changes with nobody on. Never two
  within an hour. It keeps everything from the last day, then one a day for a week, then one a week for eight weeks,
  and never deletes a pinned backup or the server's first one. Each routine backup goes to the first storage on your
  list that's connected and has room, then to the server's own folder (`GilaMonster/backups/<server>/` beside your servers, or one you choose), and every
  backup shows where it lives.
  A backup folder you choose inside the server folder is left out of the server's backups, and so is everything
  GilaMonster keeps in it: older backups, the Shelf, player snapshots, merged player files, marked test copies and
  Clean Up's holding area. That holding area can hold plugin jars and configs you moved out with Clean Up, so those
  aren't in the server's backups either. Anything else in that folder, a world anywhere in it, or a test copy without
  its mark makes backups refuse and name it. The server folder itself can't be the backup folder.
  Backups and test restores never fill a disk: each one first checks it would leave 20 GB free. A drive you share with other things can have a **backup cap** (Backups, Space on each drive). Before a backup would pass it, the oldest backups there are removed first, never a pinned one, the newest, the first or another server's. If that isn't enough, the backup goes elsewhere or is skipped, and you're told. It warns at 85%. A backup cut short by a quit leaves no partial file behind. With the backup folder on an external drive, **Back up only to** that drive skips each backup while it's unplugged or full, with a warning, and never writes to another drive or the Mac's disk instead. Servers set up before this keep their old schedule until you switch. Saving is paused while it runs, and
  a whole-folder restore comes back exactly as it was and ready to start, even offline.
- **Tries changes on a test copy first**: clones the server, applies an upgrade, plugin update or rename there, boots it and reports back, with
  nothing reaching the real server. If a plugin is the problem, it can find which one.
- **Switches off plugins that won't start on a new version**, using Preflight's upgrade tool
  ([`preflight-upgrade`](https://github.com/ExtantApe/Preflight/blob/main/docs/upgrade.md), downloaded once and checked against a
  pinned SHA-256; it needs Java 25, and works for Paper only). Check with Preflight copies the server with saving paused, and the tool
  boots the copy on the new version. It lists the plugins that didn't load, didn't start or failed a critical check, plus everything
  that needs them. Warnings, and plugins that couldn't be checked in the copy, are only listed. Never-off rules and things to check by hand live in
  `plugins/Preflight/upgrade/rules.json`, the tool's own file, so they work without GilaMonster too. If a never-off plugin would have to go,
  the plan says to wait. Switching off happens only after you confirm, only while the server is stopped, and only after GilaMonster's
  verified whole-server restore point; the tool keeps its own copy of the jars too. Each plugin can be switched back on from the
  Software page. A pass means a plugin starts, not that it works.
- **Rotates server icons**: keep icons in the server's `server-icons` folder and pick one from the Overview's ••• menu (Server Icon…). It's copied over `server-icon.png`, which Minecraft reads at the next start. Added images must be square, and are scaled to 64×64 with nearest-neighbour so pixel art stays sharp. Nothing in the folder is moved or deleted, and an icon in use that isn't in the folder yet is saved there first.
- **Renames deeply**: a world or the whole server, across known config files, with a preview, a restore point and undo.
- **Looks after players**: inventory snapshots every 15 minutes of play, per world with Multiverse-Inventories, restored without touching the world. Merges
  duplicate profiles, and shows who was on and when.
- **Compares backups**: settings, plugins, chunks and player inventories, between any two.
- **Cleans up old servers**: finds leftovers and moves them aside, where they can be brought back.
- **Watches health**: TPS, low disk warnings, and a check that friends can connect.
- **Explains problems**: warnings and errors are catalogued in a side panel, grouped and counted, with
  suggestions for common ones. It's all built-in rules: no AI, and nothing leaves your Mac unless you click.

## Your server stays yours

**No telemetry, no analytics, no accounts.** Everything GilaMonster measures stays on your Mac. It only goes online to
do something you can see: checking for server, plugin and Java updates, and looking for a new GilaMonster release (which you can turn off in Settings).
A few things happen only when you click them, such as the connection check and web searches for an error, and they say what they share.

## Upgrades can't quietly break your server

Changing Minecraft version can't be undone just by swapping the jar back, because a world that has run on a
newer version won't open on an older one. So any version change or software switch works like this:

1. **Restore point.** The whole server is archived, then read back to prove every world is inside. This isn't
   optional. If it fails, the upgrade doesn't happen and nothing changes.
2. **You try it.** GilaMonster asks whether to keep the upgrade, and holds on to the restore point until you say.
3. **Roll back in one step**, if you need to: server, plugins, settings and jar all return to how they were.
4. **The upgraded state isn't thrown away.** It moves to the **Shelf**, which is separate from backups:
   retention leaves it alone, and you can resume that upgrade later, for example once a plugin has caught up.

Before upgrading, **Check Plugins** on the Software page shows which plugins have a release for the target version.

## The Lab: rehearse before you upgrade

The Lab tests your plugins and rehearses upgrades on a practice server called `lab`, in `~/Minecraft/lab`,
with its own worlds and bot players that really join and hold items. It only listens on your Mac. Each run builds the lab
from scratch and deletes it when the run ends, whether it passed, failed or was stopped (decided 2026-11-16). The results and
the report stay. A lab left behind by a quit or crash is deleted the next time GilaMonster opens, but only if it's GilaMonster's
own lab folder and it isn't running. A folder called `lab` that GilaMonster didn't make is never touched.

Each server has a **Lab** page, under Server in the sidebar. Tick the checks you want, pick a version to upgrade to, and
click **Run Checks**. They run in order, and a green light unlocks the check below it. A check that's still locked when its
turn comes is skipped and says why. Optional checks start unticked, and a red light offers **Continue Anyway** and a next
step. The chevron on each row shows what was checked. The Software page shows one line about the last run, with a link
to the Lab page.

Tick **Keep a copy of the lab after the next run** to save that run's lab just before it's deleted, under a readable name
like `2026-11-03_20-15_paper-1.21.11-build132_before-26-upgrade.tar.gz`. During a run, **Keep This Lab** does the same for
the lab that's running. Nothing is kept otherwise.

1. **Plugins load:** your version and exact jars, added a few at a time in groups by theme, with fresh settings, so a failure names its group.
2. **Your plugin settings** (optional): the same plugins with your real settings, so a plugin problem and a settings problem are different answers.
3. **Upgrade:** a lab seeded on your current version, then moved to the new one with updated plugins.
4. **Fresh install:** a lab installed new on that version, with the same checks.
5. **New version with your settings** (optional).

Plugins that reach outside your Mac, such as map web servers and cloud backups, don't run in the Lab, and one using an outside database
keeps fresh settings. Lights go out of date if your plugins or version change. Upgrade and Fresh together suggest:

| Upgrade | Fresh | What it suggests |
|---|---|---|
| Pass | Pass | Nothing here stands in the way |
| Fail | Pass | The version and plugins are fine, but moving data across isn't |
| Pass | Fail | Something relies on a setup only older data had |
| Fail | Fail | A real incompatibility |

Your server's plugin list and jars are read, and nothing else: its worlds, players and settings aren't copied, and it keeps
running. A pass means these checks passed, and the board lists what they don't cover. The upgrade itself still makes a restore point.

## Features you can turn off

Worlds and Multiverse, Players, History, Cleanup, Test copies, Backup drills, the Lab, Resource packs and Plugin links are all switches in **Settings**, and all
on by default. Off hides the feature and stops its background work. Nothing it saved is deleted, and turning it back on picks up where it left off.
These are built in: GilaMonster doesn't load third-party code.

## Advisor (optional, uses AI)

Off until you turn it on in **Settings**, unlike everything above, because it sends data outside your Mac. It reads what GilaMonster has noticed about a server you choose and suggests, in plain words, what's wrong and what to do first. It uses your own Claude account through [Claude Code](https://claude.com/claude-code), and in testing a check took about half a minute and about 8 cents if you pay per use.

It can't change anything. Chat, log messages, passwords, player names and addresses aren't shared, and **See Exactly What Would Be Shared** shows the real text before you decide. [ADVISOR-SECURITY.md](docs/ADVISOR-SECURITY.md) explains what this does and doesn't protect against.

## Resource packs

Add packs by file, or from a Modrinth or GitHub page. Every version is kept, unchanged, and the page lets you look through a pack's textures.

A **recipe** ranks packs into one, with the top winning as in Minecraft's own list. You can put a pack first for one kind of file, such as blocks, pick a winner for a single file, or leave out parts of a pack. Languages, sounds, fonts, atlases and item model overrides merge rather than replace. A **My changes** folder always wins, and updates never touch it.

The recipe shows how much of your Minecraft version's textures it covers, measured against Mojang's own file list, so you can see what falls back to the game's art and what's ignored.

Each build keeps a lock file of every copy of every file, so an update can show exactly what would change before you accept it, and older builds stay available. The same recipe builds the same file, byte for byte, so nothing needs uploading again unless something changed.

**Sharing:** a recipe exports as a small JSON file that holds no pack contents, and others download the packs from their authors. A combined pack exports with credits and each pack's license, after a review that flags any license worth checking. That review is a guide, not legal advice.

**What each pack contributes:** for each pack in a recipe, how many files it supplies, how many another pack replaces, and which only it has, by kind of file. The list below shows every copy of a file side by side, marks the one used, and lets you choose another. These counts come from the same lock file the build uses.

**Getting a pack to players:** their games download it from the web, so a build needs an address. There are two ways:

- **Serve it from GilaMonster.** Off until you start it. Each recipe gets its own address with a long random path, so different worlds can have different packs. GilaMonster only listens on this Mac, so something like Caddy has to carry it through your tunnel, on a different hostname from any sign-in page. **Only players joining** is on by default: a pack goes only to a request carrying the game's own `X-Minecraft-Username`, `X-Minecraft-UUID` and `X-Minecraft-Version` headers, for a player listed in the server's whitelist whom the server's log shows connecting in the last 5 minutes, or online now. Everyone else, a browser included, gets the same 404 as a wrong address. Headers can be faked, so this stops casual downloads and shared links, not someone who knows the name and UUID of a player on the allowlist and asks while that player is joining. The address's long random path still hides it too. It runs only while GilaMonster is open, uses your upload speed, and keeps no record of who downloads. Serving a combined pack gives players a copy of other people's work, so GilaMonster shows each pack's license first.

  The address can be a whole hostname or one short folder of one, such as `https://join.example.net/zz`, for a web server that forwards just that folder here. GilaMonster answers with the folder in the path or without it.

  **Packmule's link check** isn't a player, so with only players joining on it would be refused. Starting the pack server makes a token for it in `~/Library/Application Support/GilaMonster/pack-check/<server id>.token` (the folder keeps its older name, with a space): 64 hex characters, mode 600, outside the server folder so backups and copies never carry it. The hosting card shows the path to put in Packmule's `token-file` setting. Packmule sends it as `X-Pack-Check-Token` straight to this Mac. Give Packmule a build's own address, `<address>/<recipe token>/<sha1>.zip`: `pack.zip` serves only the build the server is using, and answers 404 for a recipe it isn't using yet. GilaMonster accepts it only on GET and HEAD for a pack address, reads the file fresh each time, and refuses it if the file is a link, readable by anyone else, or malformed, or if the request came through a proxy (`X-Forwarded-For`, `Forwarded` or `Via`). So it can't work from outside even if the web server doesn't strip the header, though it should. The token is never logged; the server's console notes, at most once a minute, that the link check got in. To change it, delete the file and start serving again. Any program running as you on this Mac could read the file, as it could most of your files.
- **Host it elsewhere,** such as mc-packs.net, and enter the address.
- **Serve an exact file,** such as BlueMapMini's pack, `plugins/BlueMapMini/pack/bluemapmini-pack.zip`. Add an Exact Pack stores the zip unchanged under its own SHA-1, with nothing unzipped, rebuilt or added. Each version gets its own address, and there's also an address with `{sha1}` left in for a plugin that fills in the hash itself. Adding a new export gives it a new address, and old ones keep serving their own file. Two risks, both shown in the app: players can't get the pack while GilaMonster is closed, so a required pack stops them joining, and New Address breaks a plugin's `public-url` until you paste in the new one.
- **Leave out a song.** A pack can list its songs in `songs.json` at its top: `{"format": 1, "songs": [{"id": "calm", "title": "Calm", "credit": "…", "files": [{"path": "assets/minecraft/sounds/music/game/calm1.ogg", "replaces": "music/game/calm1", "bytes": 123}]}]}`. Under Songs, untick one and that recipe's builds leave its files out, so Minecraft's own track plays. Each choice makes a new build, with its own SHA-1 and address. If the list has a problem, such as a file claimed twice or one the pack doesn't have, every song stays in and the build says why. Songs are credited in `CREDITS.txt`.

**Check** downloads from the address as a game would and compares the SHA-1. It carries a one-time pass that only GilaMonster's own pack server issues, valid for one download within two minutes, so it works with only players joining on. Setting another host's address on a server runs this first, and you can still go ahead if it fails, say if you haven't uploaded yet.

GilaMonster sets the address on your server through the usual Change Queue. A change staged for the next restart keeps the running server's file and hash together until that restart, then switches both. If Packmule or WorldResourcepacks is on the server, GilaMonster won't write its pack settings. You copy each build's own address and SHA-1 into that plugin's config instead. That address only ever gives that build, so the hash can't go stale. This has only been tested with stand-in jars of those names.

A real game client hasn't loaded a served pack yet. Bots have shown a real Paper 26.3 server offering the address and hash, and that a download from it matches. With only players joining on, a download sent with the game's headers for a whitelisted bot that just joined succeeded, without them or for an unlisted UUID it got 404, and the bot stayed on. That the 26.x game sends those headers is taken from how the game has worked since 1.20.3, and hasn't been seen yet. If it doesn't, every player would be refused the pack, and kept out if it's required. The 250 MB warning hasn't been checked against a real client either.

### Publishing to your web server

If a web server such as Caddy serves a folder on this Mac, GilaMonster can publish each build there: choose the folder
and its https address on the Resource Packs page, then **Publish the Newest Build**. Each build goes in under a new
random 64-character folder, named by its SHA-1, so Packmule reads the hash straight from the link. The copy is checked
against the build before it's used. The build before stays until everyone who was online at the switch has left, and
at least 10 minutes have passed, then GilaMonster removes it. It only ever removes folders it made, holding nothing but
that build, so anything else in the served folder is left alone. Its record of what it published stays in the
server's `.gilamonster` folder, never in the served folder.

With **Packmule 0.2.1** or later and **Plugin commands** on, GilaMonster tells Packmule each new link itself, by typing
`packmule pack set <pack> <link>` into the console of a server it runs. Set the pack's name from Packmule's
`config.yml` beside each recipe. Packmule downloads the file and checks its SHA-1 before it switches; if that fails, it
keeps the old link and GilaMonster says why. Without that, copy the link into Packmule's config, run `/packmule reload`
and press **Updated by Hand**. Either way, the old build is kept until Packmule uses the new link.

## Connections: tunnels and services

The **Connections** card on the Overview page lists how people reach the server: the address players type, and each
tunnel or service that carries players or web traffic. Each one has a type, an on or off switch, a check and a status
in plain words: Ready, Needs a look, Not ready, Not checked, or Off.

- **playit.gg:** asks the playit agent on this Mac whether it's running and has its secret, reads its log for recent
  failures to reach the local address, and checks something answers there. A tunnel that forwards somewhere the server
  doesn't listen, such as another address when the server only listens on 127.0.0.1, is not ready, with the fix.
- **Anything else:** a port forward or tunnel for players, a web service (the map, a sign-in page, a reverse proxy, a
  pack address, an outside API), or a domain name. These get the same address and secret checks.

Whether something answers at a local address is decided by opening a plain connection that sends nothing. A refused
connection on a running server is not ready. A timeout, any other error, or a closed port while the server is still
starting is shown as Not checked with the reason, and stays out of Needs you. A server that listens also gets the
game's status ping, unless Paper's `proxy-protocol` is on or `enable-status` is off, since it wouldn't answer one.

**Check** stays on this Mac. **Check From Outside** also connects to each public address over the internet, the way a
player would: a status ping for players, an HTTP request for web addresses, and a lookup for names. It only runs when
you click it. When a piece is missing, the check says which one and shows the service as not ready.

The settings are in the server's `.gilamonster/connections.json`. Secrets are never saved there. A service's secret
either goes in your login Keychain (Edit Connections, paste it into the secure field), or stays in the service's own
file, which GilaMonster only checks is there and readable by you alone, or is kept by the provider's own agent. If a
field that looks like a secret turns up in the file, it's ignored and named on the card. The fields, with made-up
values:

```json
{
  "playerAddress": "play.example.test",
  "mapURL": "https://map.example.test",
  "signInURL": "https://example.test/signin",
  "services": [
    { "id": "play", "name": "Game tunnel", "provider": "playit", "traffic": "game", "enabled": true,
      "localAddress": "127.0.0.1:25565", "publicAddress": "play.example.test", "secret": { "agent": {} } },
    { "id": "site", "name": "Web tunnel", "provider": "playit", "traffic": "web", "enabled": true,
      "localAddress": "127.0.0.1:8443", "publicAddress": "https://example.test" },
    { "id": "status-api", "name": "Status page", "provider": "other", "traffic": "web", "enabled": false,
      "publicAddress": "https://status.example.test", "secret": { "keychain": { "account": "status-api" } } },
    { "id": "dns", "name": "Domain name", "provider": "other", "traffic": "dns", "enabled": true,
      "publicAddress": "example.test" }
  ]
}
```

| Field | Meaning |
|---|---|
| `playerAddress` | What players type in Minecraft. Shown on the card, with a Copy button. |
| `mapURL` | The web map players open. Checked from outside like any web address; a sign-in prompt counts as answering. |
| `signInURL` | The sign-in page that goes with an invite code. Shown beside the code, with Copy Both, so whoever hands it over can read out both. If it's empty, WelcomeWagon's own address is shown and labelled as such, and with neither the screen says so and still shows the code. |
| `id` | Short name: lowercase letters, numbers and hyphens. Also names its Keychain item. |
| `provider` | `playit` or `other`. An unknown one, such as an older `tailscale` entry, reads as `other`. |
| `traffic` | `game` (status ping), `web` (HTTP), `dns` (lookup) or `access` (nothing checked end to end). |
| `enabled` | Off unless the file says `true`. |
| `localAddress` | What a tunnel forwards to on this Mac, as host:port. |
| `publicAddress` | What people outside use: a name, a name with a port, or a web address. |
| `secret` | Where the secret lives: `{"keychain":{"account":"…"}}`, `{"file":{"path":"…"}}` or `{"agent":{}}`. Never the secret. |
| `note` | Free text for your own reference. |

Limits: names are looked up as plain address records, so a game address that only works through an SRV record shows as
not answering. A web tunnel that expects a PROXY header still answers a plain connection, which is all the local check
does. Checked against the real playit agent on one Mac, read-only. Not yet run against the real servers.

## Session access

For assistant sessions, or your own scripts, on the same Mac. Off until you turn it on in **Settings > Session
access**. A session can:

- read each server's status: running or not, software, how many players are online (never who), TPS, tick time,
  plugins and open issues;
- read the recent log. Only server lines GilaMonster knows the shape of come back: starting and stopping, saving,
  plugins loading, lag warnings, and the class name and stack frames of an error. Chat, joins, messages, issued
  commands and anything else are left out, and a last line says how many lines were left out and how many of those
  were warnings or errors.
- run console commands from three lists, on a server GilaMonster started.

The three lists, also in Settings under **Console commands**:

- **Read**, without asking: `list`, `tps`, `mspt`, `version` and `plugins`.
- **Saves and reloads**, without asking: `save-all` and `welcomewagon reload`.
- **Ask first**: commands you type in, matched exactly as written. Each one opens GilaMonster's window and is sent only
  after you press **Allow**. Allow for today and standing permission never cover these.

The first two are fixed, so they can't be changed in Settings. `stop` and `restart` can't go on any list, under any
plugin prefix (`minecraft:stop`, `spigot:restart`) or capitalization. A session stops or restarts a server through the
stop and restart asks below, so the server stops cleanly. A command can only use plain printable ASCII, so a look-alike
letter or an invisible character can't pass for a listed command. Line breaks, a backtick and `;`, `|`, `&`, `$`, `\`,
`<` and `>` are refused.
Commands with slots like `{player}` aren't offered here.

Anything else is refused and recorded: a command on no list, extra words after a listed command, a second command,
unknown calls, a wrong token. A refused command is never turned into an ask. 20 seconds after the first refusal of a
batch, GilaMonster shows one notice saying how many it refused and who asked, naming the 5 callers refused most and
counting the rest. If a server's `commands.yml` makes any word of a read or save command an alias, it isn't sent. An
ask-first command isn't sent if any word after its first is an alias, since a command like `execute run halt` can reach
one. Its first word is followed through its aliases, an alias of an alias included, and it isn't sent if any of them
stops or restarts the server, has an alias as a later word, passes words on with a `$` placeholder (such as `$1-`),
loops back on itself, or goes more than 8 deep. It's checked again after you press Allow. GilaMonster reads the usual
shape of that file: plain `name:` keys at the top, each alias a plain key under `aliases:`, with a list or a single
command. If the file can't be read, or uses any other YAML shape, nothing is sent to that server. That includes a
whole file written as `{...}` or JSON, a whole file indented, a quoted or dotted key (`aliases.list:`) or a space
before a colon, a merge key (`<<:`), a second `aliases:`, any tab, any non-ASCII text outside a comment line (a byte
order mark and YAML 1.1's extra line breaks count anywhere), a backslash or unmatched quote in a quoted value, anchors
and block text. Aliases a plugin makes in its own files aren't read.

What comes back from a command is cut down to the lines that look like that command's own reply: the player count from
`list` with the names replaced by a count, the numbers from `tps`, the two save lines from `save-all`. An ask-first
command only gets the server's generic errors back, since a plugin's reply could say anything. Every answer carrying
log or command output says `"untrusted": true`. These are filters on text a server prints, and a filter can't be proven
to catch every private message, so treat anything a session sees as shared.

Each window says "Run a command on Made-up Server", the command in a fixed-width font, and then "Asked by a session
calling itself “Server lead”". It has **Allow**, **Deny**, **Need More Time** and **Deny, End Access**, which says no and turns session access off until you turn it back on in Settings. The Mac
notification for a command has no buttons and doesn't show the command: it only says to open GilaMonster's window.
After you say no to a command, the same command on the same server isn't asked again for 10 minutes. Sessions can ask
you at most 20 times an hour, with at most 5 asks waiting at once and one per caller name, and send at most 30
commands a minute. A caller's name is whatever the session says it is, so the hourly limit covers every session together.
When an Allow comes in, the server, the list and
the switch are checked again, so a command taken off the list, a server that stopped, or access turned off while you
were deciding means nothing is sent. The 2 minutes keep counting while the Mac sleeps, changing the Mac's clock doesn't
stretch them, and an ask that ran out during sleep can't be allowed from a window left on screen.

**Turn Off Session Access** is in the menu bar leaf whenever the switch is on, even if the connection couldn't open,
and in Settings. It closes the connection, says no to every waiting ask, ends today's allows and refuses anything not
yet sent. Turning it back on is in Settings only. If GilaMonster doesn't have its settings key from the Keychain at that
moment, or writing the file fails for another reason, it can't save the switch as off, so it removes the settings file
instead and tells you which of those happened. Access stays off after a relaunch, and the ask-first list goes with the
file, so you add those commands again. If the file can't be removed, or isn't a plain file, access is off for now and
the notice says the file is still there. That file may turn access back on later, so turn it off again in Settings once
the problem is fixed. The Advisor trial saves nothing and never removes the file.

Every call is recorded with who said they were calling and when, and a command a session runs shows in the console
too. The record is written and flushed to disk before a command is sent, and if it can't be written, the command isn't
sent. Entries older than 90 days are removed at launch, on Turn Off, and at least once a day while calls come in, so
an older entry can stay until the next of those. The record is capped at about 2 MB. Refusals go in a file of their own, at most 30 a minute, with a note
of how many more there were. Both files are private to your macOS account (0600), and they keep only the first word of
a refused command, so a name typed into one doesn't end up in the record.

How it's reached: a Unix socket at `~/Library/Application Support/GilaMonster/session.sock`, private to your macOS
account, plus a random token in your login Keychain. The first time something other than GilaMonster reads the token,
macOS asks you. **Make a New Token** cuts off anything holding the old one. Anything running as your account could
use it once allowed, so the lists are the real limit. At most 8 calls are answered at once; the next hears that
GilaMonster is busy. If another copy of GilaMonster is already answering, a second copy leaves its socket alone.

The settings and each server's children mark are sealed with a key GilaMonster keeps in your login Keychain. If a
sealed file was changed outside GilaMonster, or has no seal, GilaMonster reads it on the safe side: session access off,
the ask-first list set aside, children may play, no standing permission. It tells you in Settings and under the menu bar
leaf. The ask-first list is checked again on every load, so a hand-edited entry Settings would refuse is left out.

The seal has limits, so the tiers rely on it and on the sessions' own sandbox together. A program running as your macOS
account that can read your Keychain, or add or replace an item in it, can make a valid seal: it could put its own key
under GilaMonster's item name before GilaMonster makes one, or delete the item and add its own, and GilaMonster can't
tell who made the item. A settings file GilaMonster sealed earlier also still passes if it's copied back over a newer
one, since there's no counter, so an old ask-first list or an old switch setting can come back that way. Settings saved by GilaMonster 0.7.0 or earlier have no seal, so after the update session access starts off, any
cleared children mark reads as on, and you turn them back in Settings. Commands from the old single list wait under
**From the old list** and don't run until you move each to Ask first or remove it. That list is only read from a true
old file: no seal, and no keys but the switch and the old single list. A file with any newer key, a file changed
outside GilaMonster, or one read without the key shows nothing there.

The client is inside the app:

```bash
"/Applications/GilaMonster.app/Contents/MacOS/gilamonster-session" --as "Server lead" status
```

```bash
"/Applications/GilaMonster.app/Contents/MacOS/gilamonster-session" --as "Server lead" log --lines 50 --server "Made-up Server"
```

```bash
"/Applications/GilaMonster.app/Contents/MacOS/gilamonster-session" --as "Server lead" run "save-all"
```

```bash
"/Applications/GilaMonster.app/Contents/MacOS/gilamonster-session" --as "Server lead" whoami
```

It prints GilaMonster's answer as JSON and exits 0 when it was allowed, 1 when refused, and 2 when GilaMonster can't be
reached. `whoami` lists the three lists and the calls a session can make. Output is what the server printed in the next
second and a half, after the filtering above. `--as` is what the caller says about itself, in plain printable
characters up to 64 long; it's recorded, not checked. A debug build also reads a token from `GILAMONSTER_SESSION_TOKEN`;
release builds don't.

### Starting, stopping and packs

A session can also do these. Some go ahead, and some wait for you:

- **Without asking**, since players see no change: add a pack zip to the library, set a recipe's packs, build a recipe,
  and read backup status, pack hosting status, or what the pack gate would do for an address.
- **Only after you press Allow:** start, stop or restart a server, publish a recipe's newest build, mark Packmule
  updated, start or stop pack serving, give a recipe a pack address or take it away, and ask whether a named player
  would get a pack right now. That last one says whether they're joining, so it asks too.

Each ask opens a small GilaMonster window with **Allow** and **Deny**. It says the action and the server first, then
the name the session gave itself, in quotes: "Stop Made-up Server. Asked by a session calling itself “Server lead”". A
session's name is its own claim, so it always comes last and can't put words in front of the real server's name. It stays in front of other windows without taking the keyboard, and the menu bar leaf shows how many asks are
waiting. A Mac notification with the same buttons goes out too, when macOS lets GilaMonster show one; the window is there
because notifications can be off or hidden by a Focus. The request also waits in Settings > Session access. No answer
in 2 minutes is a no.
A server running outside GilaMonster (see Good to know) can't be started or restarted by a session, and status says
`runningOutside` with its process number. A session can ask to stop it, and that always asks you, with the words "Stop
the outside copy of" first. Standing permission, an away pass and Allow for today never cover it. Your yes stops only
the process you were asked about; if a different one is running by the time you answer, the stop is refused.
If several copies run in the folder and GilaMonster can't tell which is the server, status lists them under
`outsidePids` and a stop is refused without asking you. Status reads what GilaMonster last saw, at most 5 seconds old.
Nothing that asks runs while a backup is being written, and anything that can't happen anyway (stopping a stopped
server, publishing a recipe with no build) is refused before you're bothered.

**Children may play here** is on for every server until you clear it in Settings, with a confirm. A server with the
mark can't be given standing permission, so every change there asks. Clear the mark only for a server no child plays
on. Then you can let sessions do these without asking. Marking it again takes that away. Both live in a small file in the
server's GilaMonster folder. If that file can't be read, the mark counts as on. gilamonster-session has no way to change
either, but any program running as your macOS account could edit the file, as it could most of your files. The guard
against that is the Allow prompt everywhere else, plus a line in the server's log each time the mark changes.

**Allow for today** sits next to Allow on a prompt, for starts, stops and restarts, publishing a pack build, marking
Packmule updated, pack serving on and off, and giving a pack address. One click allows that kind of action on every
server until midnight, Mac time: allowing a stop covers starts, stops and restarts everywhere today, and nothing else.
It never covers removing a pack address, asking about a named player, or anything that deletes, restores or resets a
world. Each one that goes ahead this way still checks that nobody is on that server first. With someone online it asks
as usual, and when GilaMonster can't tell (the server is starting or stopping, runs outside GilaMonster, or its management
server doesn't answer) it's refused. Who's online counts the server's own login lines as well as join messages, so a player hidden by a vanish plugin still
counts. Each shows a notice, a line in the server's log, an entry in the record and a line under the menu bar leaf.
**Revoke Today's Allows** in the menu bar leaf ends them all, and quitting GilaMonster does too. A revoke while an
action is being checked stops it, and setting the Mac's clock back can only end a grant early. The grants are kept only
in memory: nothing writes them to a file, and no session call can make or extend one.

```bash
gilamonster-session --as "Server lead" pack add ~/Downloads/made-up-pack.zip
gilamonster-session --as "Server lead" recipe set made-up --packs made-up-pack,other-pack
gilamonster-session --as "Server lead" recipe build made-up
gilamonster-session --as "Server lead" publish made-up --server "Made-up Server"
gilamonster-session --as "Server lead" hosting status
gilamonster-session --as "Server lead" gate check https://packs.example.net/<path>/pack.zip --player MadeUpPlayer
gilamonster-session --as "Server lead" restart --server "Made-up Server"
```

**Tested:** every refusal, Allow, Deny, no answer, nobody to ask, the backup refusal and standing permission, with
made-up servers that never start and a listener on 127.0.0.1. Allow for today: midnight, a second server covered and
another kind of action not, revoke, players online, refusing when that can't be told, and that only a click on a
waiting ask makes a grant. **Not tested:** the real notification and its buttons, a
real start or restart through a session, a real publish, and the Allow for today button and notice on screen.

**Console commands, tested:** each list and refusal, `stop` and `restart` under prefixes, look-alike and control
characters, aliases, the seal on both files, the record and its limits, the output and log filters on made-up lines,
the ask limits, Turn Off while an ask waits, and the connection cap, with made-up servers, and on a stand-in server
that answers like Paper for `list`, `save-all` and an ask-first command. **Not tested:** the command window by eye or
with VoiceOver, Turn Off in the menu bar, the Keychain prompt for the seal key, and a real Paper server's own aliases
and replies.

### Away pass

An away pass lets sessions start, stop or restart **one server** without asking you, for a while, while you're out.
It covers nothing else.

You make it yourself. Choose **Away Pass…** in the menu bar leaf, or **Make an Away Pass…** in Settings under Away
pass. No session call can make one, change one or make one last longer. Fields in a session's request that ask for a
pass are ignored. The window lets you pick the server, when it ends and **Most actions**, and asks for your Mac
password:

- **Ends:** from 5 minutes to 12 hours from now, 4 hours when the window opens. Quick buttons set 1, 4, 8 or 12 hours,
  and a line under them says the clock time and how long that is. The 5 minutes are checked again when you press
  **Make Pass**, so a window left open too long says so.
- **Most actions:** from 1 to 10, 4 to start with. Each start, stop or restart uses one. The last one ends the pass.
- **Your Mac password:** the one you log in with. Another program running on your Mac as you, with Accessibility
  permission, could press Make Pass for you, but it can't type a password it doesn't know. It works over a remote
  desktop sharing app, where Touch ID doesn't. macOS checks it, the field is cleared straight away, and GilaMonster
  never keeps, logs or shows it. A wrong password, an empty one, or a check macOS can't make means no pass. After 5
  wrong tries in a row it stops checking for a minute, then twice as long each time, up to 15 minutes, until the right
  one is typed. A checked password is good for one try at making a pass, within a minute. A typed password that hasn't
  been sent is cleared when GilaMonster goes to the background, the screen locks or sleeps, or nobody types for a
  minute.

One pass runs at a time. It's never offered for the Lab or a test copy, and it's refused when session access is off,
when the server jar, a plugin jar, a jar in `plugins/update` or a staged file can't be read, or when the record of
calls can't be written. A pass that has already lapsed is ended, with its reason recorded, before a new one is made.

Each action on the pass still has to get past the same checks as Allow for today:

- **Nobody online.** With someone online, the session asks you as usual and no action is used. When GilaMonster can't
  tell (the server is starting or stopping, runs outside GilaMonster, or doesn't answer), it's refused.
- **No backup and nothing busy.** It's refused while a backup is being written or the server is busy with something
  else, and no action is used.
- **A stop waits for a copy.** If another backup tool is copying the worlds with saving paused, a stop waits for it,
  10 minutes at most, the same as any session stop.
- **The record first.** The action is counted, then recorded, then sent. If the record can't be written, nothing is
  sent and the action stays used.

Each action shows a notice, a line in the server's console ("Away pass, and nobody was online: ..."), an entry in the
record and a line under the menu bar leaf. The menu shows the server, the end time, the time and actions left, the last
5 actions and **End Away Pass**.

It never covers publishing a pack, pack serving or pack addresses, a gate check, ask-first console commands, or
anything on another server. Those ask as usual. Standing permission still goes first and uses none of the pass.

A server marked **Children may play here** can have a pass. It still acts only when nobody is online.

The pass ends:

- at its end time, on either the Mac's clock or a clock that can't be set, whichever comes first, so it never runs
  longer than you chose however the Mac's clock is moved;
- when the Mac's clock is set back past the moment the pass was made;
- when its last action is used;
- when the server jar, any plugin jar, any jar waiting in `plugins/update` (Paper swaps those in at the next start), the
  list of waiting changes or the bytes of a file one of them has staged differ from when you made it, or can't be read;
- when the server is taken out of GilaMonster;
- on **Turn Off Session Access**, **Revoke Today's Allows** (it reads "Revoke Today's Allows and End Away Pass" while
  a pass runs) or **End Away Pass**;
- when GilaMonster quits. A pass lives only in memory and is never written to a file. Quitting writes its end to the
  record as turned off, best effort.

GilaMonster has to be open and the Mac awake for a pass to do anything. After the Mac wakes, a pass whose time ran out
ends before any session can use it. A changed jar, an unreadable jar and a clock set back are said urgently. Server
names and waiting change summaries are shown and spoken with control and bidi characters taken out.

Limits:

- A stop already handed to the server can't be called back. Ending the pass stops the next action, not one already
  going.
- The online check and the jar print are checks, and a check can't prove every case. Someone could join just after the
  check, and a change GilaMonster doesn't read (a world file, a config) doesn't end the pass.
- Live config files (server.properties, plugin configs) aren't part of the print, so editing one doesn't end the pass.
- Only the default update folder, `plugins/update`, is read. A server whose bukkit.yml names another one isn't covered
  there.
- The print is read again after the online check, just before the action is counted. Reading takes a moment, so a jar
  changed after it was read and before the action goes ahead is caught only on the next action.
- The password stops a program that can only press buttons or reach the window. It doesn't stop code running inside
  GilaMonster (injected into the app) or a changed copy of the app, which could skip the window and the check. One
  that can read your keystrokes before the password field is focused, or that already knows your password, isn't
  stopped either.
- The wrong-try lockout lives in memory, so quitting and reopening GilaMonster starts it over.
- Each guess is a real check against your macOS account, the same as at the login window. A password policy on the
  Mac, or one set by an organisation that manages it, could lock your account after too many wrong tries.
- If macOS takes more than 30 seconds to check, no pass is made and the try isn't counted as wrong.

**Tested:** making a pass and each refusal, the cap, every way it ends, both clocks and a clock set back, each kind of
jar change (an update jar and a staged file overwritten in place included), a jar swapped in during the online check,
a lapsed pass replaced, the end written at quit, control and bidi characters in names and summaries, someone online and not being able to tell, backups and a busy server, the record, and that no session call
makes one, with made-up servers that never start and stand-in clocks. Each of 14 guards was removed in turn and a
named check failed. The password step is tested with a stand-in for macOS's check: wrong, empty and unchecked
passwords, the lockout, a proof used once, and that neither password turns up in the record, a notice or an error. The
real check is only given a made-up account name. **Not tested:** the window and menu by hand or with VoiceOver, the
real password prompt with your own password or over remote sharing, real notices, waking from sleep, and a real start,
stop or restart on a real Paper server.

## Staying safe when you're not looking

Every backup can also be copied to a **second location**, ideally another drive, with each copy checked against the original. If the main backups are lost, they can be copied back. GilaMonster also sends a **Mac notification** for crashes, failed backups and low disk space, and you can turn that off in Settings.

## Allowlist

Add someone before they've ever joined. Type their name in any capitals and GilaMonster asks Mojang for the real account, then shows you its spelling and ID. If there's no such account, or Mojang can't be reached, nothing is added. Java accounts only, and it needs `online-mode=true`.

With LuckPerms you can choose their groups too. Groups go on first, then the allowlist, and both are read back, so nobody can join with only the default access while it's half done. While the server is stopped the whole thing waits, shows under **Not finished**, and happens when the server is running. Each server is its own list.

A group is only offered once you've ticked it, so a new or admin group never appears by itself. You can mark pairs of groups as **Don't combine**, and choosing both warns you before saving. It doesn't stop you. Group names only come from your server and your choices.

Taking someone off the allowlist leaves their groups alone. Changing someone's groups needs the server running.

**Tested:** real Paper 1.21.11 and LuckPerms on throwaway servers, including a bot's first join on offline mode. **Not tested:** a real first join on online mode, or the screen being clicked through.

### With Sheriff and WelcomeWagon

These need **Plugin commands**, which is off by default, and the server running in GilaMonster, because GilaMonster types the plugins' commands into its console and reads their answers.

- **Sheriff:** when it's installed, approving someone goes through Sheriff's profiles, its questions show on the page and each needs a tick, and changes land in Sheriff's own log. GilaMonster then never changes groups or the whitelist around Sheriff. If it can't reach Sheriff, the page refuses rather than doing it another way. People the whitelist turned away are listed, with an Approve button.
- **Invites (WelcomeWagon):** an invite is a six-character code for one Minecraft name, lasting 1 to 30 days, with the Sheriff profiles you pick. The code is shown once and GilaMonster keeps no copy. It never goes through the console or the server log. Invites can be listed and revoked, and the card shows whether WelcomeWagon's lobby is on.
- **Printed tickets:** **Print Ticket…** makes a card with the server's name, where to go, the code
  in groups of three, when it runs out, and a QR code that opens the page with the code filled in. The code sits after
  `#` in that link, so it never reaches a web server's logs. It prints black on white, saves as a PDF, or copies as
  plain text, and VoiceOver reads it as a list of steps. GilaMonster keeps no copy. If WelcomeWagon's ticket looks wrong,
  such as a link to another site or one that isn't https, there's no ticket and the code is shown as usual.
- **Web sign-ins:** where WelcomeWagon offers it (0.3 and later), each player's sheet shows how many browsers they're signed in on, with **Sign Out Everywhere**. Their allowlist place and profiles stay.

**Tested:** throwaway Paper 26.3 with Sheriff 0.5.0 and WelcomeWagon 0.6.0 (and before their renames, their 0.4 and 0.2 to 0.3 releases), LuckPerms and made-up offline accounts: an invite made here, redeemed on WelcomeWagon's page, profiles applied by Sheriff, a bot signed in, signed out again. **Not tested:** a real server, a real game client, or the screens with a keyboard and VoiceOver.

## Plugin links

One page listing each enabled plugin, its version and a link to its documentation, with the server's version at the top.

A link is filled in only when the plugin's source is already known: its jar matched a file on Modrinth, or you set the source yourself. Modrinth's wiki link comes first, then its source code link. A `plugin.yml` website or a match by name stays a suggestion until you press Use, because a name can match the wrong project. Searching by name sends that plugin's name to Hangar and SpigotMC, so it only happens when you ask, one plugin at a time. You can also type your own link.

### A page for people on the server

Off by default. Turn it on and the same list is served as a web page that only people provisioned on your server can read. Each plugin is left off it until you tick it, and server and plugin versions each have a switch, because versions help anyone looking for a server with a known weakness.

**Who gets in:** a player signs in on WelcomeWagon's own page: they type `/login` in game and open the one-time link they're sent, so there's no password. That takes the WelcomeWagon plugin with its page switched on, the `welcomewagon.signin` permission (ops have it by default), a place on the allowlist, and `online-mode=true`. A server behind a proxy has `online-mode` off, so it isn't supported yet.

- GilaMonster has no sign-in of its own. It reads WelcomeWagon's session file on every request, so a session lasts as long as WelcomeWagon says (1 to 30 days) and survives GilaMonster quitting.
- No session file, a file that can't be read for certain, an expiry that isn't after the sign-in time, an expiry more than 30 days after it, and a file WelcomeWagon deleted on revoke all mean no entry. Leaving the allowlist or being banned ends access at once.
- **What ends a session:** a revoke (Sign Out Everywhere, or WelcomeWagon's `session revoke`), taking the player off the allowlist, a ban, and `online-mode` going off. **What doesn't:** taking away the `welcomewagon.signin` permission. WelcomeWagon checks that permission only when it makes a sign-in link, and GilaMonster doesn't check it, so a session already open stays open until it expires, which can be up to 30 days. To shut someone out now, use Sign Out Everywhere on their sheet as well as removing the permission.
- WelcomeWagon's cookie only reaches pages at its own address, so this page has to be served at that address too. That setup hasn't been tried with a real tunnel yet.
- Nothing has an age or account type of its own: children's accounts follow the same permission.
- GilaMonster keeps no list or log of who's signed in. Each player's sheet on the Allowlist page shows how many browsers they're signed in on, with **Sign Out Everywhere**, where WelcomeWagon offers it. Players sign out on WelcomeWagon's page.
- An older GilaMonster kept a 30-day log in `.gilamonster/sign-in-log.json`. This version leaves that file where it is and never reads or changes it. Delete it yourself if you don't want it.
- The page only exists while GilaMonster is open.

**Reaching it from outside:** GilaMonster only listens on this Mac, over plain HTTP, and only answers to the address you enter. HTTPS has to end on this Mac too, or whoever carries the traffic could read session cookies. The plan is [Caddy](https://caddyserver.com) behind a [playit.gg](https://playit.gg) HTTPS tunnel, which playit says needs Premium and which it doesn't decrypt. Any public certificate puts its hostname in public logs, so pick a name that doesn't say who the server is for.

```
links.example.com {
    reverse_proxy localhost:8765
}
```

**Tested:** the checks sign made-up players in by made-up WelcomeWagon session files and refuse every bad file listed above. Before K62, a bot signed in through WelcomeWagon's real page on a throwaway Paper 26.3 server and GilaMonster's page read its real session file (`--real-invites`). **Not tested:** the owner's hand test of this change (T24), the `--real-signin` run since it moved to WelcomeWagon's page, a real tunnel, Caddy, a real game client clicking the link, a permission granted through LuckPerms rather than op, and Bedrock players, who may not be able to click a chat link.

**The map:** the same sign-in can also cover BlueMap's web map, at `/map/` on the same address. Off until you tick it. A player sees a world's map only if Multiverse lets them enter that world:

- With Multiverse's `enforce-access` on, each world is checked with LuckPerms against `multiverse.access.<world>`, every few minutes per person. Only a plain yes counts. That includes the world players spawn in, so give that permission for any world whose map should show.
- With `enforce-access` off, Multiverse lets everyone into every world, so everyone signed in sees every map. The app says so.
- No Multiverse, no LuckPerms, a server that's stopped, or any setting that can't be read means no maps, and the app shows why.
- Hidden maps are refused, not just left off the list: their tiles, live player positions and markers all return "not found", and BlueMap is never asked for them.
- An op who isn't given the permission through LuckPerms sees fewer maps than they can enter, because op status isn't part of the check.
- Teleports from the console or by another plugin can move someone into a world they don't have access to. The map follows the permission, not where they happen to be.

BlueMap's own web server must stop answering anyone else, or the sign-in can be skipped. Set `ip: "127.0.0.1"` in `plugins/BlueMap/webserver.conf`. By default it's every network interface, and the app warns until it's changed. GilaMonster reads BlueMap's port and web folder from the same file.

**Map tested:** real BlueMap 5.16, Multiverse-Core 5.8.2 and LuckPerms 5.5.71 on a throwaway Paper 1.21.11 server with bots and made-up worlds. A real tile came through byte for byte, each player saw only their own worlds, and taking the permission away took the map away. On Minecraft 26, where Paper moves every world inside the level folder, BlueMap's map settings name the level folder and a dimension instead. GilaMonster reads which world that is from the dimension. That form comes from a 26.2 trial with BlueMap 5.29 and is only covered by tests on made-up files.

**Not tested:** a real browser drawing the map through the gate, a real tunnel, Caddy, or BlueMap's live updates over time.

## Install

1. Download the `.dmg` from [Releases](https://github.com/ExtantApe/GilaMonster/releases) and drag GilaMonster to Applications.
2. GilaMonster is free and unsigned (Apple charges for signing), so macOS blocks the first launch. Allow it one of two ways:

   **Terminal (quickest):**

   ```bash
   xattr -dr com.apple.quarantine "/Applications/GilaMonster.app"
   ```

   **Or System Settings:** try to open the app once, then go to **System Settings → Privacy &
   Security**, scroll down, click **Open Anyway**, and click **Open** when the warning comes back. Apple
   says to do this only for an app you trust.

You only need to do this once per download. Requires macOS 14 or later, on Apple silicon or Intel.

Unsure about running an unsigned app? It's reasonable to be. You can read the code and build it yourself:

```bash
git clone https://github.com/ExtantApe/GilaMonster.git
```

```bash
cd GilaMonster && scripts/build-app.sh
```

That needs only Apple's Command Line Tools (`xcode-select --install`), and the app appears in `dist/`.

Each build gets an ad hoc signature, so macOS treats every rebuild as a new app and asks again for Keychain access
and notifications. If you rebuild often, make a self-signed code-signing certificate named `GilaMonster Local Signing`
in your login keychain. The script then signs with it, rebuilds keep one identity, and macOS asks only once. Release
builds (`--dmg`) and CI builds always stay ad hoc.

## Good to know

- **Accepting the EULA is yours to do.** A new server asks you to read Minecraft's EULA and accept it yourself.
- **Java** is found automatically (`java_home`, Homebrew, SDKMAN). If you don't have the version a server needs,
  GilaMonster offers to download Eclipse Temurin into its own folder, leaving your system's Java alone.
- **A copy running outside GilaMonster is shown, and a second one isn't started.** A server can end up running without
  GilaMonster, say when Paper's own restart script brings it back after a freeze, or when you start it in Terminal.
  Every 5 seconds GilaMonster looks for a Java program running in the server's folder. On each Start it looks again,
  and also checks the game port and, when it's on, the remote console port. If it finds one, the server shows as
  **Running outside GilaMonster** with a banner naming the process, and Start is refused in plain words. If several
  Java programs run in the folder, the one running the server's jar counts; if that still doesn't settle it, the
  banner names them all and offers no stop. If it can't tell (the list of programs can't be read, one of your
  programs hides what it is or which folder it runs in, or a port can't be checked), Start is refused too, and the
  message names any process it couldn't read so you can end it and try again. Looking only reads. **Stop It…** on the
  banner asks first. Straight before the signal, GilaMonster checks that the process number still belongs to the
  same Java program in the same folder, started at the same moment; if not, nothing is sent. Then it sends the
  shutdown signal Paper saves its worlds on and waits up to a minute. A script that restarts the server may bring it
  back, and the banner will show that. Its console isn't available here. **Quitting GilaMonster leaves it alone**:
  the Quit question says it keeps running, and a shutdown or log out doesn't stop it either. Only a server
  GilaMonster itself started and left running, named in its own pid file, is stopped on quit. Another Mac user's
  programs can't be looked into, so their copy is only caught by the port it holds.
- **Scheduled backups and restarts only happen while the app is open.** Closing the window is fine: it stays
  in the menu bar. Quitting stops your servers cleanly first, after asking.
- **Premium SpigotMC plugins** can't be downloaded automatically, so GilaMonster can only tell you an update exists.
- **SpigotMC's version tags** are set per plugin rather than per release and are maintained by hand, so
  GilaMonster calls them "likely" at best. Modrinth and Hangar list versions per release, so those are exact.
- **Other people on the internet** need your router to forward the server's port. GilaMonster doesn't do this for you.

## Adding your own issue rules

Open **Settings → Show Folder** and add a JSON file. A rule with the same `id` as a built-in one replaces it.

```json
[{
  "id": "my-plugin-db",
  "title": "MyPlugin lost its database",
  "severity": "error",
  "category": "Plugins",
  "contains": ["myplugin: connection lost"],
  "explanation": "What this means, in plain words.",
  "steps": ["The first thing to try."],
  "action": {"page": "configs", "label": "Open Configs"}
}]
```

`severity` is `info`, `warning`, `error` or `critical`. Use `regex` instead of, or as well as, `contains`; a named
group `(?<subject>…)` separates issues by subject and fills `{subject}` in the text. `action.page` can be
`overview`, `console`, `worlds`, `plugins`, `software`, `configs`, `launch`, `backups` or `changes`.

Better still, send built-in rules as a pull request: they live in
[`BuiltInRules.swift`](Sources/GilaMonsterCore/BuiltInRules.swift). Add `samples`, real log lines the tests check it against.

## Development

SwiftUI and Swift Package Manager, with no dependencies. `GilaMonsterCore` holds all the logic and `GilaMonster` is the interface.

```bash
swift run gilamonster-check
```

Runs the tests, including a server's full lifecycle against a small stand-in jar. Add `--live` to also call the real
Paper, Modrinth, Hangar, Spiget, GitHub and Jenkins services (downloads a few hundred MB).

That plain run opens no TCP port. Each Java process it starts asks for 512 MB or less and runs inside the run's own
temporary folder, and none is left running at the end. Stand-in servers claim made-up ports with a file lock where a real
server would bind one. The run finishes with a self-audit that fails if any of that stopped being true, so it's safe to
run next to a real test server.

```bash
swift run gilamonster-check --with-ports
```

Runs only the checks that listen on a real TCP port on 127.0.0.1: serving packs, the players' page, the map gateway,
the status ping, downloads from a stand-in web server, and the port check against a real socket. The plain run names
each group it left for this one. It uses ports 25594 to 25597, 25977, 28766 to 28768, 28772, 28790, 28791 and 28797,
so run it when no other test server is up. Where several sessions share the Mac, take the test-server lock first, as
for every run below that boots Paper.

To boot real Paper with real Multiverse in a temporary folder, add `--real-paper --i-accept-the-minecraft-eula`.
That second flag is your own acceptance of the [Minecraft EULA](https://aka.ms/MinecraftEULA).

`--sandbox` keeps a longer-lived test server with bot players in `.lab-sandbox/`, `--lab` runs the Lab and a real rehearsal there,
and `--experiments` tries things on real servers and writes down what happened. All three need that same flag, and what
they've found so far is in [docs/FINDINGS.md](docs/FINDINGS.md).

The design is explained in [docs/PLAN.md](docs/PLAN.md) and [brand/README.md](brand/README.md).

## Releasing

Set the version in `Sources/GilaMonsterCore/Support.swift`, then push a tag such as `v0.1.0`. GitHub Actions tests it,
builds a universal app and publishes the `.dmg` and `.zip`.

## License

GPL 3.0 only (GPL-3.0-only). Copyright (C) 2026 EXTANT APE. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Bundled fonts keep their own SIL Open Font License, and the slicer port keeps its MIT notice. Releases before this change were MIT and stay MIT.

### What this means for you

A plain summary, not the license itself. The LICENSE file is what counts.

- **People using it:** use it for anything, at home or at work, free.
- **If you change it for yourself:** go ahead. Changes you keep to yourself stay yours.
- **If you share or sell a copy, changed or not:** give everyone who gets it the full source code under GPL 3.0, and keep the copyright and license notices.
- **If you build it into your own app and share that:** your whole app has to be GPL 3.0 too.
- **Businesses:** you can use it freely, but you can't ship a closed version.
