import assert from 'node:assert/strict';
import pg from 'pg';
import { plan, commit, parseCsv, normPhone } from '../scripts/import_patients.mjs';

const ok = n => console.log('PASS ' + n);
assert.deepEqual(parseCsv('\uFEFFa,"b,c"\r\n"x ""q""",2\n\n'.replace('\uFEFF', '')), [['a', 'b,c'], ['x "q"', '2']]); ok('csv parser: quotes, commas, CRLF, blank lines');
assert.equal(normPhone('٠٥٠١٢٣٤٥٦٧', '971'), '+971501234567'); assert.equal(normPhone('+971 55 765 4321', '971'), '+971557654321');
assert.equal(normPhone('00971501234567', '971'), '+971501234567'); assert.equal(normPhone('501234567', '971'), '+971501234567'); assert.equal(normPhone('12345', '971'), null); ok('phone cleaning');
const db = new pg.Client(); await db.connect();
const day = (() => { for (let i = 2; ; i++) { const d = new Date(Date.now() + 4 * 36e5 + i * 864e5); if (d.getUTCDay() !== 5) return d.toISOString().slice(0, 10); } })();
const existing = (await db.query('SELECT phone FROM patients ORDER BY id LIMIT 1')).rows[0].phone;
const csv = `\uFEFFالاسم,الهاتف,آخر زيارة,موعد قادم,الخدمة,الطبيب
"المرزوقي, أحمد",٠٥٠١٢٣٤٥٦٧,${new Date(Date.now() - 20 * 864e5).toISOString().slice(0, 10)},,,
سارة,+971 55 765 4321,10/03/2026,${day} 09:00,تنظيف أسنان,د. عمر
خالد,0501234567,,,,
ليلى,12345,,,,
,0509999999,,,,
قديم,${existing},,,,
منى,0507777777,01/02/2026,${day} 09:00,تنظيف أسنان,د. غير موجود
`;
const count = async t => +(await db.query(`SELECT count(*) FROM ${t}`)).rows[0].count;
const before = [await count('patients'), await count('appointments')];
const p = await plan(db, csv, '971');
assert.deepEqual([p.fresh.length, p.existing.length, p.duplicates.length, p.invalid.length, p.appointments.length, p.refused.length], [4, 1, 1, 1, 1, 1]);
assert.equal(p.refused[0].why, 'طبيب غير موجود'); ok('preview: 4 new, 1 existing, 1 duplicate in file, 1 invalid, 1 good appointment, 1 refused with reason');
assert.deepEqual([await count('patients'), await count('appointments')], before); ok('preview saves nothing');
await commit(db, p);
assert.deepEqual([await count('patients'), await count('appointments')], [before[0] + 4, before[1] + 1]); ok('commit saves patients and the appointment');
const r = (await db.query("SELECT full_name, status, marketing_consent, source FROM patients WHERE phone IN ('+971501234567','+971557654321','+971507777777','+971509999999') ORDER BY phone")).rows;
assert.equal(r.find(x => x.full_name === 'المرزوقي, أحمد').status, 'active'); assert.equal(r.find(x => x.full_name === 'سارة').status, 'dormant');
assert.ok(r.every(x => x.marketing_consent === false && x.source === 'import')); ok('status from last visit; no marketing consent is ever assumed');
const again = await plan(db, csv, '971');
assert.equal(again.fresh.length, 0); assert.equal(again.existing.length, 5); ok('second run is idempotent');
await db.end();
