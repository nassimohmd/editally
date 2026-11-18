#!/bin/bash
# Builds and runs the editor detection probe; output goes to probe-log.txt next to this file.
cd "$(dirname "$0")"
LOG=probe-log.txt
{
  echo "=== $(date) ==="
  sw_vers
  xcode-select -p 2>&1
  swift --version 2>&1 | head -2
  echo "--- apps ---"
  ls /Applications | grep -iE "davinci|premiere|after effects|final cut"
  ls "/Applications/DaVinci Resolve" 2>/dev/null
  echo "--- build ---"
  swiftc -O EditorProbe.swift -o editor-probe 2>&1 && echo "BUILD OK" || echo "BUILD FAILED"
} 2>&1 | tee "$LOG"
if [ -x ./editor-probe ]; then
  ./editor-probe --seconds 60 2>&1 | tee -a "$LOG"
fi
echo "=== finished $(date) ===" | tee -a "$LOG"
