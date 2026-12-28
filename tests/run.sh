#!/usr/bin/env bash
# Needs a PostgreSQL superuser through PGHOST/PGUSER/PGPASSWORD, pgvector, Node 20+. Recreates 2 TEST databases.
set -euo pipefail
cd "$(dirname "$0")/.."
# This script changes the cluster-wide n8n_user password: never run it on a clinic server
[ "${ALLOW_TEST_RESET:-}" = 1 ] || { echo "Refusing: set ALLOW_TEST_RESET=1 on a development server only"; exit 1; }
migrate() { dropdb --if-exists "$1"; createdb "$1"; for f in db/0*.sql; do psql -q -v ON_ERROR_STOP=1 -d "$1" -f "$f"; done; }
migrate clinic_test_c; psql -q -d clinic_test_c -f tests/constraints.sql
migrate clinic_test
psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d clinic_test -f db/seed.sql
# RAG first: phase2.sql changes data
psql -qc "ALTER ROLE n8n_user PASSWORD 'test-only'"
psql -qc "UPDATE settings SET value = value || '{\"base_url\":\"http://127.0.0.1:11555/v1\"}' WHERE key='embeddings'" -d clinic_test
export MOCK_LOG="$(mktemp)"
node tests/mock_services.mjs & MOCK=$!
trap 'kill $MOCK; psql -qc "ALTER ROLE n8n_user PASSWORD NULL"' EXIT
for i in $(seq 100); do (echo > /dev/tcp/127.0.0.1/11555) 2>/dev/null && break; sleep 0.2; done
PGUSER=n8n_user PGPASSWORD=test-only PGDATABASE=clinic_test node tests/rag.test.mjs
psql -q -d clinic_test -f tests/phase2.sql
migrate clinic_test_3; psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d clinic_test_3 -f db/seed.sql; psql -q -d clinic_test_3 -f tests/phase3.sql
migrate clinic_test_4; psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d clinic_test_4 -f db/seed.sql; psql -q -d clinic_test_4 -f tests/phase4.sql
migrate clinic_test_5; psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d clinic_test_5 -f db/seed.sql; psql -q -d clinic_test_5 -f tests/phase5.sql
migrate clinic_test_i; psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d clinic_test_i -f db/seed.sql; PGDATABASE=clinic_test_i node tests/import.test.mjs
PGDATABASE=clinic_test_i node tests/concurrency.test.mjs
bash tests/clone.sh
echo ALL TESTS PASSED
