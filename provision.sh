#!/usr/bin/env bash
#
# provision.sh — bring up the monitor-alert stack fully wired.
#
#   1. guard: refuse to start until targets/node_exporter.json is filled in
#   2. download Grafana dashboard 24784 (gnetId) and pin the datasource
#   3. ensure Grafana datasource + dashboard-provider config exist
#   4. docker compose up -d
#
# Re-runnable: every step is idempotent.
#
# This is the ONLY supported way to start the stack. Plain `docker compose up`
# skips the dashboard download, so Grafana comes up with an empty dashboard
# folder (no error, just no dashboards).

set -euo pipefail

cd "$(dirname "$0")"

DASHBOARD_ID=24784
DASHBOARD_OUT="grafana/provisioning/dashboards/node-exporter-${DASHBOARD_ID}.json"
TARGETS_FILE="targets/node_exporter.json"
GNET_URL="https://grafana.com/api/dashboards/${DASHBOARD_ID}/revisions/latest/download"

info() { printf '\033[0;32m[provision]\033[0m %s\n' "$*"; }
err()  { printf '\033[0;31m[provision] ERROR:\033[0m %s\n' "$*" >&2; }

# --- 1. guard: node_exporter targets must be filled in -----------------------
if [ ! -f "$TARGETS_FILE" ]; then
  err "$TARGETS_FILE is missing."
  exit 1
fi
if grep -q 'CHANGE_ME' "$TARGETS_FILE"; then
  err "$TARGETS_FILE still contains the CHANGE_ME placeholder."
  err "Edit it with your real node_exporter targets, e.g.:"
  err '  [ { "targets": ["10.0.0.5:9100"], "labels": { "hostname": "web-01" } } ]'
  exit 1
fi
info "targets ok: $TARGETS_FILE"

# --- 2. download + pin dashboard 24784 -------------------------------------
info "downloading Grafana dashboard ${DASHBOARD_ID} ..."
tmp="$(mktemp)"
if ! curl -fsSL "$GNET_URL" -o "$tmp"; then
  err "failed to download dashboard from $GNET_URL"
  rm -f "$tmp"
  exit 1
fi

# Pin the datasource: dashboard 24784 references it as "${DS_PROMETHEUS}".
# Repoint every occurrence at the provisioned datasource (uid: prometheus)
# and drop the now-unused __inputs / __requires import metadata.
if command -v jq >/dev/null 2>&1; then
  jq 'del(.__inputs, .__requires)
      | walk(if type == "string" then gsub("\\$\\{DS_PROMETHEUS\\}"; "prometheus") else . end)' \
    "$tmp" > "$DASHBOARD_OUT"
else
  info "jq not found — falling back to sed (datasource still pinned)"
  sed 's/\${DS_PROMETHEUS}/prometheus/g' "$tmp" > "$DASHBOARD_OUT"
fi
rm -f "$tmp"
info "wrote $DASHBOARD_OUT"

# --- 3. datasource + provider config (idempotent) --------------------------
mkdir -p grafana/provisioning/datasources grafana/provisioning/dashboards

if [ ! -f grafana/provisioning/datasources/prometheus.yml ]; then
  cat > grafana/provisioning/datasources/prometheus.yml <<'YAML'
apiVersion: 1

datasources:
- name: Prometheus
  uid: prometheus
  type: prometheus
  access: proxy
  url: http://prometheus:9090
  isDefault: true
  editable: false
YAML
  info "created grafana/provisioning/datasources/prometheus.yml"
fi

if [ ! -f grafana/provisioning/dashboards/provider.yml ]; then
  cat > grafana/provisioning/dashboards/provider.yml <<'YAML'
apiVersion: 1

providers:
- name: 'default'
  orgId: 1
  folder: ''
  type: file
  disableDeletion: false
  updateIntervalSeconds: 30
  allowUiUpdates: true
  options:
    path: /etc/grafana/provisioning/dashboards
    foldersFromFilesStructure: false
YAML
  info "created grafana/provisioning/dashboards/provider.yml"
fi

# --- 4. up ----------------------------------------------------------------
info "starting stack ..."
docker compose up -d

info "done."
info "  Prometheus  -> http://localhost:8011"
info "  Grafana     -> http://localhost:8012  (admin / admin)"
info "  Uptime Kuma -> http://localhost:3001"
