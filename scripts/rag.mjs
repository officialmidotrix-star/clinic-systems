// Knowledge base indexing and search. Usage: node rag.mjs index | search "question" [patientId]
import pg from 'pg';

export function chunk(text, max = 600) {
  const parts = text.split(/\n\s*\n/).flatMap(p => p.match(new RegExp(`[\\s\\S]{1,${max}}(?=\\s|$)|[\\s\\S]{1,${max}}`, 'g')) ?? []);
  const out = [];
  for (const p of parts.map(s => s.trim()).filter(Boolean)) {
    if (out.length && out.at(-1).length + p.length + 1 <= max) out[out.length - 1] += '\n' + p;
    else out.push(p);
  }
  return out;
}

const config = async db => (await db.query("SELECT value FROM settings WHERE key='embeddings'")).rows[0].value;
const modelId = c => `${c.model}@${c.dimensions}`;

async function embed(c, input) {
  const key = process.env.EMBEDDINGS_API_KEY;
  if (c.provider === 'api' && !key) throw new Error('EMBEDDINGS_API_KEY is not set');
  const res = await fetch(c.base_url.replace(/\/$/, '') + '/embeddings', {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...(key && c.provider === 'api' && { authorization: `Bearer ${key}` }) },
    body: JSON.stringify({ model: c.model, input, ...(c.provider === 'api' && { dimensions: c.dimensions }) }),
    signal: AbortSignal.timeout(30000),
  });
  if (!res.ok) throw new Error(`embeddings request failed: ${res.status}`);
  const vectors = (await res.json()).data.sort((a, b) => a.index - b.index).map(d => d.embedding);
  if (vectors.length !== input.length || vectors.some(v => v.length !== 1024)) throw new Error('unexpected embedding shape (need 1024 dimensions)');
  return vectors;
}

export async function indexKb(db) {
  const c = await config(db), model = modelId(c);
  const { rows } = await db.query(
    `SELECT id, title, body, md5(body) AS hash FROM kb_docs d WHERE approved AND NOT EXISTS
     (SELECT 1 FROM kb_chunks k WHERE k.doc_id = d.id AND k.model = $1 AND k.doc_hash = md5(d.body))`, [model]);
  for (const d of rows) {
    const chunks = chunk(d.body);
    const vectors = await embed(c, chunks.map(t => `${d.title}\n${t}`));
    await db.query('BEGIN');
    try {
      await db.query('DELETE FROM kb_chunks WHERE doc_id = $1', [d.id]);
      for (let i = 0; i < chunks.length; i++)
        await db.query('INSERT INTO kb_chunks(doc_id, content, embedding, model, doc_hash) VALUES ($1,$2,$3,$4,$5)',
          [d.id, chunks[i], JSON.stringify(vectors[i]), model, d.hash]);
      await db.query('COMMIT');
    } catch (e) { await db.query('ROLLBACK'); throw e; }
  }
  return rows.length;
}

export async function search(db, question, patientId = null, k = 3) {
  const c = await config(db);
  const { rows: [{ clean }] } = await db.query('SELECT redact($1, $2) AS clean', [question, patientId]);
  const [vector] = await embed(c, [clean]);
  return (await db.query('SELECT * FROM search_kb($1::vector, $2, $3)', [JSON.stringify(vector), modelId(c), k])).rows;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const [cmd, question, patientId] = process.argv.slice(2);
  const db = new pg.Client(); // standard PG* environment variables
  await db.connect();
  try {
    if (cmd === 'index') console.log(`indexed documents: ${await indexKb(db)}`);
    else if (cmd === 'search' && question) console.log(JSON.stringify(await search(db, question, patientId ?? null)));
    else throw new Error('usage: node rag.mjs index | search "question" [patientId]');
  } finally { await db.end(); }
}
