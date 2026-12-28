#!/usr/bin/env bash
# Full test on a real n8n. Development server only. Needs PG superuser env vars, Node 22, n8n (set N8N_BIN).
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${ALLOW_TEST_RESET:-}" = 1 ] || { echo "Refusing: set ALLOW_TEST_RESET=1 on a development server only"; exit 1; }
N8N_BIN="${N8N_BIN:-n8n}"; TMP="$(mktemp -d)"; export MOCK_LOG="$TMP/mock.log"; touch "$MOCK_LOG"
export N8N_USER_FOLDER="$TMP" N8N_ENCRYPTION_KEY=test-only N8N_PORT=5678 N8N_LISTEN_ADDRESS=127.0.0.1 \
  N8N_BLOCK_ENV_ACCESS_IN_NODE=false NODE_FUNCTION_ALLOW_BUILTIN=crypto N8N_DIAGNOSTICS_ENABLED=false \
  N8N_VERSION_NOTIFICATIONS_ENABLED=false N8N_TEMPLATES_ENABLED=false \
  META_APP_SECRET=test-app-secret META_VERIFY_TOKEN=test-verify WEBFORM_SECRET=test-web-secret STAFF_API_SECRET=test-staff-secret
D=clinic_e2e; dropdb --if-exists $D; createdb $D
for f in db/0*.sql; do psql -q -v ON_ERROR_STOP=1 -d $D -f "$f" 2>&1 | grep -v NOTICE || true; done
psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d $D -f db/seed.sql
psql -q -v ON_ERROR_STOP=1 -d $D <<'SQL'
UPDATE settings SET value = value || '{"base_url":"http://127.0.0.1:11555/v1"}' WHERE key='embeddings';
UPDATE settings SET value = '{"enabled":true,"model":"mock-model"}' WHERE key='ai_model';
UPDATE settings SET value = '{"graph_url":"http://127.0.0.1:11555/graph","whatsapp_phone_number_id":"111","media_base_url":"https://example.test/media/"}' WHERE key='channels';
UPDATE settings SET value = '{"enabled":false,"message_limit":5,"owner_phone":"+00000099111"}' WHERE key='demo_mode';
UPDATE settings SET value = value || '{"emergency_number":"998"}' WHERE key='clinic';
UPDATE templates SET approved = true WHERE name = 'demo_alert';   -- stands for Meta approval
-- clock independent: open all day every day, no quiet hours
UPDATE settings SET value = value || '{"send_from":"00:00","send_to":"23:59","escalation_phone":"+00000088111"}' WHERE key='rules';
DELETE FROM working_hours;
INSERT INTO working_hours SELECT d, w, '00:00', '23:59' FROM generate_series(1,3) d, generate_series(0,6) w;
INSERT INTO users(email, name, role, password_hash) VALUES ('rec2@demo.test', 'R2', 'reception', 'x');
ALTER ROLE n8n_user PASSWORD 'test-only';
SQL
cat > "$TMP/creds.json" <<JSON
[{"id":"pgClinic","name":"Clinic Postgres","type":"postgres","data":{"host":"127.0.0.1","port":5432,"database":"$D","user":"n8n_user","password":"test-only","ssl":"disable"}},
 {"id":"llm","name":"AI provider","type":"openAiApi","data":{"apiKey":"test","url":"http://127.0.0.1:11555/v1"}},
 {"id":"meta","name":"Meta token","type":"httpHeaderAuth","data":{"name":"Authorization","value":"Bearer test"}},
 {"id":"emb","name":"Embeddings key","type":"httpHeaderAuth","data":{"name":"Authorization","value":"Bearer test"}}]
JSON
node tests/mock_services.mjs & MOCK=$!
N8N_PID=""
trap 'kill $MOCK $N8N_PID 2>/dev/null; psql -qc "ALTER ROLE n8n_user LOGIN PASSWORD NULL"; cp "$TMP/n8n.log" /tmp/n8n-e2e.log 2>/dev/null; cp "$MOCK_LOG" /tmp/mock-e2e.log 2>/dev/null; rm -rf "$TMP"' EXIT
for i in $(seq 100); do (echo > /dev/tcp/127.0.0.1/11555) 2>/dev/null && break; sleep 0.2; done
PGUSER=n8n_user PGPASSWORD=test-only PGDATABASE=$D EMBEDDINGS_API_KEY=test node scripts/rag.mjs index
"$N8N_BIN" import:credentials --input="$TMP/creds.json"
mkdir "$TMP/wf"; cp n8n/*.json "$TMP/wf/"
# tick every 3 seconds in the test instead of every 2 minutes
node -e 'const f=process.argv[1],fs=require("fs"),w=JSON.parse(fs.readFileSync(f));w.nodes[0].parameters.rule.interval=[{field:"seconds",secondsInterval:3}];fs.writeFileSync(f,JSON.stringify(w))' "$TMP/wf/wf-scheduler.json"
"$N8N_BIN" import:workflow --separate --input="$TMP/wf"
"$N8N_BIN" publish:workflow --id=wfSendMessage001
"$N8N_BIN" publish:workflow --id=wfInbound0000001
"$N8N_BIN" publish:workflow --id=wfScheduler00001
"$N8N_BIN" publish:workflow --id=wfStaffApi000001
"$N8N_BIN" start > "$TMP/n8n.log" 2>&1 & N8N_PID=$!
for i in $(seq 1 90); do curl -sf http://127.0.0.1:5678/healthz/readiness >/dev/null && break; sleep 1; done
sleep 3
PGDATABASE=$D ${E2E_CMD:-node tests/e2e.mjs}
