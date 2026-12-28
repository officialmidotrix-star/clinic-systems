// Real TCP login as n8n_user; embeddings are the local mock
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import pg from 'pg';
import { indexKb, search } from '../scripts/rag.mjs';

process.env.EMBEDDINGS_API_KEY = 'test-key';
const db = new pg.Client(); await db.connect();
const ok = name => console.log('PASS ' + name);
assert.equal(await indexKb(db), 5); ok('indexed the 5 approved documents only');
assert.equal(await indexKb(db), 0); ok('second run indexes nothing');
const hits = await search(db, 'النزيف بعد الخلع، رقمي 0501234567', 1);
assert.equal(hits[0].title, 'تعليمات بعد الخلع'); ok('search returns the extraction doc first (lexical mock)');
const sent = readFileSync(process.env.MOCK_LOG, 'utf8');
assert.ok(sent.includes('[number]') && !sent.includes('0501234567')); ok('phone number never left the server');
assert.ok(!(await search(db, 'التقسيط', null, 10)).some(h => h.title === 'مسودة غير معتمدة')); ok('unapproved draft never returned');
await db.end();
