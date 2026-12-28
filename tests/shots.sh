# Screenshots against the e2e database. Usage: bash tests/shots.sh OUTDIR
mkdir -p $1; dropdb --if-exists clinic_demo; createdb clinic_demo; for f in db/0*.sql; do psql -q -v ON_ERROR_STOP=1 -d clinic_demo -f $f 2>/dev/null; done; psql -q -v pwd=demo-only-password -d clinic_demo -f db/seed.sql; psql -qc "ALTER ROLE dashboard_login PASSWORD 'test-only'"
(cd dashboard && timeout 200 npx next build >/tmp/build.log 2>&1) || { grep -A8 -i error /tmp/build.log | head -15; exit 1; }
cd dashboard; DATABASE_URL=postgres://dashboard_login:test-only@127.0.0.1:5432/clinic_demo SESSION_SECRET=x COOKIE_SECURE=false npx next start -p 3100 >/tmp/next.log 2>&1 & 
for i in $(seq 40); do curl -sf http://127.0.0.1:3100/login >/dev/null && break; sleep 1; done
python3 ../tests/${2:-shots3.py} $1; pkill -f next-server; psql -qc "ALTER ROLE dashboard_login PASSWORD NULL"
