'use server';
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import { staffApi } from '../../../scripts/staffApi.mjs';

export async function appt(op: string, f: FormData) {
  const s = await session(), g = (k: string) => String(f.get(k) ?? '').trim();
  const id = +g('id') || 0, when = `${g('date')} ${g('time')}`, at = '($1::text)::timestamp AT TIME ZONE clinic_tz()';
  let error = '', notify = 0;
  try {
    await asUser(s, async db => {
      const run = async (sql: string, ...a: unknown[]) => (await db.query(sql, a)).rows;
      const bad = async (doc: number, svc: number, skip: number | null) => (await run(`SELECT slot_problem($1,$2,${at.replace('$1', '$3')},$4) AS r`, doc, svc, when, skip))[0].r;
      const must = async (doc: number, svc: number, skip: number | null) => { const w = await bad(doc, svc, skip); if (w) throw { code: w }; };
      if (op === 'new') {
        const phone = '+' + g('phone').replace(/\D/g, '');
        if (phone.length < 8) throw { code: 'phone' };
        await must(+g('doctor'), +g('service'), null);
        let [p] = await run('SELECT id FROM patients WHERE phone=$1', phone);   // never a second file for one number
        p ??= (await run('INSERT INTO patients(full_name, phone, source) VALUES ($1,$2,$3) RETURNING id', g('name') || null, phone, g('source')))[0];
        await run(`INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES ($2,$3,$4,${at},$5)`, when, p.id, +g('doctor'), +g('service'), g('source'));
      } else if (op === 'move') { const [a] = await run('SELECT doctor_id, service_id FROM appointments WHERE id=$1', id); await must(a.doctor_id, a.service_id, id); await run(`UPDATE appointments SET starts_at=${at}, status='booked' WHERE id=$2`, when, id); notify = id; }
      else if (op === 'followup') { const [a] = await run('SELECT doctor_id, service_id FROM appointments WHERE id=$1', id); await must(a.doctor_id, a.service_id, null); await run(`INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) SELECT patient_id, doctor_id, service_id, ${at}, 'followup' FROM appointments WHERE id=$2`, when, id); }
      else if (op === 'arrived') await run('UPDATE appointments SET arrived_at=now() WHERE id=$1', id);
      else if (op === 'attended' || op === 'no_show') await run('UPDATE appointments SET status=$2 WHERE id=$1', id, op);
      else if (op === 'cancel_patient' || op === 'cancel_clinic') {
        await run("UPDATE appointments SET status='cancelled', cancel_reason=$2 WHERE id=$1", id, op.slice(7));
        if (op === 'cancel_clinic') notify = id;
      } else if (op === 'notes') await run('UPDATE appointments SET notes=$2 WHERE id=$1', id, g('notes'));
    });
  } catch (e: any) { error = e.code ?? 'failed'; }
  if (!error && (notify || op === 'delay')) {
    const r = await staffApi(process.env.N8N_URL, process.env.STAFF_API_SECRET, op === 'delay' ? 'doctor_delay' : 'notify_appointment', s.uid,
      op === 'delay' ? { doctor_id: +g('doctor'), minutes: +g('minutes') } : { appointment_id: notify }, g('rid') as any).catch(() => null);
    if (!r?.body?.ok) error = 'notify';
  }
  revalidatePath('/appointments');
  redirect(`/appointments?day=${g('day')}${error && `&err=${error}`}`);
}
