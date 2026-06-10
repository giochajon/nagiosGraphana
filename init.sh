#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# init.sh  —  Generate configs and start (or reload) the monitoring stack.
#
# Usage:
#   ./init.sh           First-time start
#   ./init.sh --reload  Regenerate configs and reload running services
# ---------------------------------------------------------------------------
set -euo pipefail

RELOAD=false
[[ "${1:-}" == "--reload" ]] && RELOAD=true

# ── Prerequisites ────────────────────────────────────────────────────────────
command -v docker   >/dev/null 2>&1 || { echo "ERROR: docker is not installed."; exit 1; }
command -v python3  >/dev/null 2>&1 || { echo "ERROR: python3 is not installed."; exit 1; }

if ! python3 -c "import yaml" 2>/dev/null; then
    echo "Installing pyyaml..."
    pip3 install pyyaml --quiet
fi

# ── Generate Prometheus + Nagios configs ─────────────────────────────────────
echo "==> Generating configurations from hosts.yml..."
python3 generate-configs.py

# ── Create nagios objects/hosts dir if it doesn't exist ──────────────────────
mkdir -p nagios/etc/objects/hosts

if $RELOAD; then
    echo ""
    echo "==> Reloading services..."
    docker compose kill -s HUP prometheus 2>/dev/null || docker compose restart prometheus
    docker compose exec nagios bash -c "kill -HUP \$(cat /var/run/nagios/nagios.lock)" 2>/dev/null \
        || docker compose restart nagios
    echo "Done. Services reloaded."
else
    echo ""
    echo "==> Starting Docker stack..."
    docker compose up -d --remove-orphans
    echo ""
    echo "Stack is up!"
    echo ""
    echo "  Grafana  → http://localhost:8069   (${GRAFANA_USER:-admin} / ${GRAFANA_PASSWORD:-admin})"
    echo "  Nagios   → http://localhost:8068/nagios  (${NAGIOS_USER:-nagiosadmin} / ${NAGIOS_PASSWORD:-nagios})"
    echo "  Prometheus → http://localhost:9090"
    echo ""
    echo "To add/remove hosts, edit hosts.yml and run:  ./init.sh --reload"
fi
