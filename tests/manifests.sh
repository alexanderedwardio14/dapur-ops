#!/usr/bin/env bash
# Builds every application the way Argo CD does and checks it against the Kubernetes schemas.
# Needs kubectl and kubeconform.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(sed -nE 's/^k3s_version: "?v([0-9]+\.[0-9]+)\..*/\1.0/p' ansible/roles/k3s/defaults/main.yml)
[ -n "$version" ] || { echo "Cannot read the K3s version" >&2; exit 1; }

for app in kubernetes/apps/*/; do
  echo "== $app (Kubernetes $version)"
  if [ -f "$app/kustomization.yaml" ]; then
    kubectl kustomize "$app"
  else
    cat "$app"/*.yaml
  fi | kubeconform -strict -summary -kubernetes-version "$version"
done
