#!/bin/sh
# Step 2 of the backup job: restore the dump into an empty, throwaway database.
# Only a dump that passes becomes a real backup. It has no access to the real database.
set -eu

backup_dir=${BACKUP_DIR:-/backups}
status_dir=${STATUS_DIR:-/status}
work_dir=${WORK_DIR:-/work}
keep_days=${KEEP_DAYS:-7}
stamp=$(cat "$work_dir/stamp")
dump="$backup_dir/$stamp.dump"

export PGHOST="$work_dir" PGUSER=app PGDATABASE=restored
rm -rf "$work_dir/data"
initdb --pgdata="$work_dir/data" --username="$PGUSER" --auth=trust >/dev/null
trap 'pg_ctl --pgdata="$work_dir/data" --mode=immediate stop >/dev/null || true' EXIT
pg_ctl --pgdata="$work_dir/data" --wait --log="$work_dir/postgres.log" \
  --options="-c listen_addresses='' -c unix_socket_directories='$work_dir'" start >/dev/null

createdb "$PGDATABASE"
pg_restore --exit-on-error --dbname="$PGDATABASE" "$dump.unverified"

found=$(psql --no-align --tuples-only --command='SELECT stamp FROM dapur_backup.marker')
if [ "$found" != "$stamp" ]; then
  echo "Restore test FAILED: expected mark $stamp, found '$found'" >&2
  exit 1
fi

mv "$dump.unverified" "$dump"
ln -sfn "$stamp.dump" "$backup_dir/latest.dump"

# Prometheus reads this file through the backup-status service.
cat >"$status_dir/metrics.new" <<EOF
# TYPE dapur_backup_last_verified_timestamp_seconds gauge
dapur_backup_last_verified_timestamp_seconds $(date +%s)
# TYPE dapur_backup_size_bytes gauge
dapur_backup_size_bytes $(stat -c %s "$dump")
EOF
chmod 644 "$status_dir/metrics.new"
mv "$status_dir/metrics.new" "$status_dir/metrics"

# Old files go only now, after a newer backup has been proven.
find "$backup_dir" -name '*.dump' -type f -mtime "+$keep_days" -delete
find "$backup_dir" -name '*.unverified' -type f -mtime +1 -delete
echo "Verified $stamp by restoring it"
