import Link from 'next/link';
import { redirect } from 'next/navigation';
import { session, asUser } from '@/lib/server';
import Top from '../top';

const src = { whatsapp_ad: 'إعلان واتساب', instagram_ad: 'إعلان إنستغرام', google: 'جوجل', referral: 'إحالة', walk_in: 'زيارة مباشرة', instagram: 'إنستغرام', friend: 'صديق' };
const why = { price: 'السعر', thinking: 'سيفكر', timing: 'التوقيت', other: 'أسباب أخرى' };
export default async function Page({ searchParams }) {
  const s = await session(), q = await searchParams, days = [7, 30, 90].includes(+q.days) ? +q.days : 30;
  if (!['manager', 'admin'].includes(s.role)) redirect('/appointments');
  const r = await asUser(s, async db => {
    const run = async (sql: string) => (await db.query(sql, [days])).rows;
    const w = "now() - $1::int * interval '1 day'";
    // AT TIME ZONE with a column value is ~90x slower than with a constant; the name is checked against the server's own list first
    const tz = (await db.query('SELECT name FROM pg_timezone_names WHERE name = clinic_tz()')).rows[0].name;
    const [k] = await run(`SELECT
      (SELECT count(*) FROM conversations WHERE last_inbound_at > ${w})::int inquiries,
      (SELECT count(*) FROM appointments WHERE source = 'bot' AND created_at > ${w})::int bot,
      (SELECT count(*) FROM appointments WHERE status = 'no_show' AND starts_at BETWEEN ${w} AND now())::int missed,
      (SELECT count(*) FROM appointments WHERE status IN ('attended','no_show') AND starts_at BETWEEN ${w} AND now())::int due,
      (SELECT round(avg(extract(epoch FROM c.first_response_at - m.t) / 60)::numeric, 1) FROM conversations c
         JOIN LATERAL (SELECT min(created_at) t FROM messages WHERE conversation_id = c.id AND direction = 'in') m ON true WHERE c.first_response_at IS NOT NULL AND m.t > ${w}) resp,
      (WITH h AS (SELECT weekday, min(starts) s, max(ends) e FROM working_hours GROUP BY 1)
         SELECT count(*) FROM messages m CROSS JOIN LATERAL (SELECT m.created_at AT TIME ZONE '${tz}' AS l) x
         WHERE m.direction = 'in' AND m.created_at > ${w} AND NOT EXISTS (SELECT 1 FROM h WHERE h.weekday = extract(dow FROM x.l) AND x.l::time BETWEEN h.s AND h.e))::int after_hours,
      lost_estimate((now() AT TIME ZONE clinic_tz())::date - $1::int, (now() AT TIME ZONE clinic_tz())::date) lost,
      (SELECT round(avg(rating), 1) FROM reviews WHERE source = 'private') rating, (SELECT count(*) FROM reviews WHERE source = 'private' AND rating <= 2)::int bad`);
    return { k, why: await run(`SELECT no_booking_reason r, count(*)::int n FROM conversations WHERE no_booking_reason IS NOT NULL AND last_inbound_at > ${w} GROUP BY 1 ORDER BY 2 DESC LIMIT 6`),
      src: await run(`SELECT coalesce(p.source, 'غير معروف') s, count(*)::int n, count(*) FILTER (WHERE EXISTS (SELECT 1 FROM appointments a WHERE a.patient_id = p.id AND a.status <> 'cancelled'))::int booked
        FROM patients p WHERE EXISTS (SELECT 1 FROM conversations c WHERE c.patient_id = p.id AND c.last_inbound_at > ${w}) GROUP BY 1 ORDER BY 2 DESC LIMIT 6`) };
  });
  const { k } = r, rate = k.due ? Math.round(100 * k.missed / k.due) : 0;
  const cards = [['استفسارات جديدة', k.inquiries], ['حجوزات من البوت', k.bot], ['متوسط أول رد (دقيقة)', k.resp ?? '—'], ['رسائل خارج الدوام', k.after_hours], ['نسبة عدم الحضور', `${rate}%`],
    [`فرص ضائعة (تقدير) · ${k.lost.leads} مهتمين`, k.lost.estimate], ['رضا المرضى (1-5)', k.rating ?? '—'], ['تقييمات سلبية', k.bad]];
  const bars = (title: string, rows: { l: string; n: number; sub?: string }[]) => <section className="card p-4"><h2 className="mb-3 text-lg font-semibold">{title}</h2>
    {!rows.length && <p className="mute">لا بيانات في هذه الفترة.</p>}{rows.map(x => <div key={x.l} className="mb-3"><div className="flex justify-between text-sm"><span>{x.l}</span><span className="mute">{x.sub ?? x.n}</span></div>
      <div className="mt-1 h-2 rounded-full" style={{ background: 'var(--bg)' }}><div className="h-2 rounded-full" style={{ width: `${Math.max(6, 100 * x.n / Math.max(...rows.map(y => y.n)))}%`, background: 'var(--brand)' }} /></div></div>)}</section>;
  return <main className="mx-auto flex max-w-5xl flex-col gap-4 p-3"><Top title="التقارير" />
    <div className="flex items-center gap-2"><h1 className="me-auto text-2xl font-semibold">أداء العيادة</h1>{[7, 30, 90].map(n => <Link key={n} href={`/reports?days=${n}`} className={`chip !px-3 !py-1.5 ${n === days ? '!bg-(--brand) !text-white' : ''}`}>{n} يوماً</Link>)}</div>
    <div className="grid grid-cols-2 gap-3 md:grid-cols-4">{cards.map(([a, b]) => <div key={a} className="card p-4"><p className="mute">{a}</p><b className="text-2xl">{b}</b></div>)}</div>
    <div className="grid gap-3 md:grid-cols-2">{bars('أسباب عدم الحجز', r.why.map(x => ({ l: why[x.r] ?? x.r, n: x.n })))}{bars('أداء المصادر (حجزوا من إجمالي)', r.src.map(x => ({ l: src[x.s] ?? x.s, n: x.n, sub: `${x.booked} من ${x.n}` })))}</div>
    <p className="mute">قيمة «لم يحجزوا» تقدير: عدد المهتمين بلا موعد × متوسط سعر الخدمات. الرضا كل الفترات.</p>
  </main>;
}
