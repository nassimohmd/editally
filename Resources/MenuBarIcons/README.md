# Menu-bar icons

Editally shows which app is being tracked with a small monochrome icon. By default it draws a lettered badge (DR, Pr, Ae, Ps, LrC, Lr): solid while time is being counted, outlined when it isn't.

To use your own icons, make one file per app:

| App | File name |
| --- | --- |
| DaVinci Resolve | `resolve.png` |
| Premiere Pro | `premiere.png` |
| After Effects | `aftereffects.png` |
| Photoshop | `photoshop.png` |
| Lightroom Classic | `lightroom-classic.png` |
| Lightroom | `lightroom.png` |

- **Format:** PNG with transparency, or a vector PDF (`.pdf` instead of `.png`; a PDF wins if both exist).
- **Colour:** only the shape matters. Draw it in black on a transparent background. macOS tints it white or black to match the menu bar, like every other menu-bar icon, so colours are ignored.
- **Size:** 16 points tall. For PNG, make it 32 px tall so it's sharp on Retina screens. Any width works.
- **Not tracking:** the same icon is shown at lower opacity.

Put the files in either place:

1. `~/Library/Application Support/Editally/Icons/`, then quit and reopen Editally. No rebuild is needed.
2. This folder, then run `build-app.command` again to bundle them into the app.

The first one wins. You only need files for the apps you want to change; the others keep the built-in badge.
