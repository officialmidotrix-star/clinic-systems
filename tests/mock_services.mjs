// TEST ONLY. Fakes the embeddings API, the chat model and the Meta Graph API.
// The "model" is a fixed script: it proves the wiring and the guards, NOT how smart a real model is.
import http from 'node:http';
import { appendFileSync } from 'node:fs';
const embed = text => {
  const v = new Array(1024).fill(0);
  for (const w of text.split(/[^\p{L}\p{N}]+/u).filter(Boolean))
    for (let s = ` ${w} `, i = 0; i + 3 <= s.length; i++) {
      let h = 0; for (const ch of s.slice(i, i + 3)) h = (h * 31 + ch.codePointAt(0)) % 1024;
      v[h] += 1;
    }
  const n = Math.hypot(...v) || 1;
  return v.map(x => x / n);
};
const textOf = m => typeof m?.content === 'string' ? m.content : JSON.stringify(m?.content ?? '');
const pick = (s, re) => (s.match(re) || [])[1];
let seq = 0;
function script(messages) {
  const last = messages.map(m => m.role).lastIndexOf('user');
  const user = textOf(messages[last]);
  const tools = messages.slice(last + 1).filter(m => m.role === 'tool').map(textOf);
  const call = (name, args) => ({ content: null, tool_calls: [{ id: 'call_' + ++seq, type: 'function', function: { name, arguments: JSON.stringify(args) } }] });
  const say = content => ({ content });
  if (user.includes('Summarize this clinic chat')) return say('ملخص تجريبي: يسأل عن التنظيف');
  if (user.includes('llmdown')) return null;
  if (user.includes('wrongprice')) return say('السعر ٥ درهم فقط');
  if (user.includes('احجز')) {
    if (!tools.length) return call('find_slots', { service_id: '1', date: '' });
    if (tools.length === 1) return call('book_appointment', { service_id: '1', doctor_id: pick(tools[0], /doctor_id\\?"\s*:\s*(\d+)/), start: pick(tools[0], /start\\?"\s*:\s*\\?"([\dT:-]+)/) });
    return say(/ok\\?"\s*:\s*true/.test(tools[1]) ? 'تم حجز موعدك.' : 'لم يتم الحجز.');
  }
  if (user.includes('غيري')) return tools.length ? say(tools[0].includes('appointment_not_found') ? 'لم أجد هذا الموعد.' : 'تم.') : call('change_appointment', { appointment_id: '1', action: 'cancel', doctor_id: '', start: '' });
  if (user.includes('صور')) return tools.length ? say('هذه أمثلة معتمدة.') : call('send_approved_examples', { service_id: '5' });
  if (user.includes('سعر')) return tools.length ? say(`سعر التنظيف ${Number(pick(tools[0], /price\\?"\s*:\s*([\d.]+)/))} درهم`) : call('get_services', {});
  return say('أهلاً بك، كيف أساعدك؟');
}
http.createServer((req, res) => {
  let raw = ''; req.on('data', d => raw += d);
  req.on('end', () => {
    const body = raw ? JSON.parse(raw) : {};
    appendFileSync(process.env.MOCK_LOG, JSON.stringify({ path: req.url, body }) + '\n');
    const send = (status, obj) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)); };
    if (req.url.endsWith('/embeddings') && body.input[0].includes('embdown')) return send(500, {});
    if (req.url.endsWith('/embeddings')) return send(200, { data: body.input.map((t, index) => ({ index, embedding: embed(t) })) });
    if (req.url.endsWith('/chat/completions')) {
      const out = script(body.messages);
      if (!out) return send(500, { error: { message: 'mock outage' } });
      return send(200, { id: 'x' + ++seq, object: 'chat.completion', created: 1, model: body.model,
        choices: [{ index: 0, message: { role: 'assistant', ...out }, finish_reason: out.tool_calls ? 'tool_calls' : 'stop' }],
        usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } });
    }
    if (req.url.startsWith('/graph/')) {
      const to = String(body.to ?? body.recipient?.id);
      if (to.endsWith('999')) return send(400, { error: { message: 'mock rejection' } });
      return send(200, req.url.includes('/me/') ? { message_id: 'm.out.' + ++seq } : { messages: [{ id: 'wamid.out.' + ++seq }] });
    }
    send(404, {});
  });
}).listen(11555, '127.0.0.1');
