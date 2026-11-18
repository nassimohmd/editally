# Editally

**Automatic time tracking for video editors, on macOS.** Open a project in DaVinci Resolve, Premiere Pro or After Effects, or open Photoshop or Lightroom, and Editally starts counting. Walk away and it stops. No timers, no account, and nothing leaves your Mac.

> Status: early development (v0.1). Expect rough edges.

## What it does

- **Tracks by project, automatically.** Time is logged against whichever project is in front.
- **Quick looks don't split sessions.** When you switch to another app or project, it has to stay in front for the minimum session length (3 min by default, adjustable) before a new session starts. Shorter visits stay in the current session.
- **Choose which apps to track.** Each app can be switched off in Settings.
- **Monochrome menu-bar icon** showing which app is being tracked. You can replace the icons with your own.
- **Says when detection can't work**, in one line in the menu (for example, Accessibility turned off).
- **Works with free DaVinci Resolve.** Editally reads which project database Resolve has open, so it needs no scripting API and no Studio licence.
- **Ignores idle time.** After a few minutes without keyboard or mouse input (2–30 min, your choice) the clock stops, and locking the screen stops it at once.
- **Lets you tidy up.** Rename, merge, split and archive projects, and add, edit or delete sessions. Renames and merges never delete time.
- **Dashboard** for today, this week, this month or all time: total time, a projects donut with a breakdown, an activity chart (by hour, day or month), peak day and daily average.
- **Compact menu bar.** Today's total shows as `2h` by default; choose full (`2h 05m`), decimal (`2.1h`) or icon only.
- **Optional daily goal**, shown as progress in the menu.
- **CSV export** of every session.

## How projects are detected

| Editor | Method | Permission |
| --- | --- | --- |
| DaVinci Resolve (Free and Studio) | The open project's `Project.db` file; its folder name is the project name. Window title as fallback | None |
| Premiere Pro | Window title, which is the full `.prproj` path | Accessibility |
| After Effects | The window's document path (`.aep`) | Accessibility |
| Photoshop, Lightroom, Lightroom Classic | Time in the app (one project per app) | None |

Resolve's placeholder "Untitled Project", which appears briefly while projects load, is never counted. A Project Manager flash or a project load shorter than 15 seconds doesn't end the session.

Idle time comes from the system's seconds-since-last-input counter. Editally never records keystrokes, screen contents, footage or file contents.

## Install (build from source)

Requires macOS 13+ on Apple Silicon and the Xcode Command Line Tools (`xcode-select --install`).

1. Clone this repo.
2. Double-click `build-app.command`. It compiles the app, installs it to `~/Applications/Editally.app` and opens it.
3. Allow **Accessibility** when asked (needed for Premiere and After Effects only), then reopen the app.

A signed, notarised download is planned.

## Custom menu-bar icons

Add a black-on-transparent PNG or PDF to `~/Library/Application Support/Editally/Icons/`, then reopen Editally. See [Resources/MenuBarIcons/README.md](Resources/MenuBarIcons/README.md) for file names and sizes.

## Your data

Everything lives in one SQLite file: `~/Library/Application Support/Editally/tracker.sqlite`. Back it up, query it, or delete it. Nothing is sent anywhere.

## Roadmap

- Signed and notarised releases
- Billable rates per project and client
- Optional self-hosted team dashboard
- Resolve Studio extras via its scripting API (page, timeline, playback and render time)

## Contributing

Issues and pull requests are welcome. Please open an issue before starting large changes.

## License

[MIT](LICENSE)
