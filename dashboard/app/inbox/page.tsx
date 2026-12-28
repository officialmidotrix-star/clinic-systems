import crypto from 'node:crypto';
import Link from 'next/link';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import { act, logout } from './actions';
import Brand from '../brand';
import Refresh from './refresh';

const errors = { assigned_to_other: 'يتولى المحادثة زميل آخر.', window_closed_template_required: 'مرت 24 ساعة: أرسل قالب إعادة الفتح.', no_connection: 'تعذر الوصول إلى n8n. حاول مجدداً.' };
const mode = { bot: 'المساعد الآلي', staff: 'مع موظف', closed: 'مغلقة' };
const status = { lead: 'مهتم جديد', active: 'مريض نشط', in_follow_up: 'قيد المتابعة', dormant: 'منقطع' };
const source = { whatsapp_ad: 'إعلان واتساب', instagram_ad: 'إعلان إنستغرام', google: 'جوجل', referral: 'إحالة', walk_in: 'زيارة مباشرة', instagram: 'إنستغرام', friend: 'صديق' };
const channel = { whatsapp: 'واتساب', instagram: 'إنستغرام', messenger: 'ماسنجر', web: 'الموقع' };
const sender = { bot: 'المساعد', staff: 'الفريق', patient: '' };

export default async function Page({ searchParams }) {
  const s = await session(), q = await searchParams, id = Number(q.id) || 0, hot = q.f === 'alert';
  if (s.role === 'doctor') redirect('/appointments');
  const d = await asUser(s, async db => {
    const one = async (sql: string, ...a: unknown[]) => (await db.query(sql, a)).rows;
    const [me] = await one('SELECT name FROM users WHERE id=$1', s.uid);
    const [clinic] = await one("SELECT value->>'name' name, coalesce(value->>'timezone','Asia/Dubai') tz FROM settings WHERE key='clinic'");
    const list = await one(`SELECT c.id, c.mode, c.channel, c.last_inbound_at at, coalesce(p.full_name, p.phone, 'بلا اسم') name,
      (SELECT body FROM messages m WHERE m.conversation_id=c.id ORDER BY id DESC LIMIT 1) last,
      EXISTS(SELECT 1 FROM alerts a WHERE a.conversation_id=c.id AND a.resolved_at IS NULL) alert
      FROM conversations c JOIN patients p ON p.id=c.patient_id ORDER BY alert DESC, c.last_inbound_at DESC NULLS LAST LIMIT 100`);
    const msgs = await one('SELECT * FROM (SELECT id, direction, sender, body, status, created_at FROM messages WHERE conversation_id=$1 ORDER BY id DESC LIMIT 100) x ORDER BY id', id);
    const [c] = await one(`SELECT c.mode, c.channel, p.id pid, coalesce(p.full_name, p.phone) name, p.phone, p.status, p.source, p.notes, p.no_show_count, u.name assignee
      FROM conversations c JOIN patients p ON p.id=c.patient_id LEFT JOIN users u ON u.id=c.assigned_to WHERE c.id=$1`, id);
    const next = await one(`SELECT a.id, a.starts_at at, s.name_ar service, d.name doctor FROM appointments a JOIN services s ON s.id=a.service_id
      JOIN doctors d ON d.id=a.doctor_id WHERE a.patient_id=$1 AND a.starts_at>now() AND a.status IN ('booked','confirmed') ORDER BY a.starts_at LIMIT 3`, c?.pid ?? 0);
    return { me, clinic, list, msgs, c, next };
  });
  const out = <form action={logout}><button className="ghost">خروج</button></form>;
  const { me, clinic, list, msgs, c, next } = d;
  const fmt = (t, o: Intl.DateTimeFormatOptions) => t ? new Intl.DateTimeFormat('ar-u-nu-latn', { timeZone: clinic.tz, ...o }).format(t) : '';
  const time = t => fmt(t, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }), alerts = list.filter(x => x.alert).length;
  const ids = () => <><input type="hidden" name="id" value={id} /><input type="hidden" name="rid" value={crypto.randomUUID()} /></>;
  return <main className="h-dvh flex flex-col gap-3 p-3">
    <Refresh />
    <header className={`items-center gap-3 px-1 ${c ? 'hidden md:flex' : 'flex'}`}>
      <Brand />
      <div className="me-auto leading-tight"><b>{clinic.name}</b><p className="mute">{me.name}</p></div><Link href="/" className="ghost">الرئيسية</Link><Link href="/appointments" className="ghost">المواعيد</Link><Link href="/data" className="ghost">البيانات</Link>{out}
    </header>
    <div className="grid flex-1 min-h-0 min-w-0 grid-cols-1 grid-rows-1 gap-3 md:grid-cols-[20rem_1fr] xl:grid-cols-[20rem_1fr_17rem]">
      <nav className={`card flex-col min-h-0 ${c ? 'hidden md:flex' : 'flex'}`}>
        <div className="flex items-center gap-2 p-3">
          <h1 className="me-auto text-lg font-semibold">المحادثات</h1>
          <Link href="/inbox" className={`chip ${hot ? '' : '!text-white !bg-(--brand)'}`}>الكل {list.length}</Link>
          <Link href="/inbox?f=alert" className={`chip ${hot ? '!text-white !bg-(--brand)' : 'hot'}`}>تحتاج تدخلاً {alerts}</Link>
        </div>
        <ul className="overflow-y-auto px-2 pb-2">
          {!list.filter(x => !hot || x.alert).length && <li className="p-4 text-center mute">لا شيء ينتظرك هنا.</li>}
          {list.filter(x => !hot || x.alert).map(x => <li key={x.id}><Link href={`/inbox?id=${x.id}${hot ? '&f=alert' : ''}`} className={`flex gap-3 rounded-xl p-2.5 ${x.id === id ? 'bg-(--bg)' : 'hover:bg-(--bg)'}`}>
            <span className="av">{x.name[0]}</span>
            <span className="min-w-0 flex-1">
              <span className="flex items-baseline gap-2"><b className="truncate me-auto">{x.name}</b><span className="mute !text-xs">{time(x.at)}</span></span>
              <span className="block truncate mute" dir="auto">{x.last}</span>
              <span className="mt-1 flex gap-1"><span className="chip">{channel[x.channel]}</span>{x.mode === 'staff' && <span className="chip">مع موظف</span>}{x.alert && <span className="chip hot">تحتاج تدخلاً</span>}</span>
            </span>
          </Link></li>)}
        </ul>
      </nav>
      {!c ? <p className="card hidden md:grid place-items-center mute">اختر محادثة من القائمة لعرضها.</p> :
      <section className="card flex flex-col min-h-0">
        <header className="flex items-center gap-2 border-b border-(--line) p-3">
          <Link href="/inbox" className="ghost md:hidden" aria-label="رجوع">→</Link>
          <span className="av">{c.name[0]}</span>
          <div className="me-auto min-w-0 leading-tight"><b className="block truncate">{c.name}</b><p className="mute truncate">{mode[c.mode]}{c.assignee && `: ${c.assignee}`}</p></div>
          <form className="flex gap-1.5">{ids()}
            {c.mode === 'staff' && c.assignee ? <button formAction={act.bind(null, 'release')} className="ghost"><span className="hidden sm:inline">إعادة </span>للبوت</button> : <button formAction={act.bind(null, 'take')} className="btn !py-1.5 text-sm">استلام</button>}
            <button formAction={act.bind(null, 'close')} className="ghost">إغلاق</button>
          </form>
        </header>
        <div className="flex-1 overflow-y-auto flex flex-col-reverse p-4"><div className="flex flex-col gap-3">
          {msgs.map((m, i) => <div key={m.id} className="contents">
            {fmt(m.created_at, { dateStyle: 'medium' }) !== fmt(msgs[i - 1]?.created_at, { dateStyle: 'medium' }) && <span className="chip self-center">{fmt(m.created_at, { dateStyle: 'medium' })}</span>}
            <div className={`bubble ${m.direction === 'out' ? 'out' : m.direction === 'note' ? 'note' : ''}`}>
              <p dir="auto" className="whitespace-pre-wrap">{m.body}</p>
              <p className="mt-1 text-[11px] opacity-70">{[m.direction === 'note' ? 'ملاحظة داخلية' : sender[m.sender], time(m.created_at), m.status === 'failed' && 'لم تصل'].filter(Boolean).join(' · ')}</p>
            </div>
          </div>)}
        </div></div>
        {q.err && <p role="alert" className="px-4 text-sm text-red-500">{errors[q.err] ?? 'لم يُرسل: ' + q.err}</p>}
        <form className="m-3 rounded-xl border border-(--line) p-2">{ids()}
          <textarea name="text" rows={2} maxLength={1500} className="w-full resize-none bg-transparent px-2 outline-none" placeholder="اكتب رداً أو ملاحظة داخلية…" />
          <div className="flex flex-wrap justify-end gap-2">
            {q.err === 'window_closed_template_required' && <button formAction={act.bind(null, 'template')} className="ghost">إرسال قالب إعادة الفتح</button>}
            <button formAction={act.bind(null, 'note')} className="ghost">حفظ كملاحظة</button>
            <button formAction={act.bind(null, 'send_message')} className="btn !py-1.5">إرسال للمريض</button>
          </div>
        </form>
      </section>}
      {c && <aside className="card hidden xl:flex flex-col gap-4 overflow-y-auto p-4">
        <div className="grid justify-items-center gap-1 text-center"><span className="av !size-16 text-2xl">{c.name[0]}</span><b>{c.name}</b><bdi className="mute">{c.phone}</bdi></div>
        <dl className="grid gap-2 text-sm">{[['الحالة', status[c.status]], ['المصدر', source[c.source] ?? c.source ?? 'غير معروف'], ['القناة', channel[c.channel]], ['مرات الغياب', c.no_show_count]].map(([k, v]) =>
          <div key={k} className="flex justify-between"><dt className="mute">{k}</dt><dd>{v}</dd></div>)}</dl>
        <div><h2 className="mb-2 font-semibold">المواعيد القادمة</h2>
          {!next.length && <p className="mute">لا موعد محجوزاً.</p>}
          {next.map(a => <div key={a.id} className="mb-2 rounded-lg border-s-4 border-(--brand) bg-(--bg) p-2 text-sm"><b>{a.service}</b><p className="mute">{fmt(a.at, { weekday: 'short', day: 'numeric', month: 'short' })}، {time(a.at)} · {a.doctor}</p></div>)}
        </div>
      </aside>}
    </div>
  </main>;
}
