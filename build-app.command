#!/bin/bash
# Builds Trimtime.app, signs it, installs it to /Applications and launches it.
# Output is saved to build-log.txt next to this file.
cd "$(dirname "$0")"
{
  echo "=== build $(date) ==="
  scripts/build.sh || exit 1
  pkill -x Trimtime 2>/dev/null
  # Old names: EditorTime, then Editally. Settings and history carry over on first launch.
  pkill -x EditorTime 2>/dev/null
  pkill -x Editally 2>/dev/null
  rm -rf ~/Applications/EditorTime.app ~/Applications/Editally.app ~/Applications/Trimtime.app
  sleep 1
  rm -rf /Applications/Trimtime.app
  cp -R build/Trimtime.app /Applications/
  open /Applications/Trimtime.app && echo "INSTALLED AND LAUNCHED: /Applications/Trimtime.app"
} 2>&1 | tee build-log.txt
