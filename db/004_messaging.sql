-- Phase 3: inbound decisions, agent tools and the single send path. n8n only moves data.
ALTER TABLE patients ADD COLUMN source_asked boolean NOT NULL DEFAULT false;
ALTER TABLE conversations ADD COLUMN pending_media jsonb, ADD COLUMN summary_upto bigint NOT NULL DEFAULT 0;
CREATE UNIQUE INDEX ON conversations (patient_id, channel);
GRANT INSERT (source_asked), UPDATE (source_asked) ON patients TO n8n_user;

INSERT INTO settings(key, value) VALUES
 ('channels', '{"graph_url":"https://graph.facebook.com/v26.0","whatsapp_phone_number_id":"","media_base_url":""}'),
 ('texts', '{
   "ar":{"emergency":"وصلتنا رسالتك وحوّلناها الآن إلى أحد موظفينا. إذا كانت الحالة شديدة (نزيف لا يتوقف أو صعوبة في التنفس) اتصل بالطوارئ على {emergency}.",
         "handoff":"سأحوّلك إلى أحد موظفينا وسيرد عليك قريباً.",
         "media":"وصلتني رسالتك. لا أستطيع فتح الصور أو الصوت، وسيطّلع عليها أحد موظفينا.",
         "stop":"تم. لن تصلك رسائل ترويجية أو متابعات. تذكيرات مواعيدك المحجوزة تبقى.",
         "source_thanks":"شكراً لك.", "consent_thanks":"شكراً، سجّلنا موافقتك.",
         "demo_closing":"وصلنا إلى نهاية التجربة، شكراً لوقتك. إذا كنت توافق على حفظ اسمك ورقمك للتواصل معك فأرسل: موافق",
         "ask_source":"سؤال صغير: كيف عرفتنا؟", "sources":["إنستغرام","جوجل","صديق"]},
   "en":{"emergency":"We received your message and passed it to our staff now. If it is severe (bleeding that will not stop or trouble breathing) call emergency services on {emergency}.",
         "handoff":"I will pass you to a member of our team who will reply shortly.",
         "media":"Got your message. I cannot open images or audio, so a team member will check it.",
         "stop":"Done. You will not receive promotions or follow-ups. Reminders for booked appointments stay.",
         "source_thanks":"Thank you.", "consent_thanks":"Thank you, your consent is recorded.",
         "demo_closing":"That is the end of the demo, thank you. If you agree that we keep your name and number to contact you, reply: I agree",
         "ask_source":"Quick question: how did you hear about us?", "sources":["Instagram","Google","A friend"]}}')
ON CONFLICT (key) DO NOTHING;
UPDATE settings SET value = '{"enabled":true,"model":""}' WHERE key = 'ai_model';
INSERT INTO templates(name, lang, category, body, approved) VALUES
 ('demo_alert','ar','utility','مجرّب جديد للديمو: {{1}} - {{2}}', false) ON CONFLICT DO NOTHING;

CREATE FUNCTION setting(k text) RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT value FROM settings WHERE key = k $$;
CREATE FUNCTION clinic_tz() RETURNS text LANGUAGE sql STABLE AS
  $$ SELECT coalesce((SELECT value->>'timezone' FROM settings WHERE key='clinic'), 'Asia/Dubai') $$;
CREATE FUNCTION ar_norm(t text) RETURNS text LANGUAGE sql IMMUTABLE AS
  $$ SELECT translate(regexp_replace(lower(trim(t)), '[ً-ْـ]', '', 'g'), 'أإآىة', 'اااية') $$;
CREATE FUNCTION detect_lang(t text, prev text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN a >= 2 AND a >= e THEN 'ar' WHEN e >= 4 AND e > a THEN 'en' ELSE coalesce(prev, 'ar') END
  FROM (SELECT length(regexp_replace(t, '[^ء-ي]', '', 'g')) a, length(regexp_replace(t, '[^A-Za-z]', '', 'g')) e) x $$;
-- Keyword screen that runs BEFORE any AI. It over-escalates on purpose.
CREATE FUNCTION is_emergency(t text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
  SELECT ar_norm(t) ~ '(نزيف|ينزف|تورم|وارم|انتفاخ|منفوخ|(الم|وجع) (شديد|قوي|فظيع)|يوجعني بزاف|صعوبه (في )?التنفس|ضيق (في )?التنفس|اغماء|انتحار|اقتل نفسي|severe pain|bleeding|swelling|swollen|fever|can.?t breathe|difficulty breathing|fainted|suicid|kill myself)'
      OR ar_norm(t) ~ '(^|[^ء-ي])(و|ال)?(ورم|دم|حمي)($|[^ء-ي])' $$;

CREATE FUNCTION inbound(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  ch text := p->>'channel'; uid text := p->>'user_id'; txt text := coalesce(p->>'text',''); kind text := p->>'type';
  pid int; ph text; pat patients%ROWTYPE; conv conversations%ROWTYPE; mid bigint; n int;
  demo jsonb := setting('demo_mode'); ai jsonb := setting('ai_model'); tx jsonb; lng text;
  act text := 'agent'; quick jsonb; demo_last boolean := false; ask boolean := false; reply text; send jsonb; after jsonb;
BEGIN
  IF kind = 'status' THEN
    UPDATE messages SET status = p->>'status' WHERE channel = ch AND external_id = p->>'msg_id' AND direction = 'out';
    IF p->>'status' = 'failed' THEN
      INSERT INTO alerts(kind, patient_id, conversation_id) SELECT 'send_failed', c.patient_id, c.id
        FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE m.channel = ch AND m.external_id = p->>'msg_id';
    END IF;
    RETURN '{"action":"ignore"}';
  END IF;
  IF uid IS NULL OR p->>'msg_id' IS NULL THEN RETURN '{"action":"ignore"}'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext(ch || ':' || uid));
  IF EXISTS (SELECT 1 FROM messages WHERE channel = ch AND external_id = p->>'msg_id') THEN RETURN '{"action":"duplicate"}'; END IF;

  IF ch IN ('whatsapp','web') THEN ph := '+' || regexp_replace(coalesce(p->>'phone', uid), '\D', '', 'g'); END IF;
  SELECT patient_id INTO pid FROM identities WHERE channel = ch AND external_id = uid;
  IF pid IS NULL THEN
    SELECT id INTO pid FROM patients WHERE phone = ph;
    IF pid IS NULL THEN INSERT INTO patients(full_name, phone) VALUES (p->>'name', ph) RETURNING id INTO pid; END IF;
    INSERT INTO identities(patient_id, channel, external_id) VALUES (pid, ch, uid);
  END IF;
  INSERT INTO conversations(patient_id, channel) VALUES (pid, ch) ON CONFLICT (patient_id, channel)
    DO UPDATE SET mode = CASE WHEN conversations.mode = 'closed' THEN 'bot' ELSE conversations.mode END
    RETURNING * INTO conv;
  UPDATE conversations SET last_inbound_at = now() WHERE id = conv.id;
  INSERT INTO messages(conversation_id, channel, external_id, direction, sender, body, media)
    VALUES (conv.id, ch, p->>'msg_id', 'in', 'patient', txt, p->'media') RETURNING id INTO mid;

  SELECT * INTO pat FROM patients WHERE id = pid;
  lng := detect_lang(txt, pat.lang);
  UPDATE patients SET lang = lng WHERE id = pid;
  tx := setting('texts')->lng;
  IF jsonb_typeof(p->'referral') = 'object' THEN
    UPDATE patients SET source = coalesce(source, ch || '_ad'), source_meta = coalesce(source_meta, p->'referral'), source_asked = true WHERE id = pid;
    pat.source := ch || '_ad';
  END IF;
  SELECT count(*) INTO n FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE c.patient_id = pid AND m.direction = 'in';

  -- Button and one-word answers to our own reminders are handled by code, never by the model
  IF kind <> 'webform' AND NOT is_emergency(txt) AND ar_norm(txt) NOT IN ('stop','ايقاف','توقف','unsubscribe','الغاء الاشتراك') THEN
    quick := quick_reply(pid, conv.id, txt, p->>'button_id', lng);
  END IF;

  IF kind = 'webform' THEN
    INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('web_lead', pid, conv.id);
    INSERT INTO tasks(type, patient_id, due_at, dedupe_key, note) VALUES ('call', pid, now(), 'web-' || (p->>'msg_id'), 'نموذج الموقع') ON CONFLICT DO NOTHING;
    RETURN jsonb_build_object('action','ignore');
  ELSIF ar_norm(txt) IN ('stop','ايقاف','توقف','unsubscribe','الغاء الاشتراك') THEN
    act := 'stop';
    UPDATE patients SET opted_out_at = now() WHERE id = pid;
    INSERT INTO consent_log(patient_id, purpose, granted, channel, evidence) VALUES (pid, 'marketing', false, ch, p->>'msg_id');
  ELSIF is_emergency(txt) THEN
    act := 'emergency';
    INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('emergency', pid, conv.id);
    UPDATE conversations SET mode = 'staff' WHERE id = conv.id;
  ELSIF quick IS NOT NULL THEN
    act := 'quick';
  ELSIF (SELECT count(*) FROM messages WHERE conversation_id = conv.id AND direction = 'in' AND created_at > now() - interval '10 minutes') > 20 THEN
    INSERT INTO alerts(kind, patient_id, conversation_id) SELECT 'flood', pid, conv.id
      WHERE NOT EXISTS (SELECT 1 FROM alerts WHERE kind = 'flood' AND conversation_id = conv.id AND resolved_at IS NULL);
    RETURN jsonb_build_object('action','ignore');
  ELSIF conv.mode = 'staff' THEN
    RETURN jsonb_build_object('action','ignore');
  ELSIF (demo->>'enabled')::boolean AND n > (demo->>'message_limit')::int THEN
    IF ar_norm(txt) NOT IN ('موافق','موافقه','اوافق','i agree','agree')
       OR EXISTS (SELECT 1 FROM consent_log WHERE patient_id = pid AND purpose = 'data_storage' AND granted) THEN
      RETURN jsonb_build_object('action','ignore');
    END IF;
    act := 'consent_thanks';
    INSERT INTO consent_log(patient_id, purpose, granted, channel, evidence) VALUES (pid, 'data_storage', true, ch, p->>'msg_id');
  ELSE
    demo_last := (demo->>'enabled')::boolean AND n = (demo->>'message_limit')::int;
    IF p->>'button_id' LIKE 'src\_%' THEN
      act := 'source_thanks';
      UPDATE patients SET source = substr(p->>'button_id', 5), source_asked = true WHERE id = pid;
    ELSIF kind = 'media' THEN
      act := 'media';
      INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('media', pid, conv.id);
    ELSIF NOT (ai->>'enabled')::boolean OR coalesce(ai->>'model','') = '' THEN
      act := 'handoff';
      INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('handoff', pid, conv.id);
      UPDATE conversations SET mode = 'staff' WHERE id = conv.id;
    ELSIF pat.source IS NULL AND NOT pat.source_asked THEN
      ask := true;
      UPDATE patients SET source_asked = true WHERE id = pid;
    END IF;
  END IF;

  after := jsonb_build_object('patient_id', pid, 'conversation_id', conv.id, 'channel', ch, 'lang', lng, 'demo_last', demo_last, 'ask_source', ask,
    'escalate', CASE WHEN act = 'emergency' THEN 'حالة طارئة' ELSE quick->>'escalate' END);
  IF act <> 'agent' THEN
    reply := coalesce(quick->>'text', replace(tx->>act, '{emergency}', coalesce(setting('clinic')->>'emergency_number', '998')));
    send := jsonb_build_object('patient_id', pid, 'channel', ch, 'category', 'reply', 'text', reply, 'after', after);
    RETURN jsonb_build_object('action', act, 'send', send);
  END IF;

  RETURN after || jsonb_build_object('action', 'agent',
    'text', redact(txt, pid),
    'clinic', setting('clinic')->>'name', 'currency', setting('clinic')->>'currency',
    'now', to_char(now() AT TIME ZONE clinic_tz(), 'YYYY-MM-DD HH24:MI Day'),
    'ai', ai, 'emb', setting('embeddings'),
    'summary', coalesce(conv.summary, ''),
    'history', (SELECT coalesce(string_agg(sender || ': ' || redact(body, pid), E'\n' ORDER BY id), '') FROM
       (SELECT id, sender, body FROM messages WHERE conversation_id = conv.id AND id < mid ORDER BY id DESC LIMIT 6) h),
    'appointments', (SELECT coalesce(jsonb_agg(jsonb_build_object('appointment_id', a.id, 'service', s.name_ar, 'doctor', d.name,
         'when', to_char(a.starts_at AT TIME ZONE clinic_tz(), 'YYYY-MM-DD HH24:MI'), 'status', a.status) ORDER BY a.starts_at), '[]')
       FROM appointments a JOIN services s ON s.id = a.service_id JOIN doctors d ON d.id = a.doctor_id
       WHERE a.patient_id = pid AND a.starts_at > now() AND a.status IN ('booked','confirmed')),
    'packages', (SELECT coalesce(jsonb_agg(jsonb_build_object('service', s.name_ar, 'remaining', k.total - k.used, 'expires', k.expires_on)), '[]')
       FROM packages k JOIN services s ON s.id = k.service_id WHERE k.patient_id = pid),
    'to_summarize', (SELECT CASE WHEN count(*) >= 8 THEN jsonb_build_object('upto', max(id),
         'text', string_agg(sender || ': ' || redact(body, pid), E'\n' ORDER BY id)) END FROM
       (SELECT id, sender, body FROM messages WHERE conversation_id = conv.id AND id > conv.summary_upto AND id < mid
        ORDER BY id DESC OFFSET 6) o));
END $$;

CREATE FUNCTION kb_context(ctx jsonb, vec text) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN vec IS NULL THEN '[]'::jsonb ELSE
    (SELECT coalesce(jsonb_agg(jsonb_build_object('title', title, 'text', content)), '[]')
     FROM search_kb(vec::vector, (ctx->'emb'->>'model') || '@' || (ctx->'emb'->>'dimensions'), 3)) END $$;

-- ===== Agent tools =====
CREATE FUNCTION tool_services() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('service_id', id, 'name_ar', name_ar, 'name_en', name_en,
    'price', price, 'currency', setting('clinic')->>'currency', 'minutes', duration_min) ORDER BY id), '[]')
  FROM services WHERE active $$;

CREATE FUNCTION is_free(doc int, svc int, at timestamptz, skip int DEFAULT NULL) RETURNS boolean LANGUAGE sql STABLE AS $$
  SELECT EXISTS (
    SELECT 1 FROM doctor_services ds JOIN doctors d ON d.id = ds.doctor_id AND d.active
    JOIN services s ON s.id = ds.service_id AND s.active
    CROSS JOIN LATERAL (SELECT at AT TIME ZONE clinic_tz() AS l, tstzrange(at, at + make_interval(mins => s.duration_min + s.buffer_min)) AS r) x
    WHERE ds.doctor_id = doc AND ds.service_id = svc
      AND EXISTS (SELECT 1 FROM working_hours w WHERE w.doctor_id = doc AND w.weekday = extract(dow FROM x.l)
                  AND x.l::time >= w.starts AND (x.l + make_interval(mins => s.duration_min))::time <= w.ends)
      AND NOT EXISTS (SELECT 1 FROM time_off o WHERE (o.doctor_id = doc OR o.doctor_id IS NULL) AND o.during && x.r)
      AND NOT EXISTS (SELECT 1 FROM appointments a WHERE a.status <> 'cancelled' AND a.id IS DISTINCT FROM skip AND a.blocked && x.r
                      AND (a.doctor_id = doc OR a.room_id = d.room_id OR a.device_id = s.device_id))) $$;

-- Up to 3 real free slots: spread over one requested day, or the first slot of 3 different days
CREATE FUNCTION tool_slots(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  WITH req AS (SELECT (p->>'service_id')::int svc,
    CASE WHEN p->>'date' ~ '^\d{4}-\d\d-\d\d$' THEN (p->>'date')::date END want,
    (now() AT TIME ZONE clinic_tz())::date today),
  free AS (
    SELECT ds.doctor_id, d.name doctor, g::date AS day, g AS local, g AT TIME ZONE clinic_tz() AS at
    FROM req JOIN doctor_services ds ON ds.service_id = req.svc JOIN doctors d ON d.id = ds.doctor_id
    CROSS JOIN LATERAL generate_series(greatest(coalesce(want, today), today),
                                       greatest(coalesce(want, today), today) + CASE WHEN want IS NULL THEN 13 ELSE 0 END, interval '1 day') day
    JOIN working_hours w ON w.doctor_id = d.id AND w.weekday = extract(dow FROM day)
    CROSS JOIN LATERAL generate_series(day::date + w.starts, day::date + w.ends, interval '30 minutes') g
    WHERE g AT TIME ZONE clinic_tz() > now() + interval '1 hour' AND is_free(ds.doctor_id, req.svc, g AT TIME ZONE clinic_tz())),
  ranked AS (SELECT *, row_number() OVER (PARTITION BY day ORDER BY at) rn, count(*) OVER (PARTITION BY day) c FROM free),
  pick AS (SELECT DISTINCT ON (at) * FROM ranked, req WHERE CASE WHEN want IS NULL THEN rn = 1 ELSE rn IN (1, (c+1)/2, c) END ORDER BY at LIMIT 3)
  SELECT coalesce(jsonb_agg(jsonb_build_object('doctor_id', doctor_id, 'doctor', doctor,
    'start', to_char(local, 'YYYY-MM-DD"T"HH24:MI:SS'), 'weekday', trim(to_char(local, 'Day'))) ORDER BY at), '[]') FROM pick $$;

CREATE FUNCTION local_ts(s text) RETURNS timestamptz LANGUAGE plpgsql STABLE AS $$
BEGIN
  IF s ~ '(Z|[+-]\d\d(:?\d\d)?)$' THEN RETURN s::timestamptz; END IF;
  RETURN s::timestamp AT TIME ZONE clinic_tz();
EXCEPTION WHEN others THEN RETURN NULL; END $$;

-- The record of a booking comes from the database, never from the model's own words
CREATE FUNCTION queue_confirmation(cid int, aid int, act text) RETURNS void LANGUAGE sql AS $$
  UPDATE conversations c SET pending_media = coalesce(c.pending_media, '[]') || jsonb_build_array(jsonb_build_object('text',
    CASE WHEN p.lang = 'en' THEN (CASE WHEN act = 'cancel' THEN 'Appointment cancelled: ' ELSE 'Your appointment: ' END) || coalesce(s.name_en, s.name_ar)
         ELSE (CASE WHEN act = 'cancel' THEN 'أُلغي الموعد: ' ELSE 'تأكيد الموعد: ' END) || s.name_ar END
    || ' | ' || to_char(a.starts_at AT TIME ZONE clinic_tz(), 'YYYY-MM-DD HH24:MI') || ' | ' || d.name))
  FROM appointments a JOIN services s ON s.id = a.service_id JOIN doctors d ON d.id = a.doctor_id JOIN patients p ON p.id = a.patient_id
  WHERE a.id = aid AND c.id = cid AND c.patient_id = a.patient_id $$;

CREATE FUNCTION tool_book(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE at timestamptz := local_ts(p->>'start'); aid int; pid int := (p->>'patient_id')::int;
  svc int := (p->>'service_id')::int; doc int := (p->>'doctor_id')::int;
BEGIN
  SELECT id INTO aid FROM appointments WHERE patient_id = pid AND service_id = svc AND starts_at = at AND status <> 'cancelled';
  IF aid IS NOT NULL THEN RETURN jsonb_build_object('ok', true, 'appointment_id', aid, 'already', true); END IF;
  IF at IS NULL OR at <= now() OR NOT is_free(doc, svc, at) THEN RETURN '{"ok":false,"reason":"slot_not_available"}'; END IF;
  INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES (pid, doc, svc, at, 'bot') RETURNING id INTO aid;
  UPDATE conversations SET no_booking_reason = NULL WHERE patient_id = pid;
  PERFORM queue_confirmation((p->>'conversation_id')::int, aid, 'book');
  RETURN jsonb_build_object('ok', true, 'appointment_id', aid, 'when', to_char(at AT TIME ZONE clinic_tz(), 'YYYY-MM-DD HH24:MI'));
EXCEPTION WHEN exclusion_violation OR foreign_key_violation THEN RETURN '{"ok":false,"reason":"slot_not_available"}';
END $$;

-- patient_id always comes from the workflow, never from the model
CREATE FUNCTION tool_change(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a appointments%ROWTYPE; act text := p->>'action'; at timestamptz := local_ts(p->>'start'); doc int;
BEGIN
  SELECT * INTO a FROM appointments WHERE id = (p->>'appointment_id')::int AND patient_id = (p->>'patient_id')::int
    AND status IN ('booked','confirmed') AND starts_at > now() FOR UPDATE;
  IF NOT FOUND THEN RETURN '{"ok":false,"reason":"appointment_not_found"}'; END IF;
  IF act = 'confirm' THEN UPDATE appointments SET status = 'confirmed' WHERE id = a.id;
  ELSIF act = 'cancel' THEN
    UPDATE appointments SET status = 'cancelled', cancel_reason = 'patient' WHERE id = a.id;
    IF a.starts_at < now() + interval '24 hours' THEN INSERT INTO alerts(kind, patient_id) VALUES ('late_cancel', a.patient_id); END IF;
  ELSIF act = 'reschedule' THEN
    doc := coalesce(nullif(p->>'doctor_id','')::int, a.doctor_id);   -- the offered slot may be with another doctor
    IF at IS NULL OR at <= now() OR NOT is_free(doc, a.service_id, at, a.id) THEN RETURN '{"ok":false,"reason":"slot_not_available"}'; END IF;
    UPDATE appointments SET starts_at = at, doctor_id = doc, room_id = CASE WHEN doc = a.doctor_id THEN a.room_id END, status = 'booked' WHERE id = a.id;
  ELSE RETURN '{"ok":false,"reason":"unknown_action"}'; END IF;
  PERFORM queue_confirmation((p->>'conversation_id')::int, a.id, act);
  RETURN jsonb_build_object('ok', true, 'action', act);
EXCEPTION WHEN exclusion_violation THEN RETURN '{"ok":false,"reason":"slot_not_available"}';
END $$;

CREATE FUNCTION tool_handoff(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  UPDATE conversations SET mode = 'staff' WHERE id = (p->>'conversation_id')::int;
  INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('handoff', (p->>'patient_id')::int, (p->>'conversation_id')::int);
  RETURN '{"ok":true}';
END $$;

CREATE FUNCTION tool_outcome(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE at timestamptz := local_ts(p->>'callback_at'); pid int := (p->>'patient_id')::int;
BEGIN
  UPDATE conversations SET no_booking_reason = left(p->>'reason', 200) WHERE id = (p->>'conversation_id')::int;
  IF at > now() THEN
    INSERT INTO tasks(type, patient_id, due_at, dedupe_key, note) VALUES ('call', pid, at, format('call-%s-%s', pid, at::date), left(p->>'reason', 200))
    ON CONFLICT (dedupe_key) DO UPDATE SET due_at = excluded.due_at, note = excluded.note;
  END IF;
  RETURN jsonb_build_object('ok', true, 'call_scheduled', coalesce(at > now(), false));
END $$;

CREATE FUNCTION tool_examples(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE base text := setting('channels')->>'media_base_url'; m jsonb;
BEGIN
  SELECT jsonb_agg(jsonb_build_object('image_url', base || path, 'caption', disclaimer)) INTO m
    FROM (SELECT * FROM sendable_media WHERE service_id = (p->>'service_id')::int ORDER BY id LIMIT 2) s WHERE coalesce(base,'') <> '';
  UPDATE conversations SET pending_media = m WHERE id = (p->>'conversation_id')::int;
  RETURN jsonb_build_object('images_will_be_sent', coalesce(jsonb_array_length(m), 0));
END $$;

-- Block any amount that is not a real price in the services table
CREATE FUNCTION guard_reply(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE ctx jsonb := p->'ctx'; out text := trim(coalesce(p->>'output','')); norm text; bad boolean;
BEGIN
  norm := replace(translate(lower(out), '٠١٢٣٤٥٦٧٨٩٬', '0123456789,'), ',', '');
  SELECT EXISTS (
    SELECT 1 FROM (SELECT (regexp_matches(norm, '(\d+(?:\.\d+)?)\s*(?:درهم|دراهم|ريال|aed|sar|qar|dirham)', 'g'))[1] v
                   UNION ALL SELECT (regexp_matches(norm, '(?:aed|sar|qar)\s*(\d+(?:\.\d+)?)', 'g'))[1]) m
    WHERE NOT EXISTS (SELECT 1 FROM services WHERE price = m.v::numeric)) INTO bad;
  IF out = '' OR bad OR out LIKE 'Agent stopped%' THEN
    INSERT INTO alerts(kind, patient_id, conversation_id)
      VALUES (CASE WHEN bad THEN 'price_guard' ELSE 'ai_failure' END, (ctx->>'patient_id')::int, (ctx->>'conversation_id')::int);
    UPDATE conversations SET mode = 'staff' WHERE id = (ctx->>'conversation_id')::int;
    out := setting('texts')->(ctx->>'lang')->>'handoff';
  END IF;
  RETURN jsonb_build_object('patient_id', ctx->'patient_id', 'channel', ctx->>'channel', 'category', 'reply', 'text', left(out, 1500),
    'after', jsonb_build_object('patient_id', ctx->'patient_id', 'conversation_id', ctx->'conversation_id', 'channel', ctx->>'channel',
      'lang', ctx->>'lang', 'demo_last', ctx->'demo_last', 'ask_source', ctx->'ask_source'));
END $$;

CREATE FUNCTION save_summary(p jsonb) RETURNS void LANGUAGE sql AS $$
  UPDATE conversations SET summary = left(p->>'summary', 1500), summary_upto = (p->>'upto')::bigint
  WHERE id = (p->>'conversation_id')::int AND coalesce(p->>'summary','') <> '' $$;

-- Messages that follow a reply: approved images, source question, demo closing and owner alert
CREATE FUNCTION after_reply(a jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE out jsonb := '[]'; cid int := (a->>'conversation_id')::int; tx jsonb := setting('texts')->(a->>'lang');
  base jsonb := jsonb_build_object('patient_id', a->'patient_id', 'channel', a->>'channel', 'category', 'reply');
  m jsonb; pat patients%ROWTYPE;
BEGIN
  IF a IS NULL OR cid IS NULL THEN RETURN out; END IF;
  SELECT pending_media INTO m FROM conversations WHERE id = cid;
  IF m IS NOT NULL THEN
    SELECT out || coalesce(jsonb_agg(base || e), '[]') INTO out FROM jsonb_array_elements(m) e;
    UPDATE conversations SET pending_media = NULL WHERE id = cid;
  END IF;
  IF (a->>'ask_source')::boolean THEN
    out := out || jsonb_build_array(base || jsonb_build_object('text', tx->>'ask_source', 'buttons', jsonb_build_array(
      jsonb_build_object('id','src_instagram','title',tx->'sources'->>0), jsonb_build_object('id','src_google','title',tx->'sources'->>1),
      jsonb_build_object('id','src_friend','title',tx->'sources'->>2))));
  END IF;
  IF a->>'escalate' IS NOT NULL AND coalesce(setting('rules')->>'escalation_phone','') <> '' THEN
    SELECT * INTO pat FROM patients WHERE id = (a->>'patient_id')::int;
    out := out || jsonb_build_array(jsonb_build_object('category','staff_alert', 'channel','whatsapp', 'to_phone', setting('rules')->>'escalation_phone',
      'template', jsonb_build_object('name','staff_escalation', 'vars', jsonb_build_array(a->>'escalate', coalesce(pat.full_name,'-'), coalesce(pat.phone, a->>'channel')))));
  END IF;
  IF (a->>'demo_last')::boolean THEN
    SELECT * INTO pat FROM patients WHERE id = (a->>'patient_id')::int;
    INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('demo_lead', pat.id, cid);
    out := out || jsonb_build_array(base || jsonb_build_object('text', tx->>'demo_closing'));
    IF coalesce(setting('demo_mode')->>'owner_phone','') <> '' THEN
      out := out || jsonb_build_array(jsonb_build_object('category','staff_alert', 'channel','whatsapp',
        'to_phone', setting('demo_mode')->>'owner_phone',
        'template', jsonb_build_object('name','demo_alert', 'vars', jsonb_build_array(coalesce(pat.full_name,'-'), coalesce(pat.phone, a->>'channel')))));
    END IF;
  END IF;
  RETURN out;
END $$;

-- ===== The only way a message leaves the clinic =====
CREATE FUNCTION prepare_send(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE ch text := coalesce(p->>'channel','whatsapp'); cat text := p->>'category'; staff boolean := coalesce(p->>'sender','bot') = 'staff';
  chn jsonb := setting('channels'); pat patients%ROWTYPE; conv conversations%ROWTYPE; dest text; open boolean := false;
  tpl templates%ROWTYPE; tname text := p->'template'->>'name'; txt text := p->>'text'; body jsonb; url text; mid bigint; i int := 0; v text;
  fail jsonb := jsonb_build_object('ok', false, 'after', p->'after');
BEGIN
  IF cat IS NULL OR cat NOT IN ('reply','utility','followup','marketing','staff_alert') THEN RETURN fail || '{"reason":"bad_category"}'; END IF;
  IF cat = 'staff_alert' THEN
    dest := regexp_replace(p->>'to_phone', '\D', '', 'g'); ch := 'whatsapp';
  ELSE
    SELECT * INTO pat FROM patients WHERE id = (p->>'patient_id')::int;
    IF NOT FOUND THEN RETURN fail || '{"reason":"no_patient"}'; END IF;
    SELECT external_id INTO dest FROM identities WHERE patient_id = pat.id AND channel = ch LIMIT 1;
    IF dest IS NULL AND ch = 'whatsapp' THEN dest := regexp_replace(pat.phone, '\D', '', 'g'); END IF;
    IF dest IS NULL OR ch NOT IN ('whatsapp','instagram','messenger') THEN RETURN fail || '{"reason":"no_address"}'; END IF;
    IF cat = 'marketing' AND NOT pat.marketing_consent THEN RETURN fail || '{"reason":"no_marketing_consent"}'; END IF;
    IF cat IN ('marketing','followup') AND pat.opted_out_at IS NOT NULL THEN RETURN fail || '{"reason":"opted_out"}'; END IF;
    INSERT INTO conversations(patient_id, channel) VALUES (pat.id, ch) ON CONFLICT (patient_id, channel) DO UPDATE SET channel = excluded.channel RETURNING * INTO conv;
    open := coalesce(conv.last_inbound_at > now() - interval '24 hours', false);
  END IF;

  IF tname IS NOT NULL AND (NOT open OR txt IS NULL) THEN
    SELECT * INTO tpl FROM templates WHERE name = tname AND approved AND lang IN (coalesce(pat.lang,'ar'), 'ar') ORDER BY (lang = pat.lang) DESC NULLS LAST LIMIT 1;
    IF NOT FOUND OR ch <> 'whatsapp' THEN RETURN fail || '{"reason":"template_not_approved"}'; END IF;
    IF (cat = 'marketing' AND tpl.category <> 'marketing') OR (tpl.category = 'marketing' AND cat NOT IN ('marketing','followup'))
      THEN RETURN fail || '{"reason":"template_category_mismatch"}'; END IF;
    IF tpl.category = 'marketing' AND pat.marketing_consent IS NOT TRUE THEN RETURN fail || '{"reason":"no_marketing_consent"}'; END IF;
    txt := tpl.body;
    FOR v IN SELECT jsonb_array_elements_text(coalesce(p->'template'->'vars','[]')) LOOP i := i + 1; txt := replace(txt, '{{' || i || '}}', regexp_replace(v, '\s+', ' ', 'g')); END LOOP;
  ELSIF NOT open THEN
    IF ch = 'whatsapp' THEN RETURN fail || '{"reason":"window_closed_template_required"}'; END IF;
    IF NOT (staff AND coalesce(conv.last_inbound_at > now() - interval '7 days', false)) THEN RETURN fail || '{"reason":"window_closed"}'; END IF;
  END IF;
  IF coalesce(txt, p->>'image_url', '') = '' THEN RETURN fail || '{"reason":"empty"}'; END IF;

  IF ch = 'whatsapp' THEN
    url := (chn->>'graph_url') || '/' || (chn->>'whatsapp_phone_number_id') || '/messages';
    body := jsonb_build_object('messaging_product','whatsapp','to',dest) || CASE
      WHEN tpl.name IS NOT NULL THEN jsonb_build_object('type','template','template', jsonb_build_object('name',tpl.name,
        'language', jsonb_build_object('code', tpl.lang), 'components', jsonb_build_array(jsonb_build_object('type','body','parameters',
          (SELECT coalesce(jsonb_agg(jsonb_build_object('type','text','text', regexp_replace(x, '\s+', ' ', 'g'))), '[]') FROM jsonb_array_elements_text(coalesce(p->'template'->'vars','[]')) x)))
          || coalesce((SELECT jsonb_agg(jsonb_build_object('type','button','sub_type','quick_reply','index', (n-1)::text,
                'parameters', jsonb_build_array(jsonb_build_object('type','payload','payload',x))))
             FROM jsonb_array_elements_text(p->'template'->'payloads') WITH ORDINALITY y(x, n)), '[]')))
      WHEN p ? 'buttons' THEN jsonb_build_object('type','interactive','interactive', jsonb_build_object('type','button','body',jsonb_build_object('text',txt),
        'action', jsonb_build_object('buttons', (SELECT jsonb_agg(jsonb_build_object('type','reply','reply',b)) FROM jsonb_array_elements(p->'buttons') b))))
      WHEN p ? 'image_url' THEN jsonb_build_object('type','image','image', jsonb_build_object('link',p->>'image_url','caption',p->>'caption'))
      ELSE jsonb_build_object('type','text','text', jsonb_build_object('body',txt)) END;
  ELSE
    url := (chn->>'graph_url') || '/me/messages';
    body := jsonb_build_object('recipient', jsonb_build_object('id',dest), 'messaging_type', CASE WHEN open THEN 'RESPONSE' ELSE 'MESSAGE_TAG' END,
      'message', CASE
        WHEN p ? 'image_url' THEN jsonb_build_object('attachment', jsonb_build_object('type','image','payload', jsonb_build_object('url',p->>'image_url')))
        WHEN p ? 'buttons' THEN jsonb_build_object('text',txt,'quick_replies', (SELECT jsonb_agg(jsonb_build_object('content_type','text','title',b->>'title','payload',b->>'id')) FROM jsonb_array_elements(p->'buttons') b))
        ELSE jsonb_build_object('text',txt) END);
    IF NOT open THEN body := body || '{"tag":"HUMAN_AGENT"}'; END IF;
  END IF;

  INSERT INTO messages(conversation_id, channel, direction, sender, body, status)
    VALUES (conv.id, ch, 'out', coalesce(p->>'sender','bot'), coalesce(txt, p->>'caption'), 'queued') RETURNING id INTO mid;
  RETURN jsonb_build_object('ok', true, 'message_id', mid, 'url', url, 'body', body, 'after', p->'after');
END $$;

CREATE FUNCTION record_send(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE ok boolean := coalesce((p->>'status_code')::int BETWEEN 200 AND 299, false); cid int;
BEGIN
  UPDATE messages SET status = CASE WHEN ok THEN 'sent' ELSE 'failed' END,
    external_id = coalesce(p->'response'->'messages'->0->>'id', p->'response'->>'message_id')
    WHERE id = (p->>'message_id')::bigint RETURNING conversation_id INTO cid;
  IF ok THEN UPDATE conversations SET first_response_at = coalesce(first_response_at, now()) WHERE id = cid;
  ELSE INSERT INTO alerts(kind, patient_id, conversation_id) SELECT 'send_failed', patient_id, id FROM conversations WHERE id = cid;
       IF cid IS NULL THEN INSERT INTO alerts(kind) VALUES ('send_failed'); END IF;
  END IF;
  RETURN jsonb_build_object('ok', ok, 'after', p->'after');
END $$;
