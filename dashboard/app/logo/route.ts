import { brand } from '@/lib/server';
export async function GET() {
  const m = /^data:(image\/(?:png|jpeg|webp));base64,(.+)$/.exec((await brand()).logo ?? '');
  if (!m) return new Response(null, { status: 404 });
  return new Response(Buffer.from(m[2], 'base64'), { headers: { 'content-type': m[1], 'cache-control': 'public, max-age=300', 'x-content-type-options': 'nosniff' } });
}
