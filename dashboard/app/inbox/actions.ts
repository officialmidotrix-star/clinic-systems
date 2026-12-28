'use server';
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { cookies } from 'next/headers';
import { session, asUser } from '@/lib/server';
import { staffApi } from '../../../scripts/staffApi.mjs';

export async function act(op: string, f: FormData) {
  const s = await session(), id = Number(f.get('id')), action = op;
  const text = String(f.get('text') ?? '').trim();
  let error = '';
  if (action === 'note') {
    if (text) await asUser(s, db => db.query(
      "INSERT INTO messages(conversation_id, channel, direction, sender, body, user_id) SELECT id, channel, 'note', 'staff', $2, $3 FROM conversations WHERE id=$1", [id, text, s.uid]));
  } else {
    const r = await staffApi(process.env.N8N_URL, process.env.STAFF_API_SECRET, action === 'template' ? 'send_message' : action, s.uid,
      { conversation_id: id, ...(text && { text }), ...(action === 'template' && { template: 'staff_followup' }) }, String(f.get('rid')) as any)
      .catch(() => null);
    if (!r?.body?.ok) error = r?.body?.reason ?? 'no_connection';
  }
  revalidatePath('/inbox');
  redirect(`/inbox?id=${id}${error && `&err=${error}`}`);
}

export async function logout() {
  (await cookies()).delete('s');
  redirect('/login');
}
