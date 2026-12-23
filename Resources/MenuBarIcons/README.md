# Menu-bar icon

Trimtime shows its glyph (`trimtime.png` in this folder) in the menu bar. It looks the same whether or not time is being counted; click it to see what's being tracked.

To use your own icon instead:

- **File name:** `trimtime.png`, or `trimtime.pdf` for a vector icon (a PDF wins if both exist).
- **Colour:** only the shape matters. Draw it in black on a transparent background. macOS tints it white or black to match the menu bar, like every other menu-bar icon, so colours are ignored.
- **Size:** it's drawn 18 points tall. For PNG, make it at least 36 px tall so it's sharp on Retina screens. Trim empty margins, or it will look small.

Put the file in either place:

1. `~/Library/Application Support/Trimtime/Icons/`, then quit and reopen Trimtime. No rebuild is needed.
2. This folder (replacing `trimtime.png`), then run `build-app.command` again to bundle it into the app.

The first one wins.
