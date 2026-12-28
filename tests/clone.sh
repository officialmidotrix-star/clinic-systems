#!/usr/bin/env bash
# Clone script test: real database, real login check. Needs PG* superuser variables and dashboard/node_modules (bcryptjs).
set -euo pipefail
cd "$(dirname "$0")/.."
D=clinic_clone_test; dropdb --if-exists $D
OUT=$(ADMIN_PASSWORD='Test-pass-123' COUNTRY_CODE=966 TIMEZONE=Asia/Riyadh bash scripts/init_clinic.sh $D "عيادة التجربة" Admin@Clone.Test)
q() { psql -Atqd $D -c "$1"; }
chk() { [ "$2" = "$3" ] && echo "PASS $1" || { echo "FAIL $1: got '$2' wanted '$3'"; exit 1; }; }
chk "clone: empty clinic, no working hours" "$(q 'select (select count(*) from working_hours)::text||(select count(*) from patients)::text||(select count(*) from doctors)::text')" "000"
chk "clone: name, timezone and country from the arguments" "$(q "select value->>'name'||'|'||(value->>'timezone')||'|'||(value->>'country_code') from settings where key='clinic'")" "عيادة التجربة|Asia/Riyadh|966"
chk "clone: public brand works without signing in" "$(q "select public_brand()->>'name'")" "عيادة التجربة"
HASH=$(q "select password_hash from auth_lookup('admin@clone.test')")
chk "clone: admin can log in (bcrypt)" "$(cd dashboard && node -e "console.log(require('bcryptjs').compareSync('Test-pass-123', process.argv[1]))" "$HASH")" "true"
chk "clone: wrong password refused" "$(cd dashboard && node -e "console.log(require('bcryptjs').compareSync('nope', process.argv[1]))" "$HASH")" "false"
chk "clone: password printed once" "$(echo "$OUT" | grep -c 'password=Test-pass-123')" "1"
chk "clone: existing database is never overwritten" "$(bash scripts/init_clinic.sh $D x y@z.test >/dev/null 2>&1 && echo overwritten || echo refused)" "refused"
chk "clone: safe to re-run in Docker (INIT_IF_MISSING)" "$(INIT_IF_MISSING=1 bash scripts/init_clinic.sh $D x y@z.test | grep -c 'nothing to do')" "1"
psql -q -v ON_ERROR_STOP=1 -v pwd=demo-only-password -d $D -f db/seed.sql >/dev/null 2>&1; chk "clone: demo data can be added on top" "$(q "select (select count(*) from patients)>30")" "t"
chk "clone: the cloned clinic keeps its own name after the demo seed" "$(q "select value->>'name' from settings where key='clinic'")" "عيادة التجربة"
T=$(mktemp -d); export CLINICS_DIR=$T
bash scripts/new_clinic.sh one "عيادة 1" a@a.test >/dev/null; bash scripts/new_clinic.sh two "عيادة 2" b@b.test >/dev/null
chk "new_clinic: different ports" "$(grep -h DASH_PORT $T/one/.env $T/two/.env | sort -u | wc -l)" "2"
chk "new_clinic: different secrets" "$(grep -h STAFF_API_SECRET $T/one/.env $T/two/.env | sort -u | wc -l)" "2"
chk "new_clinic: every secret is filled (except Meta and embeddings keys)" "$(grep -E '^[A-Z_]+=$' $T/one/.env | grep -vcE 'META_APP_SECRET|EMBEDDINGS_API_KEY')" "0"
chk "new_clinic: env file is private" "$(stat -c %a $T/one/.env)" "600"
chk "new_clinic: refuses an existing name" "$(bash scripts/new_clinic.sh one x c@c.test >/dev/null 2>&1 && echo overwritten || echo refused)" "refused"
B=$(mktemp -d); F=$(bash scripts/backup.sh $D $B 2); R=clinic_restore_test; dropdb --if-exists $R
chk "backup: file written and readable" "$(pg_restore -l "$F" >/dev/null && echo ok)" "ok"
ADMIN_PASSWORD=Restore-pass-1 bash scripts/init_clinic.sh $R "نسخة مستعادة" restore@r.test >/dev/null
pg_restore --clean --if-exists --no-owner -d $R "$F" >/dev/null 2>&1
for t in patients appointments messages consent_log; do chk "restore: $t identical" "$(psql -Atd $R -c "select count(*) from $t")" "$(q "select count(*) from $t")"; done
chk "restore: the clinic's name and admin login came back" "$(psql -Atd $R -c "select value->>'name' from settings where key='clinic'")|$(psql -Atd $R -c "select count(*) from auth_lookup('admin@clone.test')")" "عيادة التجربة|1"
chk "restore: permissions came back (doctor sees nothing without a role)" "$(psql -Atqd $R -c "SET SESSION AUTHORIZATION dashboard_login; SELECT count(*) FROM patients" 2>&1 | grep -c 'permission denied')" "1"
bash scripts/backup.sh $D $B 2 >/dev/null; bash scripts/backup.sh $D $B 2 >/dev/null
chk "backup: only the newest 2 copies are kept" "$(ls $B/$D-*.dump | wc -l)" "2"
rm -rf $B; dropdb $R
rm -rf $T; dropdb $D
