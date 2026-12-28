import Link from 'next/link';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import Top from './top';
import { home } from './home-actions';

const kind = { emergency: 'حالة طارئة', handoff: 'تحويل لموظف', unanswered: 'رسالة بلا رد', media: 'صورة أو صوت', price_guard: 'سعر مرفوض', ai_failure: 'تعذر رد الذكاء', send_failed: 'فشل إرسال', negative_feedback: 'تقييم سلبي', late_cancel: 'إلغاء متأخر', web_lead: 'طلب من الموقع', flood: 'رسائل كثيرة', complaint: 'شكوى', demo_lead: 'مجرّب ديمو' };
const hot = ['emergency', 'complaint', 'negative_feedback'];

export default async function Page() {
  const s = await session();
  if (s.role === 'doctor') redirect('/appointments');
  const d = await asUser(s, async db => {
    const run = async (sql: string) => (await db.query(sql)).rows;
    return {
      name: (await run("SELECT value->>'name' n FROM settings WHERE key='clinic'"))[0].n,
      today: await run(`SELECT to_char(a.starts_at AT TIME ZONE clinic_tz(), 'HH24:MI') t, coalesce(p.full_name, p.phone) who, s.name_ar service, d.name doctor, a.status FROM appointments a JOIN patients p ON p.id = a.patient_id
        JOIN services s ON s.id = a.service_id JOIN doctors d ON d.id = a.doctor_id WHERE a.starts_at >= date_trunc('day', now() AT TIME ZONE clinic_tz()) AT TIME ZONE clinic_tz() AND a.starts_at < (date_trunc('day', now() AT TIME ZONE clinic_tz()) + interval '1 day') AT TIME ZONE clinic_tz() AND a.status <> 'cancelled' ORDER BY a.starts_at`),
      alerts: await run(`SELECT a.id, a.kind, a.conversation_id, coalesce(p.full_name, p.phone, '—') who FROM alerts a LEFT JOIN patients p ON p.id = a.patient_id WHERE a.resolved_at IS NULL ORDER BY a.created_at DESC LIMIT 30`),
      calls: await run(`SELECT t.id, coalesce(p.full_name, p.phone, '—') who, t.note, to_char(t.due_at AT TIME ZONE clinic_tz(), 'MM-DD HH24:MI') due FROM tasks t LEFT JOIN patients p ON p.id = t.patient_id WHERE t.type = 'call' AND t.status = 'pending' ORDER BY t.due_at LIMIT 20`),
    };
  });
  const open = d.today.filter(a => !['attended', 'no_show'].includes(a.status));
  return <main className="mx-auto flex max-w-6xl flex-col gap-4 p-3"><Top title={d.name} />
    <h1 className="text-2xl font-semibold">أهلاً بك</h1>
    <div className="grid grid-cols-3 gap-3">{[['مواعيد اليوم', d.today.length], ['تحتاج تدخلاً', d.alerts.length], ['مهام اتصال', d.calls.length]].map(([k, v]) =>
      <div key={k} className="card p-4"><p className="mute">{k}</p><b className="text-3xl">{v}</b></div>)}</div>
    <div className="grid items-start gap-3 lg:grid-cols-2">
      <section className="card p-4"><h2 className="mb-3 text-lg font-semibold">تحتاج تدخلاً</h2>
        {!d.alerts.length && <p className="mute">لا شيء ينتظرك. 👌</p>}
        <div className="grid gap-2">{d.alerts.map(a => <form key={a.id} data-alert className="flex flex-wrap items-center gap-2 rounded-lg border border-(--line) p-2">
          <input type="hidden" name="id" value={a.id} /><span className={`chip ${hot.includes(a.kind) ? 'hot' : ''}`}>{kind[a.kind] ?? a.kind}</span><b className="me-auto min-w-0 truncate">{a.who}</b>
          {a.conversation_id && <Link href={`/inbox?id=${a.conversation_id}`} className="ghost">فتح</Link>}<button formAction={home.bind(null, 'resolve')} className="ghost">تمت المعالجة</button></form>)}</div></section>
      <section className="card p-4"><h2 className="mb-3 text-lg font-semibold">مهام الاتصال</h2>
        {!d.calls.length && <p className="mute">لا مهام اتصال.</p>}
        <div className="grid gap-2">{d.calls.map(c => <form key={c.id} data-call className="rounded-lg border border-(--line) p-2">
          <input type="hidden" name="id" value={c.id} /><div className="flex gap-2"><b className="me-auto">{c.who}</b><span className="mute">{c.due}</span></div><p className="mute">{c.note}</p>
          <div className="mt-2 flex gap-2"><input name="outcome" placeholder="نتيجة الاتصال" className="field min-w-0 !py-1" /><button formAction={home.bind(null, 'call')} className="btn !py-1 text-sm">تم</button></div></form>)}</div></section>
    </div>
    <section className="card p-4"><div className="mb-3 flex"><h2 className="me-auto text-lg font-semibold">مواعيد اليوم</h2><Link href="/appointments" className="ghost">الكل</Link></div>
      {!d.today.length && <p className="mute">لا مواعيد اليوم.</p>}
      <div className="grid gap-2 sm:grid-cols-2">{d.today.map((a, i) => <div key={i} className="flex gap-3 rounded-lg border border-(--line) p-2"><b>{a.t}</b><span className="min-w-0 flex-1"><b className="block truncate">{a.who}</b><span className="mute truncate block">{a.service} · {a.doctor}</span></span>
        <span className="chip h-fit shrink-0">{{ booked: 'محجوز', confirmed: 'مؤكد', attended: 'حضر', no_show: 'لم يحضر' }[a.status]}</span></div>)}</div>
      {open.length === 0 && d.today.length > 0 && <p className="mute mt-2">انتهت مواعيد اليوم.</p>}</section>
  </main>;
}
