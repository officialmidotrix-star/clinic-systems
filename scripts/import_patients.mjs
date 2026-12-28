// Import patients (and upcoming appointments) from CSV. Preview by default; nothing is saved without --commit.
// Usage: node scripts/import_patients.mjs file.csv [--commit] [--country 971]      (PG* variables, run on the server)
import fs from 'node:fs';
import pg from 'pg';

const COLS = { name: ['name', 'الاسم'], phone: ['phone', 'الهاتف', 'الرقم', 'رقم الهاتف'], last: ['last_visit', 'آخر زيارة'], next: ['next_appointment', 'موعد قادم'], service: ['service', 'الخدمة'], doctor: ['doctor', 'الطبيب'] };

export function parseCsv(text) {
  const rows = []; let row = [], cell = '', q = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) { if (c === '"') { if (text[i + 1] === '"') { cell += '"'; i++; } else q = false; } else cell += c; }
    else if (c === '"') q = true;
    else if (c === ',') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(cell); rows.push(row); row = []; cell = ''; }
    else cell += c;
  }
  if (cell !== '' || row.length) { row.push(cell); rows.push(row); }
  return rows.filter(r => r.some(x => x.trim() !== ''));
}

export function normPhone(raw, cc) {
  let d = String(raw ?? '').replace(/[٠-٩]/g, c => c.charCodeAt(0) - 0x660).replace(/[۰-۹]/g, c => c.charCodeAt(0) - 0x6F0);
  const plus = d.trim().startsWith('+'); d = d.replace(/\D/g, '');
  if (!plus) {
    if (d.startsWith('00')) d = d.slice(2);
    else if (!(d.startsWith(cc) && d.length >= cc.length + 8)) { const local = d.startsWith('0') ? d.slice(1) : d; if (local.length < 8 || local.length > 10) return null; d = cc + local; }   // local number: 8-10 digits
  }
  return d.length >= 8 && d.length <= 15 ? '+' + d : null;
}
const iso = s => { s = s.trim(); let m = /^(\d{4})-(\d\d)-(\d\d)$/.exec(s); if (m) return `${m[1]}-${m[2]}-${m[3]}`; m = /^(\d\d)\/(\d\d)\/(\d{4})$/.exec(s); return m ? `${m[3]}-${m[2]}-${m[1]}` : null; };

export async function plan(db, text, cc) {
  const [head, ...body] = parseCsv(text.replace(/^\uFEFF/, ''));
  const at = Object.fromEntries(Object.entries(COLS).map(([k, names]) => [k, head.findIndex(h => names.includes(h.trim().toLowerCase()) || names.includes(h.trim()))]));
  if (at.phone < 0) throw new Error('phone column not found (الهاتف / phone)');
  const get = (r, k) => (at[k] >= 0 ? (r[at[k]] ?? '').trim() : '');
  const dormant = +(await db.query("SELECT value->>'dormant_days' d FROM settings WHERE key = 'rules'")).rows[0].d;
  const svc = (await db.query('SELECT id, name_ar, name_en FROM services')).rows, doc = (await db.query('SELECT id, name FROM doctors')).rows;
  const phones = body.map(r => normPhone(get(r, 'phone'), cc)).filter(Boolean);
  const have = new Set((await db.query('SELECT phone FROM patients WHERE phone = ANY($1)', [phones])).rows.map(r => r.phone));
  const seen = new Set(), out = { fresh: [], existing: [], duplicates: [], invalid: [], appointments: [], refused: [] };
  for (const [i, r] of body.entries()) {
    const line = i + 2, phone = normPhone(get(r, 'phone'), cc), last = get(r, 'last') ? iso(get(r, 'last')) : null;
    if (!phone) { out.invalid.push({ line, why: 'رقم الهاتف غير صالح' }); continue; }
    if (get(r, 'last') && !last) { out.invalid.push({ line, why: 'تاريخ آخر زيارة غير صالح' }); continue; }
    if (seen.has(phone)) { out.duplicates.push({ line, phone }); continue; }
    seen.add(phone);
    if (have.has(phone)) { out.existing.push({ line, phone }); continue; }
    const age = last ? (Date.now() - Date.parse(last)) / 864e5 : null;
    const p = { line, phone, name: get(r, 'name') || null, last, status: last === null ? 'lead' : age > dormant ? 'dormant' : 'active' };
    out.fresh.push(p);
    const next = get(r, 'next');
    if (next) {
      const m = /^(\S+)\s+(\d{1,2}:\d\d)$/.exec(next), day = m && iso(m[1]);
      const s = svc.find(x => [x.name_ar, x.name_en].some(n => n && n.toLowerCase() === get(r, 'service').toLowerCase())), d = doc.find(x => x.name === get(r, 'doctor'));
      const why = !day ? 'موعد غير مفهوم (استعمل YYYY-MM-DD HH:MM)' : !s ? 'خدمة غير موجودة' : !d ? 'طبيب غير موجود'
        : (await db.query('SELECT slot_problem($1, $2, ($3::text)::timestamp AT TIME ZONE clinic_tz()) AS w, ($3::text)::timestamp AT TIME ZONE clinic_tz() > now() AS ok', [d.id, s.id, `${day} ${m[2]}`])).rows
            .map(x => !x.ok ? 'الموعد في الماضي' : x.w && ({ outside_hours: 'خارج دوام الطبيب', time_off: 'الطبيب في إجازة', taken: 'الوقت محجوز', not_qualified: 'الطبيب لا يقدم الخدمة' }[x.w]))[0];
      why ? out.refused.push({ line, why }) : out.appointments.push({ phone, doctor: d.id, service: s.id, when: `${day} ${m[2]}` });
    }
  }
  return out;
}

export async function commit(db, p) {
  await db.query('BEGIN');
  try {
    const id = {};
    for (const x of p.fresh) id[x.phone] = (await db.query("INSERT INTO patients(full_name, phone, last_visit, status, source) VALUES ($1,$2,$3,$4,'import') RETURNING id", [x.name, x.phone, x.last, x.status])).rows[0].id;
    for (const a of p.appointments)
      await db.query("INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES ($1,$2,$3,($4::text)::timestamp AT TIME ZONE clinic_tz(),'import')", [id[a.phone], a.doctor, a.service, a.when]);
    await db.query('COMMIT');
  } catch (e) { await db.query('ROLLBACK'); throw e; }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const [file] = process.argv.slice(2).filter(a => !a.startsWith('--')), go = process.argv.includes('--commit');
  const db = new pg.Client(); await db.connect();
  const cc = process.argv.includes('--country') ? process.argv[process.argv.indexOf('--country') + 1] : (await db.query("SELECT value->>'country_code' c FROM settings WHERE key = 'clinic'")).rows[0]?.c ?? '971';
  const p = await plan(db, fs.readFileSync(file, 'utf8'), cc);
  console.log(`جديد: ${p.fresh.length} | موجود سابقاً: ${p.existing.length} | مكرر في الملف: ${p.duplicates.length} | مرفوض: ${p.invalid.length} | مواعيد صالحة: ${p.appointments.length} | مواعيد مرفوضة: ${p.refused.length}`);
  for (const x of [...p.invalid, ...p.refused]) console.log(`  السطر ${x.line}: ${x.why}`);
  if (go) { await commit(db, p); console.log('تم الحفظ.'); } else console.log('معاينة فقط. أضف --commit للحفظ. لا موافقة تسويقية تُسجَّل للمستوردين.');
  await db.end();
}
