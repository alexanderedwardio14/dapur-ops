# shellcheck shell=bash disable=SC2154
# Sourced by integration.sh.
step "Monitoring"
kubectl --namespace monitoring port-forward service/grafana 3000:3000 >/dev/null 2>&1 &
retry 60 "Grafana answers" curl -sf -m 5 http://localhost:3000/api/health

# Asks Prometheus through Grafana, as the dashboard does. Prints one value per line.
query() {
  jq -n --arg expr "$1" '{from: "now-1h", to: "now", queries: [{refId: "A", expr: $expr, instant: true, range: false,
    datasource: {type: "prometheus", uid: "prometheus"}}]}' |
    curl -s -m 20 -H 'Content-Type: application/json' -d @- http://localhost:3000/api/ds/query |
    jq -r '.results.A.frames[]?.data.values[-1][]?'
}
gives() { [ "$(query "$1")" = "$2" ]; }
retry 300 "all metric sources are up" gives 'count(up == 1)' "$(grep -c 'job_name:' "$repo/kubernetes/apps/monitoring/prometheus/prometheus.yml")"
retry 60 "server metrics" gives 'count(node_memory_MemTotal_bytes)' 1
retry 120 "container metrics" gives 'count(count by (namespace) (container_memory_working_set_bytes{namespace="monitoring"}))' 1
retry 120 "application metrics" gives 'count(argocd_app_info{name="monitoring"})' 1

status=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"dashboard":{"title":"x"}}' http://localhost:3000/api/dashboards/db)
[ "$status" = 403 ] || fail "visitors can change Grafana ($status)"
prometheus=system:serviceaccount:monitoring:prometheus
[ "$(kubectl auth can-i list secrets --as="$prometheus" --all-namespaces 2>/dev/null)" = no ] || fail "Prometheus can read secrets"
echo "ok: Grafana is read-only and Prometheus cannot read secrets"

kubectl run probe --image=docker.io/library/busybox:1.37 --restart=Never --command -- sh -c '
  nslookup prometheus.monitoring.svc.cluster.local >/dev/null && echo dns-works
  for target in prometheus.monitoring:9090 grafana.monitoring:3000; do
    if wget -T 5 -qO /dev/null "http://$target/"; then echo "$target open"; fi
  done
  echo finished' >/dev/null
probe_done() { kubectl logs probe | grep finished >/dev/null; }
retry 120 "test pod ran" probe_done
kubectl logs probe | grep dns-works >/dev/null || fail "DNS in the test pod"
if kubectl logs probe | grep ' open'; then fail "other pods can reach monitoring"; fi
echo "ok: other pods cannot reach monitoring"

sudo systemctl stop prometheus-node-exporter
retry 600 "alert fires when a metric source stops" gives 'count(ALERTS{alertname="TargetDown", alertstate="firing"})' 1
sudo systemctl start prometheus-node-exporter
