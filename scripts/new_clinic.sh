#!/usr/bin/env bash
# Prepares clinics/<slug>/.env for one more clinic: fresh secrets and its own ports. Starts nothing.
# Usage: new_clinic.sh SLUG "Clinic name" ADMIN_EMAIL     (CLINICS_DIR overrides the folder)
set -euo pipefail
cd "$(dirname "$0")/.."
SLUG="${1:?short english name, e.g. smile}"; NAME="${2:?clinic name}"; EMAIL="${3:?admin email}"
[[ "$SLUG" =~ ^[a-z0-9-]+$ ]] || { echo "slug: lowercase letters, digits and - only" >&2; exit 1; }
BASE="${CLINICS_DIR:-clinics}"; DIR="$BASE/$SLUG"; [ -e "$DIR" ] && { echo "$DIR already exists" >&2; exit 1; }
N=$(find "$BASE" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
r() { openssl rand -hex "${1:-16}"; }
mkdir -p "$DIR"; umask 077
cat > "$DIR/.env" <<ENV
CLINIC_SLUG=$SLUG
CLINIC_NAME=$NAME
ADMIN_EMAIL=$EMAIL
ADMIN_PASSWORD=$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 14)
TIMEZONE=Asia/Dubai
CURRENCY=AED
COUNTRY_CODE=971
DASH_PORT=$((3100 + N))
N8N_PORT=$((5678 + N))
PUBLIC_N8N_URL=http://localhost:$((5678 + N))
POSTGRES_PASSWORD=$(r)
N8N_DB_PASSWORD=$(r)
DASHBOARD_DB_PASSWORD=$(r)
N8N_ENCRYPTION_KEY=$(r 24)
SESSION_SECRET=$(r 24)
STAFF_API_SECRET=$(r 24)
WEBFORM_SECRET=$(r 24)
META_VERIFY_TOKEN=$(r 12)
META_APP_SECRET=
EMBEDDINGS_API_KEY=
ENV
echo "created $DIR/.env  (admin password and secrets are inside; keep it private)"
echo "start: docker compose --env-file $DIR/.env -p $SLUG up -d --build"
