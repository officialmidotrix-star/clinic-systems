import crypto from 'node:crypto';
import Link from 'next/link';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import { T } from '@/lib/tables';
import { logout } from '../inbox/actions';
import { data } from './actions';

const say = (r: string) => r === 'reindexfail' ? ['تعذرت الفهرسة. تحقق من إعدادات embeddings ومفتاحها.', 1] : r.startsWith('reindex') ? [`فُهرس ${r.slice(7)} مستند.`] : r.startsWith('preview') ? [`${r.slice(7)} مريضاً مؤهلاً لهذا العرض (وافقوا على الرسائل التسويقية).`] : r.startsWith('send') ? [`وُضع العرض في الطابور لـ ${r.slice(4)} مريضاً، والإرسال تدريجي.`]
  : ({ ok: ['تم الحفظ.'], denied: ['ليست لديك صلاحية لهذا التعديل.', 1], required: ['حقل مطلوب فارغ.', 1], value: ['قيمة غير صحيحة.', 1], dup: ['القيمة موجودة سابقاً.', 1], failed: ['لم يُحفظ.', 1] }[r] ?? [r.startsWith('bad') ? 'العرض غير معتمد أو منتهٍ، أو لا صلاحية لك.' : '', 1]);

export default async function Page({ searchParams }) {
  const s = await session(), q = await searchParams, t = T[q.t] ? q.t : 'patients', cfg = T[t], find = String(q.q ?? '').trim();
  if (s.role === 'doctor') redirect('/appointments');
  const rows = cfg.who.includes(s.role) ? await asUser(s, async db => (await db.query(cfg.sql, [find, `%${find}%`].slice(0, t === 'patients' ? 2 : 1))).rows) : [];
  const may = cfg.who.includes(s.role) && (t === 'patients' || s.role !== 'reception'), [msg, bad] = say(String(q.r ?? ''));
  const input = ([c, , ty]: any, v: any, on: boolean) => ty === 'area' ? <textarea name={c} defaultValue={v ?? ''} rows={2} disabled={!on} className="field" />
    : ty === 'bool' ? <select name={c} defaultValue={String(v)} disabled={!on} className="field"><option value="true">نعم</option><option value="false">لا</option></select>
    : <input name={c} type={ty} defaultValue={v ?? ''} disabled={!on} className="field" dir={c === 'phone' ? 'ltr' : undefined} />;
  return <main className="mx-auto flex max-w-5xl flex-col gap-4 p-3">
    <header className="flex items-center gap-2"><b className="me-auto">إدارة البيانات</b>
      <Link href="/" className="ghost">الرئيسية</Link><Link href="/inbox" className="ghost">المحادثات</Link><Link href="/appointments" className="ghost">المواعيد</Link><form action={logout}><button className="ghost">خروج</button></form></header>
    <nav className="flex gap-2 overflow-x-auto pb-1">{Object.entries(T).map(([k, v]) => <Link key={k} href={`/data?t=${k}`} className={`chip !px-4 !py-2 !text-sm ${k === t ? '!bg-(--brand) !text-white' : ''}`}>{v.title}</Link>)}</nav>
    <div className="flex flex-wrap items-center gap-2"><h1 className="me-auto text-2xl font-semibold">{cfg.title}</h1>
      {t === 'kb_docs' && <form><input type="hidden" name="t" value="kb_docs" /><button formAction={data.bind(null, 'reindex')} className="btn">فهرسة المعرفة المعتمدة</button></form>}
      {t === 'patients' && <form className="flex gap-1"><input type="hidden" name="t" value={t} /><input name="q" defaultValue={find} placeholder="اسم أو رقم" className="field !w-44" /><button className="ghost">بحث</button></form>}</div>
    {msg && <p role={bad ? 'alert' : 'status'} className={`card p-3 ${bad ? 'hot' : ''}`}>{msg}</p>}
    {!cfg.who.includes(s.role) && <p className="card mute p-8 text-center">هذا القسم للمدير فقط.</p>}
    {may && cfg.add && <details className="card p-3"><summary className="cursor-pointer font-semibold">+ إضافة</summary>
      <form className="mt-3 grid gap-2 sm:grid-cols-2"><input type="hidden" name="t" value={t} />{cfg.add.map(c => input(cfg.f.find(x => x[0] === c)!, '', true))}
        <button formAction={data.bind(null, 'add')} className="btn">حفظ</button></form></details>}
    <div className="grid gap-3">{rows.map(r => <article key={r.id} className="card p-4">
      <form className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4"><input type="hidden" name="t" value={t} /><input type="hidden" name="id" value={r.id} /><input type="hidden" name="rid" value={crypto.randomUUID()} />
        {cfg.f.map(x => <label key={x[0]} className={x[2] === "area" ? "col-span-full" : ""}><span className="mute">{x[1]}</span>{input(x, r[x[0]], may && x[3])}</label>)}
        {t === 'patients' && <p className="mute col-span-full">{r.status} · {r.source ?? 'مصدر غير معروف'}</p>}
        {may && <div className="flex flex-wrap gap-2 col-span-full"><button formAction={data.bind(null, 'save')} className="btn !py-1.5">حفظ</button>
          {t === 'offers' && (r.approved_by ? <><span className="chip !text-emerald-700 dark:!text-emerald-300 self-center">معتمد</span><button formAction={data.bind(null, 'preview')} className="ghost">معاينة الجمهور</button><button formAction={data.bind(null, 'send')} className="ghost">إرسال</button></>
            : <button formAction={data.bind(null, 'approve')} className="ghost">اعتماد العرض</button>)}</div>}
      </form></article>)}
      {!rows.length && cfg.who.includes(s.role) && <p className="card mute p-8 text-center">لا بيانات.</p>}</div>
  </main>;
}
