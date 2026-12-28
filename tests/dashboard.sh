#!/usr/bin/env bash
# Run through e2e.sh (n8n must be up):  E2E_CMD="bash tests/dashboard.sh" bash tests/e2e.sh
set -euo pipefail
psql -qc "ALTER ROLE dashboard_login PASSWORD 'test-only'"
cd dashboard
export DATABASE_URL=postgres://dashboard_login:test-only@127.0.0.1:5432/clinic_e2e N8N_URL=http://127.0.0.1:5678 SESSION_SECRET=test-session COOKIE_SECURE=false EMBEDDINGS_API_KEY=test
npx next start -p 3100 >/tmp/next.log 2>&1 & NEXT=$!
trap 'kill $NEXT; pkill -f next-server || true; psql -qc "ALTER ROLE dashboard_login PASSWORD NULL"' EXIT
for i in $(seq 40); do curl -sf http://127.0.0.1:3100/login >/dev/null && break; sleep 1; done
python3 ../tests/dashboard_ui.py
