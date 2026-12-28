// Races: many connections at the same instant. The database, not the application, must decide.
import assert from 'node:assert/strict';
import pg from 'pg';
const pool = new pg.Pool({ max: 12 });
const day = (() => { for (let i = 3; ; i++) { const d = new Date(Date.now() + 4 * 36e5 + i * 864e5); if (d.getUTCDay() !== 5) return d.toISOString().slice(0, 10); } })();
const nextDay = d => { for (let i = 1; ; i++) { const x = new Date(Date.parse(d) + i * 864e5); if (x.getUTCDay() !== 5) return x.toISOString().slice(0, 10); } };
const ok = n => console.log('PASS ' + n);
const raw = await Promise.allSettled(Array.from({ length: 10 }, (_, i) => pool.query(
  "INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES ($1, 1, 1, ($2::text)::timestamp AT TIME ZONE clinic_tz(), 'test')", [i + 1, `${day} 09:00`])));
assert.equal(raw.filter(r => r.status === 'fulfilled').length, 1);
assert.ok(raw.filter(r => r.status === 'rejected').every(r => r.reason.code === '23P01')); ok('10 simultaneous inserts of one slot: exactly 1 wins, 9 refused by the database');
const bot = await Promise.all(Array.from({ length: 10 }, (_, i) => pool.query('SELECT tool_book($1::jsonb) r', [JSON.stringify({ patient_id: i + 11, service_id: 1, doctor_id: 1, start: `${day}T09:00:00` })])));
assert.equal(bot.filter(x => x.rows[0].r.ok === true).length, 0); ok('assistant booking the same taken slot from 10 connections: all refused');
const free = `${nextDay(day)}T09:00:00`;   // 09:00 is empty in the demo calendar (visits start at 10:00)
const b2 = await Promise.all(Array.from({ length: 10 }, (_, i) => pool.query('SELECT tool_book($1::jsonb) r', [JSON.stringify({ patient_id: i + 11, service_id: 1, doctor_id: 1, start: free })])));
assert.equal(b2.filter(x => x.rows[0].r.ok === true).length, 1); ok('assistant booking one free slot from 10 connections: exactly 1 booked');
const m = await Promise.all(Array.from({ length: 12 }, (_, i) => pool.query('SELECT inbound($1::jsonb) r', [JSON.stringify({ channel: 'whatsapp', type: 'text', user_id: '971500099001', msg_id: 'race-' + i, text: 'مرحبا' })])));
assert.equal(+(await pool.query("SELECT count(*) FROM patients WHERE phone = '+971500099001'")).rows[0].count, 1);
assert.equal(+(await pool.query("SELECT count(*) FROM messages WHERE external_id LIKE 'race-%'")).rows[0].count, 12); ok('12 simultaneous first messages from one new number: 1 patient, 12 messages stored');
const dup = await Promise.all(Array.from({ length: 8 }, () => pool.query('SELECT inbound($1::jsonb) r', [JSON.stringify({ channel: 'whatsapp', type: 'text', user_id: '971500099002', msg_id: 'same-id', text: 'مرحبا' })])));
assert.equal(dup.filter(x => x.rows[0].r.action === 'duplicate').length, 7); ok('same message delivered 8 times at once: processed once, 7 ignored');
await pool.end();
