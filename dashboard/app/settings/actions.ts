'use server';
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import { S } from '@/lib/settings';

export async function settings(op: string, f: FormData) {
  const s = await session(), g = (k: string) => String(f.get(k) ?? '').trim();
  if (!['manager', 'admin'].includes(s.role)) redirect('/appointments');
  let r = 'ok';
  try {
    await asUser(s, async db => {
      if (S[op]) {
        const v = Object.fromEntries(S[op].f.map(([k, , t]) => [k, t === 'bool' ? g(k) === 'true' : t === 'number' ? Number(g(k)) : g(k)]));
        if (op === 'clinic' && !/^#[0-9a-fA-F]{6}$/.test(String(v.color))) throw { code: '22P02' };
        if (Object.values(v).some(x => typeof x === 'number' && !Number.isFinite(x))) throw { code: '22P02' };
        await db.query('UPDATE settings SET value = value || $2::jsonb WHERE key = $1', [op, JSON.stringify(v)]);
      } else if (op === 'logo') {
        const file = f.get('logo') as File | null;
        if (!file || !['image/png', 'image/jpeg', 'image/webp'].includes(file.type) || file.size > 100_000 || !file.size) throw { code: '22P02' };
        await db.query("UPDATE settings SET value = value || jsonb_build_object('logo', $1::text) WHERE key = 'clinic'", [`data:${file.type};base64,${Buffer.from(await file.arrayBuffer()).toString('base64')}`]);
      } else if (op === 'nologo') { await db.query("UPDATE settings SET value = value - 'logo' WHERE key = 'clinic'");
      } else if (op === 'hours') {
        const d = +g('doctor');
        await db.query('DELETE FROM working_hours WHERE doctor_id = $1', [d]);
        for (let w = 0; w < 7; w++) if (g(`a${w}`) && g(`b${w}`)) await db.query('INSERT INTO working_hours(doctor_id, weekday, starts, ends) VALUES ($1,$2,$3,$4)', [d, w, g(`a${w}`), g(`b${w}`)]);
      } else if (op === 'off') {
        await db.query("INSERT INTO time_off(doctor_id, during) VALUES (nullif($1,'')::int, tstzrange(($2::date)::timestamp AT TIME ZONE clinic_tz(), (($3::date) + 1)::timestamp AT TIME ZONE clinic_tz()))", [g('doctor'), g('from'), g('to')]);
      } else if (op === 'unoff') await db.query('DELETE FROM time_off WHERE ctid = $1::tid', [g('ctid')]);
    });
  } catch (e: any) { r = e.code === '42501' ? 'denied' : 'failed'; }
  revalidatePath('/settings');
  redirect(`/settings?r=${r}`);
}
