# shellcheck shell=bash disable=SC2154
# Sourced by integration.sh, after 10-monitoring.sh, whose Grafana connection it uses.
step "Database backup and restore test"
sql() { kubectl --namespace database exec deploy/postgres -c postgres -- psql -U app -d app -AtXc "$1"; }
job_is() { [ "$(kubectl --namespace database get job "$1" -o "jsonpath={.status.conditions[?(@.type==\"$2\")].status}")" = True ]; }

secret_before=$(kubectl --namespace database get secret postgres -o 'jsonpath={.metadata.uid}')
[ -n "$secret_before" ] || fail "no database password"
sql "CREATE TABLE orders AS SELECT g AS id, 'dish ' || g AS dish FROM generate_series(1, 1000) g" >/dev/null

kubectl --namespace database create job first --from=cronjob/postgres-backup >/dev/null
retry 300 "backup made and restored" job_is first Complete
kubectl --namespace database logs job/first -c restore-test | tail -n 1

# The README's restore steps, after losing a table.
sql "DROP TABLE orders" >/dev/null
kubectl --namespace database exec deploy/postgres -c postgres -- \
  pg_restore -U app -d app --clean --if-exists --single-transaction /backups/latest.dump
[ "$(sql 'SELECT count(*) FROM orders')" = 1000 ] || fail "table did not come back"
echo "ok: a lost table came back from the backup"

retry 180 "Prometheus sees the new backup" gives 'count(time() - dapur_backup_last_verified_timestamp_seconds < 3600)' 1

kubectl run dbprobe --image=docker.io/library/busybox:1.37 --restart=Never --command -- sh -c '
  nslookup postgres.database.svc.cluster.local >/dev/null && echo dns-works
  if nc -w 5 postgres.database 5432 </dev/null; then echo database open; fi
  echo finished' >/dev/null
dbprobe_done() { kubectl logs dbprobe | grep finished >/dev/null; }
retry 120 "test pod ran" dbprobe_done
kubectl logs dbprobe | grep dns-works >/dev/null || fail "DNS in the test pod"
if kubectl logs dbprobe | grep ' open'; then fail "other pods can reach the database"; fi
echo "ok: other pods cannot reach the database"
