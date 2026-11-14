#!/usr/bin/env bash
# Full physical backup with mariadb-backup, taken from a REPLICA so the primary carries no load.
# --slave-info writes the GTID position into the backup, so it can seed or rebuild a replica.
# Usage (on a replica):  sudo bash backup.sh      Env: BACKUP_BASE (default /var/backups/mariadb), KEEP (default 3)
set -euo pipefail

BASE="${BACKUP_BASE:-/var/backups/mariadb}"
KEEP="${KEEP:-3}"
TARGET="$BASE/full-$(date +%F-%H%M)"

mkdir -p "$BASE"
mariadb-backup --backup --slave-info --target-dir="$TARGET" --user=root
mariadb-backup --prepare --target-dir="$TARGET"

echo "Backup ready: $TARGET ($(du -sh "$TARGET" | cut -f1))"
echo "Replication position stored in the backup:"
cat "$TARGET/mariadb_backup_slave_info"

# Keep only the newest $KEEP backups
ls -1dt "$BASE"/full-* | tail -n +"$((KEEP + 1))" | xargs -r rm -rf
