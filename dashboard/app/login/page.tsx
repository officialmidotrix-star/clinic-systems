import bcrypt from 'bcryptjs';
import { redirect } from 'next/navigation';
import { login, brand } from '@/lib/server';
import Brand from '../brand';

async function enter(f: FormData) {
  'use server';
  const ok = await login(String(f.get('email')), String(f.get('password')), bcrypt.compare);
  redirect(ok === true ? '/inbox' : `/login?e=${ok === 'locked' ? 2 : 1}`);
}
export default async function Page({ searchParams }) {
  const { e } = await searchParams, b = await brand();
  return <main className="min-h-dvh grid place-items-center p-4" style={{ background: 'radial-gradient(60rem 40rem at 50% -10%, color-mix(in srgb, var(--brand) 28%, var(--bg)), var(--bg))' }}>
    <form action={enter} className="card w-full max-w-sm p-8 shadow-2xl flex flex-col gap-3">
      <Brand size="!size-14 text-xl" />
      <h1 className="text-2xl font-semibold">{b.name}</h1>
      <p className="mute -mt-2 mb-2">ادخل بحسابك لمتابعة مرضى العيادة.</p>
      <input className="field" name="email" type="email" placeholder="البريد الإلكتروني" required />
      <input className="field" name="password" type="password" placeholder="كلمة المرور" required />
      {e && <p role="alert" className="text-red-600 text-sm">{e === '2' ? 'محاولات كثيرة خاطئة. انتظر 10 دقائق ثم حاول.' : 'البريد أو كلمة المرور غير صحيحة.'}</p>}
      <button className="btn">دخول</button>
    </form>
  </main>;
}
