'use server';
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { session, asUser, asUserSession } from '@/lib/server';
import { indexKb } from '../../../scripts/rag.mjs';
import { T } from '@/lib/tables';
import { staffApi } from '../../../scripts/staffApi.mjs';

const kind = (t: string, c: string) => ({ number: '::numeric', date: '::date', bool: '::boolean' } as any)[T[t].f.find(x => x[0] === c)?.[2] as string] ?? '';
const why = (e: any) => ({ '42501': 'denied', '23502': 'required', '22P02': 'value', '22007': 'value', '23505': 'dup' }[e.code as string] ?? 'failed');

export async function data(op: string, f: FormData) {
  const s = await session(), t = String(f.get('t')), id = +String(f.get('id')) || 0, cfg = T[t];
  if (!cfg || !cfg.who.includes(s.role)) redirect('/appointments');
  let flag = 'ok';
  try {
    if (op === 'save' || op === 'add') {
      const cols = op === 'add' ? cfg.add! : cfg.f.filter(x => x[3]).map(x => x[0]).filter(c => f.has(c));
      const vals = cols.map(c => String(f.get(c) ?? '').trim());
      await asUser(s, db => db.query(op === 'add'
        ? `INSERT INTO ${t}(${cols.join(',')}) VALUES (${cols.map((_, i) => `nullif($${i + 1},'')${kind(t, cols[i])}`).join(',')})`
        : `UPDATE ${t} SET ${cols.map((c, i) => `${c}=nullif($${i + 2},'')${kind(t, c)}`).join(',')} WHERE id=$1`, op === 'add' ? vals : [id, ...vals]));
    } else if (op === 'reindex') {
      flag = `reindex${await asUserSession(s, db => indexKb(db))}`;
    } else if (op === 'approve') {
      await asUser(s, db => db.query('UPDATE offers SET approved_by=$2 WHERE id=$1', [id, s.uid]));
    } else if (op === 'preview' || op === 'send') {
      const r = await staffApi(process.env.N8N_URL, process.env.STAFF_API_SECRET, 'send_offer', s.uid, { offer_id: id, dry_run: op === 'preview' }, String(f.get('rid')) as any).catch(() => null);
      flag = r?.body?.ok ? `${op}${r.body.eligible ?? r.body.queued}` : `bad${r?.body?.reason ?? ''}`;
    }
  } catch (e) { flag = op === 'reindex' ? 'reindexfail' : why(e); }
  revalidatePath('/data');
  redirect(`/data?t=${t}&r=${flag}`);
}
