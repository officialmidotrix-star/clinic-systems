#!/usr/bin/env bash
# Load test on a scratch database (never on a clinic server). Prints milliseconds per query as the dashboard runs it.
set -euo pipefail
cd "$(dirname "$0")/.."
D=clinic_perf; dropdb --if-exists $D; createdb $D
for f in db/0*.sql; do psql -q -v ON_ERROR_STOP=1 -d $D -f "$f" >/dev/null 2>&1; done
psql -q -v ON_ERROR_STOP=1 -v pwd=x1234567 -d $D -f db/seed.sql >/dev/null
psql -q -v ON_ERROR_STOP=1 -d $D >/dev/null <<'SQL'
INSERT INTO patients(full_name, phone, status, last_visit) SELECT 'مريض ' || i, '+97150' || lpad(i::text, 7, '0'), 'active', current_date - (i % 300) FROM generate_series(1, 8000) i;
INSERT INTO identities SELECT id, 'whatsapp', substr(phone, 2) FROM patients WHERE id > 36;
INSERT INTO conversations(patient_id, channel, last_inbound_at) SELECT id, 'whatsapp', now() - (id % 90) * interval '1 day' - (id % 24) * interval '1 hour' FROM patients WHERE id > 36 ON CONFLICT DO NOTHING;
INSERT INTO messages(conversation_id, channel, external_id, direction, sender, body, created_at)
  SELECT c.id, 'whatsapp', 'p-' || c.id || '-' || g, CASE WHEN g % 2 = 1 THEN 'in' ELSE 'out' END, CASE WHEN g % 2 = 1 THEN 'patient' ELSE 'bot' END, 'رسالة اختبار رقم ' || g, c.last_inbound_at - (12 - g) * interval '1 minute'
  FROM conversations c, generate_series(1, 12) g WHERE c.id > 3;
INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source, status, created_at)
  SELECT 37 + ((d * 7919 + o * 13 + h) % 8000 + 8000) % 8000, d, CASE d WHEN 3 THEN 8 ELSE 1 END, ((current_date + o) + make_interval(hours => h)) AT TIME ZONE 'Asia/Dubai', 'phone', 'attended', now() - interval '800 days'
  FROM generate_series(1, 3) d, generate_series(-800, -100) o, generate_series(9, 16) h;
UPDATE settings SET value = value || '{"enabled":false}' WHERE key = 'demo_mode';   -- a real clinic does not run in demo mode
ANALYZE;
SQL
echo "rows: patients=$(psql -Atd $D -c 'select count(*) from patients') messages=$(psql -Atd $D -c 'select count(*) from messages') appointments=$(psql -Atd $D -c 'select count(*) from appointments')"
ms() { psql -Atqd $D -c "SET ROLE ${2:-app_reception}; SELECT set_config('app.user_id', '${3:-3}', false); EXPLAIN (ANALYZE, TIMING OFF, SUMMARY ON) $1" | grep -oP 'Execution Time: \K[0-9.]+'; }
t() { printf '%-42s %8s ms\n' "$1" "$(ms "$2" "${3:-}" "${4:-}")"; }
t "inbox list (100 conversations)" "SELECT c.id, (SELECT body FROM messages m WHERE m.conversation_id=c.id ORDER BY id DESC LIMIT 1) last, EXISTS(SELECT 1 FROM alerts a WHERE a.conversation_id=c.id AND a.resolved_at IS NULL) alert FROM conversations c JOIN patients p ON p.id=c.patient_id ORDER BY alert DESC, c.last_inbound_at DESC NULLS LAST LIMIT 100"
t "one conversation: last 100 messages" "SELECT * FROM (SELECT id, body FROM messages WHERE conversation_id=500 ORDER BY id DESC LIMIT 100) x"
t "appointments of one day" "SELECT a.id, p.full_name FROM appointments a JOIN patients p ON p.id=a.patient_id WHERE a.starts_at >= (current_date - 200)::timestamp AT TIME ZONE clinic_tz() AND a.starts_at < (current_date - 199)::timestamp AT TIME ZONE clinic_tz()"
t "appointments search by name (all time)" "SELECT a.id FROM appointments a JOIN patients p ON p.id=a.patient_id WHERE p.full_name ILIKE '%مريض 77%' ORDER BY a.starts_at DESC LIMIT 60"
t "patients table (60 rows, search)" "SELECT id FROM patients WHERE full_name ILIKE '%345%' OR phone LIKE '%345%' ORDER BY id DESC LIMIT 60"
t "doctor sees own appointments (RLS)" "SELECT id FROM appointments WHERE starts_at >= (current_date - 200)::timestamp AT TIME ZONE clinic_tz() AND starts_at < (current_date - 199)::timestamp AT TIME ZONE clinic_tz()" app_doctor 4
t "doctor sees own patients (RLS)" "SELECT id, full_name FROM patients ORDER BY id DESC LIMIT 60" app_doctor 4
t "reports: after-hours messages (30 days)" "WITH h AS (SELECT weekday, min(starts) s, max(ends) e FROM working_hours GROUP BY 1) SELECT count(*) FROM messages m CROSS JOIN LATERAL (SELECT m.created_at AT TIME ZONE 'Asia/Dubai' AS l) x WHERE m.direction='in' AND m.created_at > now() - interval '30 days' AND NOT EXISTS (SELECT 1 FROM h WHERE h.weekday = extract(dow FROM x.l) AND x.l::time BETWEEN h.s AND h.e)" app_manager 2
t "reports: sources (30 days)" "SELECT coalesce(p.source,'x'), count(*) FROM patients p WHERE EXISTS (SELECT 1 FROM conversations c WHERE c.patient_id=p.id AND c.last_inbound_at > now() - interval '30 days') GROUP BY 1" app_manager 2
t "free times for a day" "SELECT * FROM free_times(1, current_date + 3)"
q() { psql -Atqd $D -c "\\timing on" -c "$1" | grep -oP 'Time: \K[0-9.]+'; }
printf '%-42s %8s ms\n' "scheduler_tick (all rules)" "$(q 'SELECT scheduler_tick()')"
printf '%-42s %8s ms\n' "inbound() one incoming message" "$(q "SELECT inbound('{\"channel\":\"whatsapp\",\"type\":\"text\",\"user_id\":\"97150000123\",\"msg_id\":\"perf-1\",\"text\":\"كم سعر التنظيف\"}')")"
printf '%-42s %8s ms\n' "claim_tasks(30)" "$(q 'SELECT claim_tasks(30)')"
