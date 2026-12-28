-- Phase 5: actions requested by the dashboard. Rules are checked here, not in the browser.
ALTER TABLE messages ADD COLUMN user_id int REFERENCES users;   -- which staff member sent it
CREATE TABLE staff_requests(request_id text PRIMARY KEY, user_id int NOT NULL REFERENCES users, action text NOT NULL, at timestamptz NOT NULL DEFAULT now());
ALTER TABLE staff_requests ENABLE ROW LEVEL SECURITY;
CREATE POLICY n8n_user ON staff_requests TO n8n_user USING (true) WITH CHECK (true);
CREATE POLICY app_manager ON staff_requests TO app_manager, app_admin USING (app_ok());
GRANT SELECT, INSERT ON staff_requests TO n8n_user;
GRANT SELECT ON staff_requests TO app_manager, app_admin;
UPDATE settings SET value = value || '{"offer_gap_days":14}' WHERE key = 'rules';

INSERT INTO templates(name, lang, category, body) VALUES
 ('appointment_changed','ar','utility','تم تحديد موعدك يوم {{1}} الساعة {{2}} مع {{3}}. إن لم يناسبك راسلنا.'),
 ('appointment_changed','en','utility','Your appointment is now on {{1}} at {{2}} with {{3}}. Message us if it does not suit you.'),
 ('appointment_cancelled','ar','utility','نعتذر، أُلغي موعدك يوم {{1}} الساعة {{2}} مع {{3}}. راسلنا لترتيب موعد آخر.'),
 ('appointment_cancelled','en','utility','Sorry, your appointment on {{1}} at {{2}} with {{3}} was cancelled. Message us to rebook.'),
 ('doctor_delay','ar','utility','نعتذر، الطبيب متأخر نحو {{1}} دقيقة عن موعدك الساعة {{2}}. شكراً لصبرك.'),
 ('doctor_delay','en','utility','Sorry, the doctor is running about {{1}} minutes late for your {{2}} appointment. Thank you for waiting.'),
 ('staff_followup','ar','utility','لدينا رد على استفسارك. راسلنا هنا لنكمل.'),
 ('staff_followup','en','utility','We have an answer to your question. Reply here to continue.')
ON CONFLICT DO NOTHING;

-- The assistant must not speak over a staff member who took the conversation while it was thinking
ALTER FUNCTION guard_reply(jsonb) RENAME TO guard_reply_core;
CREATE FUNCTION guard_reply(p jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT guard_reply_core(p) || '{"ai":true}' $$;
ALTER FUNCTION prepare_send(jsonb) RENAME TO prepare_send_core;
CREATE FUNCTION prepare_send(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb;
BEGIN
  IF p->>'ai' = 'true' AND EXISTS (SELECT 1 FROM conversations WHERE patient_id = (p->>'patient_id')::int AND channel = p->>'channel' AND assigned_to IS NOT NULL)
    THEN RETURN jsonb_build_object('ok', false, 'reason', 'staff_took_over', 'after', p->'after'); END IF;
  r := prepare_send_core(p);
  IF (r->>'ok')::boolean AND p->>'user_id' IS NOT NULL THEN UPDATE messages SET user_id = (p->>'user_id')::int WHERE id = (r->>'message_id')::bigint; END IF;
  RETURN r;
END $$;

CREATE FUNCTION pick_channel(pid int) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN phone IS NOT NULL THEN 'whatsapp' ELSE
    (SELECT channel FROM conversations WHERE patient_id = pid AND channel <> 'web' ORDER BY last_inbound_at DESC NULLS LAST LIMIT 1) END
  FROM patients WHERE id = pid $$;

CREATE FUNCTION fail(st int, why text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS
  $$ SELECT jsonb_build_object('ok', false, 'status', st, 'reason', why) $$;

-- One notification about one appointment (changed, cancelled or doctor late)
CREATE FUNCTION appt_notice(a appointments, tname text, uid int, mins int DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE lng text; ch text := pick_channel(a.patient_id); tz text := clinic_tz(); vars jsonb; doc text; send jsonb; tm text := to_char(a.starts_at AT TIME ZONE tz, 'HH24:MI');
BEGIN
  SELECT coalesce(lang, 'ar') INTO lng FROM patients WHERE id = a.patient_id;
  SELECT name INTO doc FROM doctors WHERE id = a.doctor_id;
  vars := CASE WHEN tname = 'doctor_delay' THEN jsonb_build_array(mins::text, tm)
               ELSE jsonb_build_array(to_char(a.starts_at AT TIME ZONE tz, 'YYYY-MM-DD'), tm, doc) END;
  send := jsonb_build_object('patient_id', a.patient_id, 'channel', coalesce(ch, 'whatsapp'), 'category', 'utility', 'sender', 'staff', 'user_id', uid,
    'text', render(tname, lng, vars), 'template', jsonb_build_object('name', tname, 'vars', vars),
    'after', jsonb_build_object('kind', 'notice', 'patient_id', a.patient_id, 'appointment_id', a.id));
  IF tname = 'appointment_changed' THEN
    send := jsonb_set(send || jsonb_build_object('buttons', jsonb_build_array(
        jsonb_build_object('id', 'ap_confirm_' || a.id, 'title', CASE WHEN lng = 'en' THEN 'Confirm' ELSE 'تأكيد' END),
        jsonb_build_object('id', 'ap_cancel_' || a.id, 'title', CASE WHEN lng = 'en' THEN 'Cancel' ELSE 'إلغاء' END))),
      '{template,payloads}', jsonb_build_array('ap_confirm_' || a.id, 'ap_cancel_' || a.id));
  END IF;
  RETURN send;
END $$;

CREATE FUNCTION staff_action(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE uid int := (p->>'user_id')::int; urole text; act text := p->>'action'; boss boolean; own int; c conversations%ROWTYPE; a appointments%ROWTYPE;
  o offers%ROWTYPE; txt text := nullif(trim(p->>'text'), ''); tname text := nullif(p->>'template', ''); doc int; mins int; sends jsonb := '[]'; ids int[]; n int;
  today date := (now() AT TIME ZONE clinic_tz())::date;
BEGIN
  SELECT role INTO urole FROM users WHERE id = uid AND active;
  IF urole IS NULL THEN RETURN fail(403, 'unknown_user'); END IF;
  IF coalesce(length(p->>'request_id'), 0) < 8 THEN RETURN fail(400, 'request_id_required'); END IF;
  -- same request_id twice (double click, replay) does nothing
  INSERT INTO staff_requests(request_id, user_id, action) VALUES (p->>'request_id', uid, coalesce(act, '?')) ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RETURN fail(409, 'duplicate_request'); END IF;
  boss := urole IN ('manager','admin');
  SELECT id INTO own FROM doctors WHERE user_id = uid;

  IF act IN ('take','release','close','send_message') THEN
    IF urole = 'doctor' THEN RETURN fail(403, 'not_allowed'); END IF;
    SELECT * INTO c FROM conversations WHERE id = (p->>'conversation_id')::int FOR UPDATE;
    IF NOT FOUND THEN RETURN fail(404, 'conversation_not_found'); END IF;
    IF c.assigned_to <> uid AND NOT boss THEN RETURN fail(409, 'assigned_to_other'); END IF;
    IF act = 'send_message' THEN
      IF txt IS NULL AND tname IS NULL THEN RETURN fail(400, 'empty'); END IF;
      IF length(txt) > 1500 THEN RETURN fail(400, 'too_long'); END IF;
      sends := jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('patient_id', c.patient_id,
        'channel', CASE WHEN c.channel = 'web' THEN 'whatsapp' ELSE c.channel END, 'category', 'reply', 'sender', 'staff', 'user_id', uid, 'text', txt,
        'template', CASE WHEN tname IS NOT NULL THEN jsonb_build_object('name', tname, 'vars', coalesce(p->'vars', '[]')) END,
        'after', jsonb_build_object('kind', 'staff_message', 'patient_id', c.patient_id))));
    END IF;
    UPDATE conversations SET mode = CASE act WHEN 'release' THEN 'bot' WHEN 'close' THEN 'closed' ELSE 'staff' END,
      assigned_to = CASE WHEN act IN ('take','send_message') THEN uid END WHERE id = c.id;
    UPDATE alerts SET resolved_at = now() WHERE conversation_id = c.id AND resolved_at IS NULL
      AND (act IN ('release','close') OR kind IN ('handoff','unanswered','media'));
    RETURN jsonb_build_object('ok', true, 'sends', sends);

  ELSIF act = 'notify_appointment' THEN
    SELECT * INTO a FROM appointments WHERE id = (p->>'appointment_id')::int;
    IF NOT FOUND THEN RETURN fail(404, 'appointment_not_found'); END IF;
    IF urole = 'doctor' AND a.doctor_id IS DISTINCT FROM own THEN RETURN fail(403, 'not_allowed'); END IF;
    IF a.starts_at <= now() THEN RETURN fail(400, 'appointment_in_past'); END IF;
    RETURN jsonb_build_object('ok', true, 'sends', jsonb_build_array(
      appt_notice(a, CASE WHEN a.status = 'cancelled' THEN 'appointment_cancelled' ELSE 'appointment_changed' END, uid)));

  ELSIF act = 'doctor_delay' THEN
    doc := (p->>'doctor_id')::int; mins := (p->>'minutes')::int;
    IF urole = 'doctor' AND doc IS DISTINCT FROM own THEN RETURN fail(403, 'not_allowed'); END IF;
    IF mins IS NULL OR mins NOT BETWEEN 5 AND 240 THEN RETURN fail(400, 'minutes_5_to_240'); END IF;
    FOR a IN SELECT * FROM appointments WHERE doctor_id = doc AND status IN ('booked','confirmed')
        AND starts_at BETWEEN now() - interval '30 minutes' AND now() + interval '4 hours' ORDER BY starts_at LOOP
      sends := sends || jsonb_build_array(appt_notice(a, 'doctor_delay', uid, mins));
    END LOOP;
    RETURN jsonb_build_object('ok', true, 'sends', sends);

  ELSIF act = 'send_offer' THEN
    IF NOT boss THEN RETURN fail(403, 'not_allowed'); END IF;
    SELECT * INTO o FROM offers WHERE id = (p->>'offer_id')::int AND approved_by IS NOT NULL AND ends >= today;
    IF NOT FOUND THEN RETURN fail(400, 'offer_not_approved_or_expired'); END IF;
    SELECT coalesce(array_agg(x.id), '{}') INTO ids FROM patients x WHERE x.marketing_consent AND x.opted_out_at IS NULL AND x.phone IS NOT NULL
      AND (o.segment->'status' IS NULL OR x.status IN (SELECT jsonb_array_elements_text(o.segment->'status')))
      AND (o.segment->>'service_id' IS NULL OR EXISTS (SELECT 1 FROM appointments z WHERE z.patient_id = x.id AND z.service_id = (o.segment->>'service_id')::int))
      AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.patient_id = x.id AND t.type IN ('offer','reactivation') AND t.status IN ('pending','sending','done')
                      AND t.due_at > now() - make_interval(days => (setting('rules')->>'offer_gap_days')::int));
    IF coalesce((p->>'dry_run')::boolean, false) THEN RETURN jsonb_build_object('ok', true, 'eligible', cardinality(ids)); END IF;
    INSERT INTO tasks(dedupe_key, type, patient_id, due_at, payload)
      SELECT format('offer-%s-%s', o.id, i), 'offer', i, now(), jsonb_build_object('offer_id', o.id) FROM unnest(ids) i ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN jsonb_build_object('ok', true, 'queued', n);
  END IF;
  RETURN fail(400, 'unknown_action');
END $$;

-- What really happened to the sends. A patient who could not be notified becomes a phone task.
CREATE FUNCTION staff_result(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE x jsonb; sent int := 0; failed jsonb := '[]'; why text; pid int; aid int;
BEGIN
  FOR x IN SELECT jsonb_array_elements(p->'results') LOOP
    IF (x->>'ok')::boolean THEN sent := sent + 1; CONTINUE; END IF;
    why := coalesce(x->>'reason', 'channel_error'); pid := (x->'after'->>'patient_id')::int; aid := (x->'after'->>'appointment_id')::int;
    failed := failed || jsonb_build_object('patient_id', pid, 'reason', why);
    IF x->'after'->>'kind' = 'notice' THEN
      PERFORM add_task(format('sfb-%s-%s', aid, extract(epoch FROM clock_timestamp())::bigint), 'call', pid, now(), aid, '{}', 'تعذر إشعار المريض: ' || why);
    END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', failed = '[]', 'sent', sent, 'failed', failed, 'reason', failed->0->>'reason');
END $$;
