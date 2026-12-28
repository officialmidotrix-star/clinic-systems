// End to end through a real running n8n. Started by tests/e2e.sh
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { readFileSync } from 'node:fs';
import pg from 'pg';
import { staffApi } from '../scripts/staffApi.mjs';

const URL_ = 'http://127.0.0.1:5678/webhook/clinic-inbound';
const db = new pg.Client(); await db.connect();
const q = async (sql, ...a) => (await db.query(sql, a)).rows;
const one = async (sql, ...a) => Object.values((await q(sql, ...a))[0] ?? {})[0];
const sleep = ms => new Promise(r => setTimeout(r, ms));
const log = () => readFileSync(process.env.MOCK_LOG, 'utf8').split('\n').filter(Boolean).map(JSON.parse);
const graph = to => log().filter(l => l.path.startsWith('/graph/') && (l.body.to === to || l.body.recipient?.id === to)).map(l => l.body);
const chats = () => log().filter(l => l.path.endsWith('/chat/completions')).length;
const textOf = b => b.text?.body ?? b.interactive?.body?.text ?? b.message?.text ?? '';
async function until(fn, label, ms = 25000) {
  for (const t0 = Date.now(); Date.now() - t0 < ms; await sleep(250)) if (await fn()) return;
  throw new Error('timeout: ' + label);
}
async function post(payload, { secret = process.env.META_APP_SECRET, header = 'x-hub-signature-256' } = {}) {
  const raw = JSON.stringify(payload);
  const sig = 'sha256=' + crypto.createHmac('sha256', secret).update(raw).digest('hex');
  const res = await fetch(URL_, { method: 'POST', headers: { 'content-type': 'application/json', [header]: sig }, body: raw });
  return res.status;
}
let n = 0;
const wa = (from, msg, name = 'Zainab Testname') => ({ object: 'whatsapp_business_account', entry: [{ changes: [{ field: 'messages', value: {
  contacts: [{ wa_id: from, profile: { name } }], messages: [{ from, id: msg.id ?? 'wamid.in.' + ++n, type: 'text', ...msg }] } }] }] });
const txt = (from, body, extra = {}, name) => wa(from, { text: { body }, ...extra }, name);
const patient = phone => one('SELECT id FROM patients WHERE phone = $1', '+' + phone);
const alerts = kind => one('SELECT count(*)::int FROM alerts WHERE kind = $1', kind);
let skipping = !!process.env.STAFF_ONLY;   // STAFF_ONLY=1 runs only the dashboard scenarios
const test = async (name, fn) => { if (skipping) return; try { await fn(); console.log('PASS ' + name); } catch (e) { console.log('FAIL ' + name + ': ' + e.message); process.exitCode = 1; } };
// send, expect 200 and `count` new outbound messages to this user
async function ask(from, payload, count = 1) {
  const before = graph(from).length;
  assert.equal(await post(payload), 200);
  await until(() => graph(from).length >= before + count, `reply to ${from}`);
  await sleep(700);
  return graph(from).slice(before);
}
const silent = async (from, payload) => { const b = graph(from).length; assert.equal(await post(payload), 200); await sleep(3000); assert.equal(graph(from).length, b, 'expected no reply'); };

await test('GET verification: right token echoes challenge, wrong token 403', async () => {
  const ok = await fetch(`${URL_}?hub.mode=subscribe&hub.verify_token=${process.env.META_VERIFY_TOKEN}&hub.challenge=4242`);
  assert.equal(await ok.text(), '4242');
  assert.equal((await fetch(`${URL_}?hub.mode=subscribe&hub.verify_token=bad&hub.challenge=1`)).status, 403);
});
await test('bad signature is rejected and nothing is stored', async () => {
  const inbound = "SELECT count(*)::int FROM messages WHERE direction = 'in'";   // the scheduler writes outbound rows meanwhile
  const before = await one(inbound);
  assert.equal(await post(txt('000000100', 'hello'), { secret: 'wrong' }), 401);
  assert.equal(await one(inbound), before);
});
const first = txt('000000100', 'كم سعر التنظيف, من فضلك؟ {x}', { id: 'wamid.first' });
await test('new patient: real price from DB, text stored intact, source question', async () => {
  const out = await ask('000000100', first, 2);
  assert.match(textOf(out[0]), /250 درهم/);
  assert.equal(out[1].type, 'interactive');
  assert.equal(await one("SELECT body FROM messages WHERE external_id = 'wamid.first'"), 'كم سعر التنظيف, من فضلك؟ {x}');
  assert.ok(await one('SELECT first_response_at FROM conversations WHERE patient_id = $1', await patient('000000100')));
});
await test('duplicate delivery is ignored', () => silent('000000100', first));
await test('source button is recorded', async () => {
  await ask('000000100', wa('000000100', { type: 'interactive', interactive: { button_reply: { id: 'src_instagram', title: 'إنستغرام' } } }));
  assert.equal(await one('SELECT source FROM patients WHERE phone = $1', '+000000100'), 'instagram');
});
await test('agent books a real free slot (find_slots then book)', async () => {
  const out = await ask('000000100', txt('000000100', 'احجز لي موعد تنظيف'), 2);
  assert.match(textOf(out[0]), /تم حجز/);
  assert.match(textOf(out[1]), /تأكيد الموعد: تنظيف أسنان \| \d{4}-\d\d-\d\d \d\d:\d\d/);
  assert.equal(await one("SELECT count(*)::int FROM appointments WHERE patient_id = $1 AND source = 'bot'", await patient('000000100')), 1);
});
await test('model cannot touch another patient appointment', async () => {
  const before = await one('SELECT status FROM appointments WHERE id = 1');
  const out = await ask('000000100', txt('000000100', 'الغ موعد غيري رقم 1'));
  assert.match(textOf(out[0]), /لم أجد/);
  assert.equal(await one('SELECT status FROM appointments WHERE id = 1'), before);
});
await test('approved example image is sent after the reply', async () => {
  const out = await ask('000000100', txt('000000100', 'عندكم صور تبييض؟'), 2);
  assert.equal(out[1].type, 'image');
});
await test('invented price is blocked and handed to staff', async () => {
  const before = await alerts('price_guard');
  const out = await ask('000000101', txt('000000101', 'wrongprice please'), 1);
  assert.doesNotMatch(textOf(out[0]), /٥|5 درهم/);
  assert.equal(await alerts('price_guard'), before + 1);
});
await test('model outage: polite fallback + alert', async () => {
  const before = await alerts('ai_failure');
  const out = await ask('000000102', txt('000000102', 'llmdown'), 1);
  assert.match(textOf(out[0]), /pass you|سأحوّلك/);
  assert.equal(await alerts('ai_failure'), before + 1);
});
await test('emergency: no AI call, alert, bot then stays silent', async () => {
  const calls = chats(), before = await alerts('emergency');
  const out = await ask('000000103', txt('000000103', 'عندي نزيف من بعد الخلع'));
  assert.match(textOf(out[0]), /998/);
  assert.equal(chats(), calls);
  assert.equal(await alerts('emergency'), before + 1);
  await silent('000000103', txt('000000103', 'وين أنتم؟'));
});
await test('STOP opts out and is logged', async () => {
  await ask('000000104', txt('000000104', 'STOP'));
  assert.ok(await one('SELECT opted_out_at FROM patients WHERE phone = $1', '+000000104'));
  assert.equal(await one("SELECT granted FROM consent_log WHERE patient_id = $1 AND purpose = 'marketing'", await patient('000000104')), false);
});
await test('image from patient: polite reply + alert', async () => {
  const before = await alerts('media');
  await ask('000000105', wa('000000105', { type: 'image', image: { id: '1' } }));
  assert.equal(await alerts('media'), before + 1);
});
await test('click-to-WhatsApp referral is stored', async () => {
  await ask('000000106', txt('000000106', 'مرحبا', { referral: { source_id: 'ad1', headline: 'h', ctwa_clid: 'abc' } }));
  assert.equal(await one("SELECT source_meta->>'ctwa_clid' FROM patients WHERE phone = '+000000106'"), 'abc');
});
const ig = (m) => ({ object: 'instagram', entry: [{ messaging: [{ sender: { id: 'ig-77' }, recipient: { id: 'page' }, message: m }] }] });
await test('Instagram DM answered on /me/messages; our own echo ignored', async () => {
  const out = await ask('ig-77', ig({ mid: 'ig.1', text: 'hello there, what is the price? سعر' }), 1);
  assert.equal(out[0].messaging_type, 'RESPONSE');
  await silent('ig-77', ig({ mid: 'ig.2', text: 'echo', is_echo: true }));
});
await test('website form: signed = lead + call task, no auto message', async () => {
  const form = { id: 'f1', phone: '+000000107', name: 'Web Lead', message: 'أريد موعد' };
  assert.equal(await post(form, { secret: 'wrong', header: 'x-clinic-signature' }), 401);
  assert.equal(await post(form, { secret: process.env.WEBFORM_SECRET, header: 'x-clinic-signature' }), 200);
  await until(async () => (await one("SELECT count(*)::int FROM tasks WHERE dedupe_key = 'web-web-f1'")) === 1, 'task');
  assert.equal(graph('000000107').length, 0);
});
await test('channel rejects the send: status failed + alert', async () => {
  const before = await alerts('send_failed');
  await ask('000000999', txt('000000999', 'مرحبا'), 1);
  await until(async () => (await alerts('send_failed')) > before, 'alert');
  assert.equal(await one("SELECT status FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE c.patient_id = $1 AND direction = 'out' ORDER BY m.id LIMIT 1", await patient('000000999')), 'failed');
});
await test('delivery status webhook updates the message', async () => {
  const id = await one("SELECT external_id FROM messages WHERE direction = 'out' AND external_id LIKE 'wamid.out.%' LIMIT 1");
  assert.equal(await post({ object: 'whatsapp_business_account', entry: [{ changes: [{ value: { statuses: [{ id, status: 'read' }] } }] }] }), 200);
  await until(async () => (await one('SELECT status FROM messages WHERE external_id = $1', id)) === 'read', 'status');
});
await test('long chat gets an automatic summary', async () => {
  await ask('000000108', txt('000000108', 'مرحبا'), 1);
  const cid = await one('SELECT id FROM conversations WHERE patient_id = $1', await patient('000000108'));
  await q("INSERT INTO messages(conversation_id, channel, direction, sender, body) SELECT $1, 'whatsapp', 'out', 'bot', 'رسالة ' || g FROM generate_series(1,14) g", cid);
  await ask('000000108', txt('000000108', 'مرحبا مجدداً'), 1);
  await until(async () => (await one('SELECT summary FROM conversations WHERE id = $1', cid))?.startsWith('ملخص'), 'summary');
});
await test('name and phone never reach the model or embeddings', async () => {
  await ask('000000109', txt('000000109', 'أنا زينب ورقمي 0501234567', {}, 'زينب التجريبية'), 1);
  const sent = JSON.stringify(log().filter(l => !l.path.startsWith('/graph/')));
  for (const secret of ['0501234567', 'زينب', 'Zainab', '000000100', '000000109']) assert.ok(!sent.includes(secret), 'leaked ' + secret);
  assert.ok(sent.includes('[number]') && sent.includes('[name]'));
});
await test('expressions typed by a patient are never evaluated (no secret leaks)', async () => {
  await ask('000000130', txt('000000130', 'اختبار {{ $env.META_APP_SECRET }} و ={{ $env.STAFF_API_SECRET }} و {{ $env.WEBFORM_SECRET }}'), 1);
  const traffic = JSON.stringify(log());
  for (const s of [process.env.META_APP_SECRET, process.env.STAFF_API_SECRET, process.env.WEBFORM_SECRET]) assert.ok(!traffic.includes(s), 'leaked ' + s);
});
await test('signed but malformed body is rejected, not crashed', async () => {
  const raw = 'not json at all', sig = 'sha256=' + crypto.createHmac('sha256', process.env.META_APP_SECRET).update(raw).digest('hex');
  const bad = (await fetch(URL_, { method: 'POST', headers: { 'x-hub-signature-256': sig, 'content-type': 'application/json' }, body: raw })).status;
  assert.ok(bad >= 400 && bad < 500, 'status ' + bad);   // refused (n8n itself answers 4xx for unparsable JSON, our check 401), never accepted, never a crash (5xx)
  assert.equal(await post(txt('000000131', 'مرحبا')), 200);
});
await test('demo mode: 5 messages, closing + owner alert, then silence, then consent', async () => {
  await q(`UPDATE settings SET value = value || '{"enabled":true}' WHERE key = 'demo_mode'`);
  const from = '000000110';
  for (let i = 1; i <= 4; i++) await ask(from, txt(from, 'مرحبا ' + i), i === 1 ? 2 : 1);
  const out = await ask(from, txt(from, 'مرحبا 5'), 2);
  assert.match(textOf(out[1]), /موافق/);
  await until(() => graph('00000099111').some(b => b.template?.name === 'demo_alert'), 'owner alert');
  const params = graph('00000099111')[0].template.components[0].parameters.map(p => p.text);
  assert.deepEqual(params, ['Zainab Testname', '+' + from]);
  await silent(from, txt(from, 'مرحبا 6'));
  await ask(from, txt(from, 'موافق'), 1);
  assert.equal(await one("SELECT granted FROM consent_log WHERE patient_id = $1 AND purpose = 'data_storage'", await patient(from)), true);
  await q(`UPDATE settings SET value = value || '{"enabled":false}' WHERE key = 'demo_mode'`);
});
await test('send rules: window, templates, marketing consent, opt-out', async () => {
  const p = async o => (await one('SELECT prepare_send($1::jsonb)', JSON.stringify(o))).reason ?? 'ok';
  assert.equal(await p({ patient_id: 1, category: 'utility', text: 'x' }), 'window_closed_template_required');
  assert.equal(await p({ patient_id: 1, category: 'utility', template: { name: 'reminder_24h', vars: ['a', 'b'] } }), 'ok');
  assert.equal(await p({ patient_id: 3, category: 'marketing', template: { name: 'reactivation' } }), 'no_marketing_consent');
  assert.equal(await p({ patient_id: await patient('000000104'), category: 'followup', text: 'x' }), 'opted_out');
  assert.equal(await p({ patient_id: 1, category: 'utility', template: { name: 'reactivation' } }), 'template_category_mismatch');
});
await test('embeddings outage: the patient still gets an answer', async () => {
  const out = await ask('000000119', txt('000000119', 'embdown مرحبا'), 1);
  assert.match(textOf(out[0]), /أهلاً|كيف أساعدك/);
});
await test('one webhook with two patients: each gets own reply and own booking', async () => {
  const payload = wa('000000120', { text: { body: 'احجز لي موعد' } });
  payload.entry[0].changes.push(wa('000000121', { text: { body: 'احجز لي موعد' } }).entry[0].changes[0]);
  assert.equal(await post(payload), 200);
  await until(() => ['000000120', '000000121'].every(u => graph(u).some(b => /تم حجز/.test(textOf(b)))), 'both replies');
  for (const u of ['000000120', '000000121'])
    assert.equal(await one("SELECT count(*)::int FROM appointments WHERE patient_id = $1 AND source = 'bot'", await patient(u)), 1, u);
});
await test('two simultaneous first messages create one patient', async () => {
  const codes = await Promise.all([post(txt('000000122', 'مرحبا أ')), post(txt('000000122', 'مرحبا ب'))]);
  assert.deepEqual(codes, [200, 200]);
  await until(() => graph('000000122').length >= 2, 'replies');
  assert.equal(await one("SELECT count(*)::int FROM patients WHERE phone = '+000000122'"), 1);
  assert.equal(await one("SELECT count(*)::int FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE c.patient_id = $1 AND direction = 'in'", await patient('000000122')), 2);
});
// ===== WF-Scheduler =====
const tpl = (to, name) => graph(to).filter(b => b.template?.name === name);
const payload = m => m.template.components.find(c => c.type === 'button').parameters[0].payload;
const staff = phone => tpl('00000088111', 'staff_escalation').filter(b => b.template.components[0].parameters.some(p => p.text === '+' + phone));
const tap = (from, id) => wa(from, { type: 'button', button: { payload: id, text: 'x' } });
async function person(phone) {
  const id = await one('INSERT INTO patients(full_name, phone) VALUES ($1, $2) RETURNING id', 'Sched Test', '+' + phone);
  await q("INSERT INTO identities VALUES ($1, 'whatsapp', $2)", id, phone);
  return id;
}
const appt = (pid, at, status = 'booked') => one(`INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source, status, created_at)
  VALUES ($1, 1, 1, ${at}, 'phone', $2, now() - interval '10 days') RETURNING id`, pid, status);
const count = async (sql, ...a) => one(`SELECT count(*)::int FROM ${sql}`, ...a);
await q("UPDATE appointments SET status = 'cancelled' WHERE starts_at > now() - interval '6 days'");
let aid;
await test('24h reminder: once, as approved template with 3 buttons', async () => {
  aid = await appt(await person('000000200'), "date_trunc('hour', now()) + interval '20 hours'");
  await until(() => tpl('000000200', 'reminder_24h').length > 0, 'reminder');
  await sleep(7000);
  assert.equal(tpl('000000200', 'reminder_24h').length, 1);
  assert.equal(payload(tpl('000000200', 'reminder_24h')[0]), 'ap_confirm_' + aid);
});
await test('Confirm button: handled by code, no AI call', async () => {
  const calls = chats();
  const out = await ask('000000200', tap('000000200', 'ap_confirm_' + aid), 2);
  assert.match(textOf(out[0]), /ننتظرك/); assert.match(textOf(out[1]), /تأكيد الموعد/);
  assert.equal(chats(), calls);
  assert.equal(await one('SELECT status FROM appointments WHERE id = $1', aid), 'confirmed');
});
await test('Cancel button: slot offered to waiting list, who books it with one tap', async () => {
  const w = await person('000000201');
  await q("INSERT INTO waitlist(patient_id, service_id, wanted) VALUES ($1, 1, tstzrange(now(), now() + interval '3 days'))", w);
  await ask('000000200', tap('000000200', 'ap_cancel_' + aid), 2);
  await until(() => tpl('000000201', 'waitlist_slot').length > 0, 'offer');
  const out = await ask('000000201', tap('000000201', payload(tpl('000000201', 'waitlist_slot')[0])), 2);
  assert.match(textOf(out[0]), /تم الحجز/);
  assert.equal(await count("appointments WHERE patient_id = $1 AND status = 'booked'", w), 1);
});
await test('after a visit: review link + separate question; low score reaches a manager', async () => {
  const pid = await person('000000202');
  await appt(pid, "now() - interval '3 days'", 'attended');
  await until(() => tpl('000000202', 'review_request').length && tpl('000000202', 'satisfaction').length, 'review');
  await ask('000000202', txt('000000202', '١'), 1);
  assert.equal(await one("SELECT rating FROM reviews WHERE patient_id = $1 AND source = 'private'", pid), 1);
  await until(() => staff('000000202').length > 0, 'escalation');
});
await test('silent lead: free follow-up inside 24h; later one without consent becomes a phone task', async () => {
  const a = await person('000000203'), b = await person('000000204');
  await q("INSERT INTO conversations(patient_id, channel, last_inbound_at) VALUES ($1,'whatsapp', now() - interval '21 hours'), ($2,'whatsapp', now() - interval '84 hours')", a, b);
  await until(() => graph('000000203').some(m => m.type === 'text'), 'follow up');
  await until(async () => (await count("tasks WHERE patient_id = $1 AND type = 'call' AND dedupe_key LIKE 'fb-%'", b)) === 1, 'phone task');
  assert.equal(graph('000000204').length, 0);
});
await test('unanswered message: alert and staff escalation', async () => {
  const pid = await person('000000205');
  const cid = await one("INSERT INTO conversations(patient_id, channel, mode, last_inbound_at) VALUES ($1,'whatsapp','staff', now()) RETURNING id", pid);
  await q("INSERT INTO messages(conversation_id, channel, external_id, direction, sender, body, created_at) VALUES ($1,'whatsapp','old205','in','patient','؟', now() - interval '20 minutes')", cid);
  await until(() => staff('000000205').length > 0, 'escalation');
  assert.equal(await count("alerts WHERE kind = 'unanswered' AND conversation_id = $1", cid), 1);
});
await test('emergency reaches staff immediately', async () => {
  await ask('000000206', txt('000000206', 'عندي نزيف'), 1);
  await until(() => staff('000000206').length > 0, 'escalation');
});
await test('reminder rejected by the channel becomes a phone task', async () => {
  const pid = await person('000001999');
  await appt(pid, "date_trunc('hour', now()) + interval '22 hours'");
  await until(async () => (await count("tasks WHERE patient_id = $1 AND type = 'call'", pid)) === 1, 'phone task');
});
// ===== WF-Staff-API =====
const N8N = 'http://127.0.0.1:5678';
skipping = false;
const api = (action, user, data, rid) => staffApi(N8N, process.env.STAFF_API_SECRET, action, user, data, rid);
const conv = async phone => one('SELECT id FROM conversations WHERE patient_id = $1', await patient(phone));
const sentText = (to, t) => graph(to).filter(b => textOf(b).includes(t)).length;
await test('staff API: wrong signature and old request are rejected', async () => {
  assert.equal((await staffApi(N8N, 'wrong', 'take', 3, { conversation_id: 1 })).status, 401);
  const raw = JSON.stringify({ action: 'take', user_id: 3, conversation_id: 1, request_id: 'old-request', ts: Math.floor(Date.now() / 1000) - 900 });
  const sig = 'sha256=' + crypto.createHmac('sha256', process.env.STAFF_API_SECRET).update(raw).digest('hex');
  assert.equal((await fetch(`${N8N}/webhook/staff-api`, { method: 'POST', headers: { 'x-staff-signature': sig, 'content-type': 'application/json' }, body: raw })).status, 401);
});
await test('staff replies: patient gets it, bot goes silent, colleague is blocked', async () => {
  await ask('000000300', txt('000000300', 'مرحبا'), 2);
  const r = await api('send_message', 3, { conversation_id: await conv('000000300'), text: 'معك ريم من الاستقبال' });
  assert.equal(r.body.sent, 1, JSON.stringify(r.body));
  assert.equal(sentText('000000300', 'معك ريم'), 1);
  await silent('000000300', txt('000000300', 'شكراً'));
  const other = await api('send_message', 7, { conversation_id: await conv('000000300'), text: 'x' });
  assert.equal(other.status, 409); assert.equal(other.body.reason, 'assigned_to_other');
});
await test('double click sends once', async () => {
  const rid = crypto.randomUUID(), data = { conversation_id: await conv('000000300'), text: 'مرة واحدة فقط' };
  await api('send_message', 3, data, rid);
  assert.equal((await api('send_message', 3, data, rid)).body.reason, 'duplicate_request');
  assert.equal(sentText('000000300', 'مرة واحدة فقط'), 1);
});
await test('release: the assistant answers again', async () => {
  assert.equal((await api('release', 3, { conversation_id: await conv('000000300') })).body.ok, true);
  await ask('000000300', txt('000000300', 'مرحبا من جديد'), 1);
});
await test('closed 24h window: clear reason, approved template reopens it', async () => {
  const pid = await person('000000301');
  const cid = await one("INSERT INTO conversations(patient_id, channel, last_inbound_at) VALUES ($1, 'whatsapp', now() - interval '2 days') RETURNING id", pid);
  const no = await api('send_message', 3, { conversation_id: cid, text: 'مرحبا' });
  assert.equal(no.body.reason, 'window_closed_template_required', JSON.stringify(no.body));
  assert.equal((await api('send_message', 3, { conversation_id: cid, template: 'staff_followup' })).body.ok, true);
  assert.equal(tpl('000000301', 'staff_followup').length, 1);
});
await test('appointment change notice, and its Cancel button works', async () => {
  const id = await appt(await person('000000302'), "date_trunc('hour', now()) + interval '50 hours'");
  assert.equal((await api('notify_appointment', 3, { appointment_id: id })).body.sent, 1);
  assert.equal(tpl('000000302', 'appointment_changed').length, 1);
  await ask('000000302', tap('000000302', 'ap_cancel_' + id), 2);
  assert.equal(await one('SELECT status FROM appointments WHERE id = $1', id), 'cancelled');
});
await test('doctor running late: only that doctor upcoming patients are told', async () => {
  const soon = await person('000000303'), later = await person('000000304');
  for (const [p, h] of [[soon, 1], [later, 30]]) await q(`INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES ($1, 2, 1, now() + make_interval(hours => $2), 'phone')`, p, h);
  const r = await api('doctor_delay', 3, { doctor_id: 2, minutes: 25 });
  assert.equal(r.body.sent, 1, JSON.stringify(r.body));
  assert.equal(tpl('000000303', 'doctor_delay').length, 1);
  assert.equal(tpl('000000304', 'doctor_delay').length, 0);
});
await test('offer: queued for consented patients only, delivered by the scheduler', async () => {
  const yes = await person('000000305'); await person('000000306');
  await q("UPDATE patients SET status = 'dormant', marketing_consent = (id = $1) WHERE phone IN ('+000000305', '+000000306')", yes);
  assert.equal((await api('send_offer', 3, { offer_id: 1 })).status, 403);
  assert.ok((await api('send_offer', 2, { offer_id: 1 })).body.queued >= 1);
  await until(() => tpl('000000305', 'offer').length === 1, 'offer');
  assert.equal(tpl('000000306', 'offer').length, 0);
});
await test('database down: webhook fails so Meta retries, nothing lost', async () => {
  const msg = txt('000000111', 'مرحبا', { id: 'wamid.retry' });
  await q('ALTER ROLE n8n_user NOLOGIN');
  await q("SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = 'n8n_user'");
  try { assert.ok((await post(msg)) >= 500, 'must not answer 200'); }
  finally { await q('ALTER ROLE n8n_user LOGIN'); }
  await ask('000000111', msg, 1);
});
await db.end();
