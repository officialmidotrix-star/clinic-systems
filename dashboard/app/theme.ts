'use server';
import { cookies } from 'next/headers';
import { revalidatePath } from 'next/cache';
export async function theme() {
  const c = await cookies();
  c.set('theme', c.get('theme')?.value === 'dark' ? 'light' : 'dark', { path: '/', maxAge: 31536000, sameSite: 'lax' });
  revalidatePath('/', 'layout');
}
