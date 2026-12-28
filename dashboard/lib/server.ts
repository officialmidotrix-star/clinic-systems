import { Pool, PoolClient } from 'pg';
import crypto from 'node:crypto';
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';

const pool = new Pool({ connectionString: process.env.DATABASE_URL }); // dashboard_login: no rights before SET ROLE
export async function brand(): Promise<{ name: string; color: string; logo: string | null }> {
  try { return (await pool.query('SELECT public_brand() AS b')).rows[0].b; } catch { return { name: 'العيادة', color: '#0f766e', logo: null }; }
}
export type Session = { uid: number; role: 'reception' | 'doctor' | 'manager' | 'admin' };
const sign = (v: string) => {
  if (!process.env.SESSION_SECRET) throw new Error('SESSION_SECRET missing');
  return crypto.createHmac('sha256', process.env.SESSION_SECRET).update(v).digest('base64url');
};

const fails = new Map<string, { n: number; until: number }>();   // per process: enough for one instance per clinic
export async function login(email: string, password: string, verify: (p: string, h: string) => Promise<boolean>) {
  const key = email.toLowerCase(), f = fails.get(key);
  if (f && f.until > Date.now()) return 'locked';
  const u = (await pool.query('SELECT * FROM auth_lookup($1)', [email])).rows[0];
  if (!u || !(await verify(password, u.password_hash))) { const n = (f?.n ?? 0) + 1; fails.set(key, { n, until: n >= 5 ? Date.now() + 10 * 60e3 : 0 }); return false; }
  fails.delete(key);
  const v = `${u.id}.${u.role}.${Date.now() + 8 * 3600e3}`;
  (await cookies()).set('s', `${v}.${sign(v)}`, { httpOnly: true, sameSite: 'lax', secure: process.env.COOKIE_SECURE !== 'false', path: '/', maxAge: 8 * 3600 });
  return true;
}

export async function session(): Promise<Session> {
  const [uid, role, exp, mac] = ((await cookies()).get('s')?.value ?? '').split('.');
  const good = mac ? sign(`${uid}.${role}.${exp}`) : '';
  if (!mac || mac.length !== good.length || !crypto.timingSafeEqual(Buffer.from(mac), Buffer.from(good)) || +exp < Date.now()) redirect('/login');
  return { uid: +uid, role: role as Session['role'] };
}

// Every query runs as the signed-in role: the database enforces permissions
export async function asUser<T>(s: Session, fn: (db: PoolClient) => Promise<T>) {
  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    await db.query(`SET LOCAL ROLE app_${['reception', 'doctor', 'manager', 'admin'].find(r => r === s.role)}`);
    await db.query("SELECT set_config('app.user_id', $1, true)", [String(s.uid)]);
    const out = await fn(db);
    await db.query('COMMIT');
    return out;
  } catch (e) { await db.query('ROLLBACK'); throw e; } finally { db.release(); }
}

// A whole task as the signed-in role (several transactions inside): used by indexing
export async function asUserSession<T>(s: Session, fn: (db: PoolClient) => Promise<T>) {
  const db = await pool.connect();
  try {
    await db.query(`SET ROLE app_${['reception', 'doctor', 'manager', 'admin'].find(r => r === s.role)}`);
    await db.query("SELECT set_config('app.user_id', $1, false)", [String(s.uid)]);
    return await fn(db);
  } finally { await db.query('RESET ROLE').catch(() => {}); await db.query("SELECT set_config('app.user_id', '', false)").catch(() => {}); db.release(); }
}
