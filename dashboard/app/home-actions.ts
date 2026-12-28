'use server';
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';

export async function home(op: string, f: FormData) {
  const s = await session(), id = +String(f.get('id')) || 0;
  await asUser(s, db => op === 'resolve' ? db.query('UPDATE alerts SET resolved_at = now() WHERE id = $1', [id])
    : db.query("UPDATE tasks SET status = 'done', completed_at = now(), outcome = nullif($2,'') WHERE id = $1 AND type = 'call'", [id, String(f.get('outcome') ?? '').trim()]));
  revalidatePath('/');
  redirect('/');
}
