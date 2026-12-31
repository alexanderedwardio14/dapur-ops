#!/bin/sh
# Step 1 of the backup job: dump the database.
# The file is called ".unverified" until step 2 has restored it.
set -eu

backup_dir=${BACKUP_DIR:-/backups}
work_dir=${WORK_DIR:-/work}
stamp=$(date -u +%Y%m%dT%H%M%SZ)

# The network rules for a new pod need a few seconds. Until then, connections are refused.
tries=0
until pg_isready --quiet; do
  tries=$((tries + 1))
  if [ "$tries" -ge 60 ]; then
    echo "The database did not answer within two minutes" >&2
    exit 1
  fi
  sleep 2
done

# Leave a mark in the database. Finding it after the restore proves that the
# backup holds the data of this run, not something old or empty.
psql --quiet --set=ON_ERROR_STOP=1 --set=stamp="$stamp" <<'SQL'
SET client_min_messages = warning;
CREATE SCHEMA IF NOT EXISTS dapur_backup;
CREATE TABLE IF NOT EXISTS dapur_backup.marker (stamp text PRIMARY KEY);
DELETE FROM dapur_backup.marker;
INSERT INTO dapur_backup.marker VALUES (:'stamp');
SQL

umask 077
pg_dump --format=custom --file="$backup_dir/$stamp.dump.unverified"
echo "$stamp" >"$work_dir/stamp"
echo "Dumped $stamp ($(stat -c %s "$backup_dir/$stamp.dump.unverified") bytes)"
