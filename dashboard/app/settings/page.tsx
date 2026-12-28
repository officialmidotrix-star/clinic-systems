import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import { S, DAYS } from '@/lib/settings';
import Top from '../top';
import { settings } from './actions';

export default async function Page({ searchParams }) {
  const s = await session(), q = await searchParams;
  if (!['manager', 'admin'].includes(s.role)) redirect('/appointments');
  const d = await asUser(s, async db => {
    const run = async (sql: string) => (await db.query(sql)).rows;
    return { v: Object.fromEntries((await run('SELECT key, value FROM settings')).map(r => [r.key, r.value])), doctors: await run('SELECT id, name FROM doctors WHERE active ORDER BY id'),
      hours: await run("SELECT doctor_id, weekday, to_char(starts,'HH24:MI') a, to_char(ends,'HH24:MI') b FROM working_hours"),
      off: await run(`SELECT o.ctid::text, coalesce(d.name,'كل العيادة') who, to_char(lower(o.during) AT TIME ZONE clinic_tz(),'YYYY-MM-DD') a, to_char((upper(o.during) - interval '1 second') AT TIME ZONE clinic_tz(),'YYYY-MM-DD') b
        FROM time_off o LEFT JOIN doctors d ON d.id=o.doctor_id WHERE upper(o.during) > now() ORDER BY lower(o.during)`) };
  });
  const msg = { ok: 'تم الحفظ.', denied: 'ليست لديك صلاحية.', failed: 'لم يُحفظ. تحقق من القيم.' }[q.r as string];
  const sel = (n: string, v: boolean) => <select name={n} defaultValue={String(v)} className="field"><option value="true">نعم</option><option value="false">لا</option></select>;
  return <main className="mx-auto flex max-w-5xl flex-col gap-4 p-3"><Top title="الإعدادات" />
    {msg && <p role={q.r === 'ok' ? 'status' : 'alert'} className={`card p-3 ${q.r === 'ok' ? '' : 'hot'}`}>{msg}</p>}
    <section className="card p-4"><h2 className="mb-3 text-lg font-semibold">الدوام</h2><div className="grid gap-2">{d.doctors.map(dr => <details key={dr.id} className="rounded-lg border border-(--line) p-3">
      <summary className="cursor-pointer font-semibold">{dr.name}</summary>
      <form className="mt-3 grid gap-2"><input type="hidden" name="doctor" value={dr.id} />{DAYS.map((n, w) => { const h = d.hours.find(x => x.doctor_id === dr.id && x.weekday === w);
        return <div key={w} className="grid grid-cols-[4.5rem_minmax(0,1fr)_minmax(0,1fr)] items-center gap-1.5"><span>{n}</span><input type="text" inputMode="numeric" pattern="([01][0-9]|2[0-3]):[0-5][0-9]" placeholder="HH:MM" maxLength={5} dir="ltr" name={`a${w}`} defaultValue={h?.a ?? ''} className="field min-w-0 !px-2 text-sm" /><input type="text" inputMode="numeric" pattern="([01][0-9]|2[0-3]):[0-5][0-9]" placeholder="HH:MM" maxLength={5} dir="ltr" name={`b${w}`} defaultValue={h?.b ?? ''} className="field min-w-0 !px-2 text-sm" /></div>; })}
        <p className="mute">اترك اليوم فارغاً ليكون إجازة أسبوعية.</p><button formAction={settings.bind(null, 'hours')} className="btn">حفظ دوام {dr.name}</button></form></details>)}</div></section>
    <section className="card p-4"><h2 className="mb-3 text-lg font-semibold">الإجازات</h2>
      <form className="grid gap-2 sm:grid-cols-5"><select name="doctor" className="field"><option value="">كل العيادة</option>{d.doctors.map(x => <option key={x.id} value={x.id}>{x.name}</option>)}</select>
        <input type="date" name="from" className="field" required /><input type="date" name="to" className="field" required /><button formAction={settings.bind(null, 'off')} className="btn sm:col-span-2">إضافة إجازة</button></form>
      <div className="mt-3 grid gap-2">{!d.off.length && <p className="mute">لا إجازات قادمة.</p>}{d.off.map(o => <form key={o.ctid} className="flex items-center gap-2 rounded-lg border border-(--line) p-2">
        <input type="hidden" name="ctid" value={o.ctid} /><span className="me-auto"><b>{o.who}</b> <span className="mute">{o.a} ← {o.b}</span></span><button formAction={settings.bind(null, 'unoff')} className="ghost">حذف</button></form>)}</div></section>
    <section className="card p-4"><h2 className="mb-3 text-lg font-semibold">الشعار</h2><form className="flex flex-wrap items-center gap-2">
      <input type="file" name="logo" accept="image/png,image/jpeg,image/webp" className="field !w-auto" /><button formAction={settings.bind(null, 'logo')} className="btn">رفع الشعار</button>
      <button formAction={settings.bind(null, 'nologo')} className="ghost">إزالة</button><span className="mute">PNG أو JPG أو WebP، حتى 100 كيلوبايت.</span></form></section>
    {Object.entries(S).map(([k, c]) => <section key={k} data-k={k} className="card p-4"><h2 className="mb-3 text-lg font-semibold">{c.title}</h2>
      <form className="grid gap-3 sm:grid-cols-2">{c.f.map(([f, l, t]) => <label key={f}><span className="mute">{l}</span>{t === 'bool' ? sel(f, !!d.v[k]?.[f]) : <input name={f} type={t === 'time' ? 'text' : t} pattern={t === 'time' ? '([01][0-9]|2[0-3]):[0-5][0-9]' : undefined} placeholder={t === 'time' ? 'HH:MM' : undefined} defaultValue={d.v[k]?.[f] ?? ''} className="field" dir={f.includes('phone') || f.includes('url') ? 'ltr' : undefined} />}</label>)}
        <button formAction={settings.bind(null, k)} className="btn sm:col-span-2">حفظ</button></form></section>)}
  </main>;
}
