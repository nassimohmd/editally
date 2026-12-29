#!/bin/sh
# Nightly backup of the Trimtime server's data, run by the "backup" service in docker-compose.yml.
# At BACKUP_TIME (in TZ) it writes a dated folder to /backups with a consistent copy of the
# database and the key that keeps people signed in, and keeps the newest BACKUP_KEEP_DAYS.
#
# Point BACKUP_DIR in .env at another disk, or a folder that leaves the machine.
#
# To restore, see "Look after it" in README.md.
#
#   backup.sh         back up now, then every night
#   backup.sh once    back up now and stop; fails if that didn't work
set -eu

DATA="${DATA_DIR:-/data}"
OUT="${BACKUP_OUT:-/backups}"
TIME="${BACKUP_TIME:-03:15}"
KEEP="${BACKUP_KEEP_DAYS:-14}"

backup() (
  set -eu
  dir="$OUT/trimtime-$(date +%Y-%m-%d)"
  # An empty folder here would look like a backup, so say so instead.
  [ -s "$DATA/team.sqlite" ] || { echo "backup: FAILED, there is no database in $DATA"; exit 1; }
  # Copied and checked inside the container first: SQLite is unreliable in shared Windows folders.
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  sqlite3 -cmd '.timeout 20000' "$DATA/team.sqlite" ".backup '$work/team.sqlite'"
  [ "$(sqlite3 "$work/team.sqlite" 'PRAGMA integrity_check;')" = "ok" ] || { echo "backup: FAILED, the copy is damaged"; exit 1; }
  devices=$(sqlite3 "$work/team.sqlite" 'SELECT COUNT(*) FROM devices;')
  if [ -f "$DATA/secret" ]; then cp "$DATA/secret" "$work/secret"; fi

  rm -rf "$dir.partial"
  mkdir -p "$dir.partial"
  cp "$work"/* "$dir.partial/"
  cmp "$work/team.sqlite" "$dir.partial/team.sqlite"
  rm -rf "$dir"
  mv "$dir.partial" "$dir"
  echo "backup: wrote $dir ($devices Macs)"
  # Keep the newest ones. Only folders this script made are ever removed.
  ls -1d "$OUT"/trimtime-????-??-?? | sort -r | tail -n +"$((KEEP + 1))" | while read -r old; do
    rm -rf "$old"
    echo "backup: removed $old"
  done
)

# In a condition, sh would carry on after a failed step, so the result is looked at afterwards.
attempt() {
  set +e
  backup
  result=$?
  set -e
  [ "$result" = 0 ] || echo "backup: FAILED at $(date), trying again next time"
}

if [ "${1:-}" = once ]; then
  backup
  exit
fi

# Stop at once when Docker asks.
trap 'exit 0' TERM INT
attempt
while true; do
  now=$(date +%s)
  next=$(date -d "$(date +%Y-%m-%d) $TIME" +%s)
  [ "$next" -gt "$now" ] || next=$((next + 86400))
  sleep $((next - now)) &
  wait $!
  attempt
done
