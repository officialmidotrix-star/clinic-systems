// Server-side client for WF-Staff-API (used by the dashboard server, never by the browser)
import crypto from 'node:crypto';

export async function staffApi(n8nUrl, secret, action, userId, data = {}, requestId = crypto.randomUUID()) {
  const raw = JSON.stringify({ ...data, action, user_id: userId, request_id: requestId, ts: Math.floor(Date.now() / 1000) });
  const sig = 'sha256=' + crypto.createHmac('sha256', secret).update(raw).digest('hex');
  const res = await fetch(`${n8nUrl}/webhook/staff-api`, {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-staff-signature': sig }, body: raw, signal: AbortSignal.timeout(90000),
  });
  return { status: res.status, body: res.status === 401 ? null : await res.json() };
}
