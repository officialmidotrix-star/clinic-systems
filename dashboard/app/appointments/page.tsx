import crypto from 'node:crypto';
import Link from 'next/link';
import { session, asUser } from '@/lib/server';
import { logout } from '../inbox/actions';
import Brand from '../brand';
import Refresh from '../inbox/refresh';
import { appt } from './actions';

const state = { booked: ['محجوز', ''], confirmed: ['مؤكد', '!text-sky-700 dark:!text-sky-300'], attended: ['حضر', '!text-emerald-700 dark:!text-emerald-300'], no_show: ['لم يحضر', 'hot'], cancelled: ['ملغى', 'opacity-60'] };
const origin = { bot: 'البوت', phone: 'هاتف', walk_in: 'حضور', followup: 'مراجعة' };
const errors = { taken: 'هذا الوقت محجوز للطبيب أو الغرفة أو الجهاز.', outside_hours: 'الوقت خارج دوام الطبيب في هذا اليوم.', time_off: 'الطبيب في إجازة في هذا الوقت.', not_qualified: 'هذا الطبيب لا يقدم هذه الخدمة.', '23P01': 'هذا الوقت محجوز للطبيب أو الغرفة أو الجهاز.', '23503': 'هذا الطبيب لا يقدم هذه الخدمة.', phone: 'أدخل رقم هاتف صحيحاً.', notify: 'حُفظ التغيير، لكن المريض لم يُبلَّغ. اتصل به.' };

export default async function Page({ searchParams }) {
  const s = await session(), q = await searchParams, doc = s.role === 'doctor', find = String(q.q ?? '').trim();
  const d = await asUser(s, async db => {
    const run = async (sql: string, ...a: unknown[]) => (await db.query(sql, a)).rows;
    const [clinic] = await run("SELECT value->>'name' name, (now() AT TIME ZONE clinic_tz())::date::text today FROM settings WHERE key='clinic'");
    const day = /^\d{4}-\d\d-\d\d$/.test(q.day) ? q.day : clinic.today;
    const rows = await run(`SELECT a.id, a.status, a.source, a.notes, a.arrived_at, to_char(a.starts_at AT TIME ZONE clinic_tz(),'HH24:MI') t,
      (a.starts_at AT TIME ZONE clinic_tz())::date::text AS day, p.full_name name, ${doc ? "''" : 'p.phone'} phone, p.no_show_count misses, s.name_ar service, dr.name doctor, r.name room
      FROM appointments a JOIN patients p ON p.id=a.patient_id JOIN services s ON s.id=a.service_id JOIN doctors dr ON dr.id=a.doctor_id LEFT JOIN rooms r ON r.id=a.room_id
      WHERE ${find ? `(p.full_name ILIKE $1 ${doc ? '' : 'OR p.phone LIKE $1'}) ORDER BY a.starts_at DESC LIMIT 60` : 'a.starts_at >= ($1::date)::timestamp AT TIME ZONE clinic_tz() AND a.starts_at < (($1::date) + 1)::timestamp AT TIME ZONE clinic_tz() ORDER BY a.starts_at'}`, find ? `%${find}%` : day);
    const week = await run(`SELECT g::date::text AS day, count(a.id)::int n FROM generate_series($1::date - extract(dow FROM $1::date)::int, $1::date - extract(dow FROM $1::date)::int + 6, '1 day') g
      LEFT JOIN appointments a ON a.starts_at >= g::timestamp AT TIME ZONE clinic_tz() AND a.starts_at < (g::date + 1)::timestamp AT TIME ZONE clinic_tz() AND a.status<>'cancelled' GROUP BY 1 ORDER BY 1`, day);
    const sv = +q.svc || 0, sd = /^\d{4}-\d\d-\d\d$/.test(q.sd) ? q.sd : day;
    const free = sv && !doc ? await run('SELECT * FROM free_times($1::int,$2::date,$3::int)', sv, sd, +q.dr || null) : [];
    return { free, sv, sd, clinic, day, rows, week, doctors: await run('SELECT id, name FROM doctors WHERE active ORDER BY id'), services: await run('SELECT id, name_ar name FROM services WHERE active ORDER BY id') };
  });
  const { clinic, day, rows, week, doctors, services, free, sv, sd } = d;
  const [bd, bs, bdate, btime] = String(q.book ?? '').split('.');
  const label = (x: string, o: Intl.DateTimeFormatOptions) => new Intl.DateTimeFormat('ar-u-nu-latn', o).format(new Date(x + 'T12:00Z'));
  const hidden = (id = 0) => <><input type="hidden" name="id" value={id} /><input type="hidden" name="day" value={day} /><input type="hidden" name="rid" value={crypto.randomUUID()} /></>;
  const pick = (name: string, list: any[], v?: string, any = false) => <select name={name} defaultValue={v} className="field">{any && <option value="">أي طبيب</option>}{list.map(x => <option key={x.id} value={x.id}>{x.name}</option>)}</select>;
  const when = (dd = day, tt = '') => <><input type="date" name="date" defaultValue={dd} className="field" /><input type="text" inputMode="numeric" pattern="([01][0-9]|2[0-3]):[0-5][0-9]" placeholder="HH:MM" maxLength={5} dir="ltr" name="time" defaultValue={tt} className="field" /></>;
  const live = rows.filter(a => a.status !== 'cancelled');
  return <main className="mx-auto flex max-w-6xl flex-col gap-4 p-3">
    <Refresh />
    <header className="flex items-center gap-2">
      <Brand />
      <b className="me-auto truncate">{clinic.name}</b>
      {!doc && <><Link href="/" className="ghost">الرئيسية</Link><Link href="/inbox" className="ghost">المحادثات</Link><Link href="/data" className="ghost">البيانات</Link></>}<form action={logout}><button className="ghost">خروج</button></form>
    </header>
    <div className="flex flex-wrap items-center gap-2">
      <div className="me-auto"><h1 className="text-2xl font-semibold">{find ? 'نتائج البحث' : day === clinic.today ? 'مواعيد اليوم' : 'المواعيد'}</h1><p className="mute">{find || label(day, { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })}</p></div>
      <div className="flex w-full gap-2 sm:w-auto"><form className="flex gap-1"><input type="date" name="day" defaultValue={day} className="field !w-36 !px-2 text-sm" /><button className="ghost">عرض</button></form>
      <form className="flex min-w-0 flex-1 gap-1"><input name="q" defaultValue={find} placeholder={doc ? 'ابحث بالاسم' : 'اسم أو رقم'} className="field !w-full sm:!w-40 text-sm" /><button className="ghost">بحث</button></form></div>
    </div>
    <nav className="grid grid-cols-7 gap-1.5">{week.map(w => <Link key={w.day} href={`/appointments?day=${w.day}`} className={`card py-2 text-center ${w.day === day && !find ? '!bg-(--brand) text-white' : ''}`}>
      <span className="block text-xs opacity-70">{label(w.day, { weekday: 'short' })}</span><b className="text-lg">{+w.day.slice(8)}</b><span className="block text-xs opacity-70">{w.n || '—'}</span></Link>)}</nav>
    {!find && <div className="grid grid-cols-4 gap-2">{[['المواعيد', live.length], ['مؤكدة', live.filter(a => a.status === 'confirmed').length], ['وصلوا', live.filter(a => a.arrived_at).length], ['لم يحضروا', live.filter(a => a.status === 'no_show').length]].map(([k, v]) =>
      <div key={k} className="card p-2 text-center sm:p-3 sm:text-start"><p className="mute !text-xs">{k}</p><b className="text-lg sm:text-2xl">{v}</b></div>)}</div>}
    {q.err && <p role="alert" className="card hot p-3">{errors[q.err] ?? 'لم يُحفظ. تحقق من التاريخ والوقت.'}</p>}
    {!doc && <details open={!!sv} className="card p-3"><summary className="cursor-pointer font-semibold">الأوقات المتاحة قبل الحجز</summary>
      <form className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-4"><input type="hidden" name="day" value={day} />{pick('svc', services, String(sv))}{pick('dr', doctors, q.dr, true)}
        <input type="date" name="sd" defaultValue={sd} className="field" /><button className="btn">اعرض الأوقات</button></form>
      {sv > 0 && !free.length && <p className="mt-3 mute">لا أوقات متاحة في هذا اليوم (دوام، أو إجازة، أو محجوز).</p>}
      {[...new Set(free.map(f => f.doctor))].map(n => <div key={n} className="mt-3"><p className="mute mb-1">{n}</p><div className="flex flex-wrap gap-1.5">
        {free.filter(f => f.doctor === n).map(f => <Link key={f.hhmm} href={`/appointments?day=${day}&book=${f.doctor_id}.${sv}.${sd}.${f.hhmm}`} className="chip !px-3 !py-1.5 !text-sm !text-white !bg-(--brand)">{f.hhmm}</Link>)}</div></div>)}
    </details>}
    {!doc && <div className="grid grid-cols-2 gap-2">
      <details open={!!btime} className="card p-3 open:col-span-2"><summary className="cursor-pointer font-semibold">+ موعد جديد</summary>
        <form className="mt-3 grid grid-cols-2 gap-2">{hidden()}<input name="phone" placeholder="رقم الهاتف" className="field" dir="ltr" /><input name="name" placeholder="الاسم (لمريض جديد)" className="field" />
          {pick('service', services, bs)}{pick('doctor', doctors, bd)}{when(bdate ?? day, btime)}<select name="source" className="field"><option value="phone">هاتف</option><option value="walk_in">حضور</option></select>
          <button formAction={appt.bind(null, 'new')} className="btn">حفظ الموعد</button></form></details>
      <details className="card p-3 open:col-span-2"><summary className="cursor-pointer font-semibold">الطبيب متأخر</summary>
        <form className="mt-3 flex gap-2">{hidden()}{pick('doctor', doctors)}<input name="minutes" type="number" min={5} max={240} defaultValue={20} className="field !w-24" /><button formAction={appt.bind(null, 'delay')} className="btn">أبلغ المرضى</button></form></details>
    </div>}
    {!rows.length && <p className="card mute p-8 text-center">{find ? 'لا نتائج.' : 'لا مواعيد في هذا اليوم.'}</p>}
    <div className="grid items-start gap-3 lg:grid-cols-2">{rows.map(a => <article key={a.id} className={`card flex gap-3 p-4 ${a.status === 'cancelled' ? 'opacity-60' : ''}`}>
      <div className="w-16 shrink-0 border-e-2 border-(--brand) text-center"><b className="text-lg">{a.t}</b><p className="mute !text-xs">{find ? a.day : a.room}</p></div>
      <div className="min-w-0 flex-1">
        <div className="flex items-center gap-2"><b className="me-auto truncate">{a.name ?? a.phone}</b><span className={`chip ${state[a.status][1]}`}>{state[a.status][0]}</span></div>
        <p className="mute truncate">{a.service} · {a.doctor} · {origin[a.source] ?? a.source}</p>
        <div className="mt-1 flex gap-1">{a.arrived_at && <span className="chip !text-emerald-700 dark:!text-emerald-300">في العيادة</span>}{a.misses >= 2 && <span className="chip hot">خطر غياب</span>}</div>
        {a.notes && <p className="mt-1 text-sm">{a.notes}</p>}
        {a.status !== 'cancelled' && <><form className="mt-3 flex flex-wrap gap-1.5">{hidden(a.id)}
          {!a.arrived_at && a.status !== 'attended' && <button formAction={appt.bind(null, 'arrived')} className="btn !py-1.5 text-sm">تسجيل الوصول</button>}
          <button formAction={appt.bind(null, 'attended')} className="ghost">حضر</button><button formAction={appt.bind(null, 'no_show')} className="ghost">لم يحضر</button></form>
        <details className="mt-2"><summary className="cursor-pointer mute">تعديل</summary><form className="mt-2 grid grid-cols-2 gap-2">{hidden(a.id)}{when()}
          <button formAction={appt.bind(null, 'move')} className="ghost">نقل وإشعار المريض</button><button formAction={appt.bind(null, 'followup')} className="ghost">موعد مراجعة</button>
          <button formAction={appt.bind(null, 'cancel_patient')} className="ghost">ألغاه المريض</button><button formAction={appt.bind(null, 'cancel_clinic')} className="ghost">ألغته العيادة</button>
          <input name="notes" defaultValue={a.notes ?? ''} placeholder="ملاحظة" className="field" /><button formAction={appt.bind(null, 'notes')} className="ghost">حفظ الملاحظة</button></form></details></>}
      </div>
    </article>)}</div>
  </main>;
}
