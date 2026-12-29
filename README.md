# Trimtime

**Automatic time tracking for video editors, on macOS.** Open a project in DaVinci Resolve, Premiere Pro or After Effects, or open Photoshop or Lightroom, and Trimtime starts counting. Walk away and it stops. No timers, no account, and nothing leaves your Mac unless you join a team.

> Status: early development (v0.1). Expect rough edges.

## What it does

- **Tracks by project, automatically.** Time is logged against whichever project is in front.
- **Quick looks don't split sessions.** When you switch to another app or project, it has to stay in front for the minimum session length (3 min by default, adjustable) before a new session starts. Shorter visits stay in the current session.
- **Choose which apps to track.** Each app can be switched off in Settings.
- **Monochrome menu-bar icon**: the Trimtime glyph. Click it to see what's being tracked. You can replace it with your own.
- **Says when detection can't work**, in one line in the menu (for example, Accessibility turned off).
- **Works with free DaVinci Resolve.** Trimtime reads which project database Resolve has open, so it needs no scripting API and no Studio licence.
- **Ignores idle time.** After a few minutes without keyboard or mouse input (2–30 min, your choice) the clock stops, and locking the screen stops it at once.
- **Lets you tidy up.** Rename, merge, split and archive projects, and add, edit or delete sessions. Renames and merges never delete time.
- **Add time by hand from the menu bar**, for calls, messages and work away from the Mac: pick a project, the minutes and the day. It counts like tracked time. The optional note stays on your Mac.
- **Dashboard** for today, this week, this month or all time: total time, a projects donut with a breakdown, an activity chart (by hour, day or month), peak day and daily average.
- **Quiet menu bar.** Just the icon by default. In Settings you can also show today's total: rounded (`2h`), full (`2h 05m`) or decimal (`2.1h`).
- **Optional daily goal**, shown as progress in the menu.
- **CSV export** of every session.
- **Optional team dashboard** on a server you host yourself, showing where the team's time goes by project. See [Team sync](#team-sync).

## How projects are detected

| Editor | Method | Permission |
| --- | --- | --- |
| DaVinci Resolve (Free and Studio) | The open project's `Project.db` file; its folder name is the project name. Window title as fallback | None |
| Premiere Pro | Window title, which is the full `.prproj` path | Accessibility |
| After Effects | The window's document path (`.aep`) | Accessibility |
| Photoshop, Lightroom, Lightroom Classic | Time in the app (one project per app) | None |

Resolve's placeholder "Untitled Project", which appears briefly while projects load, is never counted. A Project Manager flash or a project load shorter than 15 seconds doesn't end the session.

Idle time comes from the system's seconds-since-last-input counter. Trimtime never records keystrokes, screen contents, footage or file contents.

## Install (build from source)

Requires macOS 13+ on Apple Silicon and the Xcode Command Line Tools (`xcode-select --install`).

1. Clone this repo.
2. Double-click `build-app.command`. It compiles the app, installs it to `/Applications/Trimtime.app` and opens it.
3. Allow **Accessibility** when asked (needed for Premiere and After Effects only), then reopen the app.

A signed, notarised download is planned.

## Custom menu-bar icon

The menu bar shows Trimtime's glyph. To use your own, add a black-on-transparent `trimtime.png` or `trimtime.pdf` to `~/Library/Application Support/Trimtime/Icons/`, then reopen Trimtime. See [Resources/MenuBarIcons/README.md](Resources/MenuBarIcons/README.md).

## Your data

Everything lives in one SQLite file: `~/Library/Application Support/Trimtime/tracker.sqlite`. Back it up, query it, or delete it. Nothing is sent anywhere unless you join a team.

### Coming from Editally or EditorTime

Trimtime copies your history over the first time it opens, and leaves the old folder in `~/Library/Application Support` as a backup. Open Trimtime once **before** you delete the old app, and don't delete the old app with a cleaner such as AppCleaner: those delete its history too.

## Team sync

A team can run its own small server and see, on one web page, which projects its time goes into. It is about projects, not people: the dashboard shows no hours per person, no start or end times and no live status. It's off until you join in **Settings → Team sync** with the server's address and the team key.

**What gets sent:** your name, and one total per project and day, like "Hotel Launch, 17 Dec, 2h". **What never leaves your Mac:** start and end times, breaks, notes, apps and file paths.

To add everyone's time up without counting anything twice, the server keeps each Mac's daily totals separately. The dashboard, its CSV and the AI connector never show them per person, but whoever runs the server could read them in its database.

You choose which projects are shared, and whether time from before you joined is included. Photoshop and Lightroom are tracked as time in the app, so they appear as projects with those names; turn them off under **Shared projects** if you don't want that. **Private keywords** keeps every project with a certain word in its name on your Mac, including ones you start later: they're tracked and shown to you as usual, but never sent. Whole words count, in any capitals. When you disconnect you can also remove everything you sent.

To set up a server, see [server/README.md](server/README.md).

## Roadmap

- Signed and notarised releases
- Billable rates per project and client
- Resolve Studio extras via its scripting API (page, timeline, playback and render time)

## Contributing

Issues and pull requests are welcome. Please open an issue before starting large changes.

## License

[MIT](LICENSE)

## Releasing updates

Trimtime updates itself with [Sparkle](https://sparkle-project.org). To ship a new version:

```bash
scripts/release.sh 0.2.0 notes.md
```

This bumps the version, builds and signs the app, then writes `releases/0.2.0/Trimtime-0.2.0.zip` and `appcast.xml`. Attach both to a GitHub release tagged `v0.2.0`. Installed copies find it at their next daily check, or immediately from Settings → Check for Updates….

- The first run creates the update-signing key in your login Keychain. Back it up with `Vendor/sparkle-bin/generate_keys -x key-backup`. If you lose it, installed copies can't take updates any more.
- The feed address and the signing identity are set in `scripts/config.sh`. The repository must be public.
