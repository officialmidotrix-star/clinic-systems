-- Phase 4: every timed decision lives here. The workflow only calls tick -> claim -> send -> complete.
ALTER TABLE appointments ADD COLUMN created_at timestamptz NOT NULL DEFAULT now(), ADD COLUMN package_id int REFERENCES packages;
ALTER TABLE tasks ADD COLUMN claimed_at timestamptz;
ALTER TABLE tasks DROP CONSTRAINT tasks_type;
ALTER TABLE tasks ADD CONSTRAINT tasks_type CHECK (type IN ('reminder_24h','reminder_2h','follow_up','call','no_show','review_request',
  'satisfaction','aftercare','recall','plan','package_expiry','waitlist','reactivation','offer','escalation','report'));

UPDATE settings SET value = value || '{"auto_no_show":false,"risk_threshold":2,"marketing_daily_cap":50,"review_after_days":2,"send_from":"09:00",
  "send_to":"21:00","report_hour":9,"reactivation_max":2,"reactivation_gap_days":60,"package_idle_days":35,"expiry_notice_days":14,"waitlist_gap_hours":3,"escalation_phone":""}'
  WHERE key = 'rules';
UPDATE settings SET value = value || '{"purge_after_hours":72}' WHERE key = 'demo_mode';   -- acts only while demo mode is on

-- Meta rule: a template body may not start or end with a variable
INSERT INTO templates(name, lang, category, body) VALUES
 ('reminder_24h','ar','utility','تذكير بموعدك يوم {{1}} الساعة {{2}}. يمكنك التأكيد أو التأجيل أو الإلغاء.'),
 ('reminder_24h','en','utility','Reminder of your appointment on {{1}} at {{2}}. You can confirm, reschedule or cancel.'),
 ('reminder_2h','ar','utility','موعدك اليوم الساعة {{1}}، ننتظرك.'), ('reminder_2h','en','utility','Your appointment is today at {{1}}, see you soon.'),
 ('no_show','ar','utility','افتقدناك في موعدك. هل نرتب لك موعداً جديداً؟'), ('no_show','en','utility','We missed you at your appointment. Shall we arrange a new one?'),
 ('review_request','ar','utility','شكراً لزيارتك يوم {{1}}. يسعدنا تقييمك عبر الرابط {{2}} ودمت بصحة.'),
 ('review_request','en','utility','Thank you for your visit on {{1}}. You can review us at {{2}} and stay well.'),
 ('satisfaction','ar','utility','كيف كانت زيارتك يوم {{1}}؟ أرسل رقماً من 1 إلى 5 (5 ممتازة).'),
 ('satisfaction','en','utility','How was your visit on {{1}}? Reply with a number from 1 to 5 (5 is great).'),
 ('aftercare','ar','utility','تعليمات بعد جلستك ({{1}}): {{2}} لأي استفسار راسلنا هنا.'),
 ('aftercare','en','utility','Care instructions after your session ({{1}}): {{2}} Message us with any question.'),
 ('follow_up','ar','marketing','أهلاً، هل تحب أن نقترح عليك موعداً يناسبك؟ للإيقاف أرسل STOP'),
 ('follow_up','en','marketing','Hello, would you like us to suggest a time that suits you? Reply STOP to opt out'),
 ('recall','ar','utility','حان موعد المتابعة لخدمة {{1}}. هل نحجز لك موعداً؟'), ('recall','en','utility','Your follow-up for {{1}} is due. Shall we book you in?'),
 ('plan_next','ar','utility','المرحلة التالية من خطة علاجك ({{1}}) أصبحت مستحقة. هل نحجز لك موعداً؟'),
 ('plan_next','en','utility','The next step of your treatment plan ({{1}}) is due. Shall we book you in?'),
 ('package_expiry','ar','utility','باقتك ({{1}}) بقي فيها {{2}} من الجلسات وتنتهي يوم {{3}}. هل نحجز لك؟'),
 ('package_expiry','en','utility','Your package ({{1}}) has {{2}} sessions left and ends on {{3}}. Shall we book?'),
 ('waitlist_slot','ar','utility','توفر موعد يوم {{1}} الساعة {{2}} لخدمة {{3}}. هل تريده؟'),
 ('waitlist_slot','en','utility','A time opened on {{1}} at {{2}} for {{3}}. Would you like it?'),
 ('reactivation','ar','marketing','اشتقنا لك. هل نحجز لك موعد فحص؟ للإيقاف أرسل STOP'),
 ('reactivation','en','marketing','We miss you. Shall we book you a check-up? Reply STOP to opt out'),
 ('offer','ar','marketing','عرض من العيادة: {{1}}. {{2}} للإيقاف أرسل STOP'),
 ('offer','en','marketing','An offer from the clinic: {{1}}. {{2}} Reply STOP to opt out'),
 ('staff_escalation','ar','utility','تنبيه للعيادة: {{1}} | {{2}} | {{3}} راجع اللوحة.'),
 ('daily_report','ar','utility','تقرير أمس للعيادة: {{1}} التفاصيل في اللوحة.')
ON CONFLICT DO NOTHING;

-- Attendance counters follow the status, whoever changes it
CREATE FUNCTION on_appt_status() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
  IF NEW.status = 'no_show' THEN UPDATE patients SET no_show_count = no_show_count + 1 WHERE id = NEW.patient_id;
  ELSIF OLD.status = 'no_show' THEN UPDATE patients SET no_show_count = greatest(no_show_count - 1, 0) WHERE id = NEW.patient_id;
  END IF;
  IF NEW.status = 'attended' THEN
    UPDATE patients SET status = CASE WHEN status IN ('lead','dormant') THEN 'active' ELSE status END,
      first_visit = coalesce(first_visit, NEW.starts_at::date), last_visit = greatest(last_visit, NEW.starts_at::date) WHERE id = NEW.patient_id;
    UPDATE packages SET used = used + 1 WHERE id = (SELECT id FROM packages WHERE patient_id = NEW.patient_id AND service_id = NEW.service_id
      AND used < total ORDER BY expires_on NULLS LAST LIMIT 1) RETURNING id INTO NEW.package_id;
  ELSIF OLD.status = 'attended' AND OLD.package_id IS NOT NULL THEN
    UPDATE packages SET used = used - 1 WHERE id = OLD.package_id AND used > 0;
    NEW.package_id := NULL;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER appt_status BEFORE UPDATE OF status ON appointments FOR EACH ROW EXECUTE FUNCTION on_appt_status();

CREATE FUNCTION render(tname text, lng text, vars jsonb) RETURNS text LANGUAGE plpgsql STABLE AS $$
DECLARE b text; v text; i int := 0;
BEGIN
  SELECT body INTO b FROM templates WHERE name = tname AND lang IN (lng, 'ar') ORDER BY (lang = lng) DESC LIMIT 1;
  FOR v IN SELECT jsonb_array_elements_text(coalesce(vars, '[]')) LOOP i := i + 1; b := replace(b, '{{' || i || '}}', regexp_replace(v, '\s+', ' ', 'g')); END LOOP;
  RETURN b;
END $$;

CREATE FUNCTION add_task(k text, typ text, pid int, due timestamptz, aid int DEFAULT NULL, pl jsonb DEFAULT '{}', nt text DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO tasks(dedupe_key, type, patient_id, due_at, appointment_id, payload, note) VALUES (k, typ, pid, due, aid, pl, nt) ON CONFLICT (dedupe_key) DO NOTHING;
  RETURN FOUND;
END $$;

CREATE FUNCTION has_future_appt(pid int, at timestamptz, svc int DEFAULT NULL) RETURNS boolean LANGUAGE sql STABLE AS
  $$ SELECT EXISTS (SELECT 1 FROM appointments WHERE patient_id = pid AND starts_at > at AND status <> 'cancelled' AND (svc IS NULL OR service_id = svc)) $$;

CREATE FUNCTION lost_estimate(d1 date, d2 date) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('leads', count(*), 'estimate', round(count(*) * coalesce((SELECT avg(price) FROM services WHERE active), 0)))
  FROM patients p WHERE p.status = 'lead'
    AND EXISTS (SELECT 1 FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE c.patient_id = p.id AND m.direction = 'in'
                AND (m.created_at AT TIME ZONE clinic_tz())::date BETWEEN d1 AND d2)
    AND NOT EXISTS (SELECT 1 FROM appointments a WHERE a.patient_id = p.id AND a.status <> 'cancelled') $$;

CREATE FUNCTION daily_report(d date) RETURNS text LANGUAGE sql STABLE AS $$
  WITH inb AS (SELECT conversation_id, created_at AT TIME ZONE clinic_tz() AS l FROM messages WHERE direction = 'in' AND conversation_id IS NOT NULL)
  SELECT format('%s استفسارات جديدة %s، رسائل خارج الدوام %s، حجوزات البوت %s، غياب %s، تنبيهات مفتوحة %s، لم يحجزوا %s (قيمة تقديرية %s).', d,
    (SELECT count(*) FROM (SELECT conversation_id FROM inb GROUP BY 1 HAVING min(l)::date = d) x),
    (SELECT count(*) FROM inb i WHERE i.l::date = d AND NOT EXISTS (SELECT 1 FROM working_hours w WHERE w.weekday = extract(dow FROM i.l) AND i.l::time BETWEEN w.starts AND w.ends)),
    (SELECT count(*) FROM appointments WHERE source = 'bot' AND (created_at AT TIME ZONE clinic_tz())::date = d),
    (SELECT count(*) FROM appointments WHERE status = 'no_show' AND (starts_at AT TIME ZONE clinic_tz())::date = d),
    (SELECT count(*) FROM alerts WHERE resolved_at IS NULL),
    lost_estimate(d, d)->>'leads', lost_estimate(d, d)->>'estimate') $$;

-- Demo only: forget testers who did not consent. Never touches anyone with clinic history.
CREATE FUNCTION demo_purge(p_now timestamptz) RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d jsonb := setting('demo_mode'); h int := (d->>'purge_after_hours')::int; ids int[]; cut timestamptz;
BEGIN
  IF (d->>'enabled')::boolean IS NOT TRUE OR h IS NULL THEN RETURN 0; END IF;
  cut := p_now - make_interval(hours => h);
  SELECT array_agg(p.id) INTO ids FROM patients p WHERE p.first_visit IS NULL
    AND EXISTS (SELECT 1 FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE c.patient_id = p.id AND m.direction = 'in' AND m.external_id NOT LIKE 'seed-%')
    AND NOT EXISTS (SELECT 1 FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE c.patient_id = p.id AND m.created_at > cut)
    AND NOT EXISTS (SELECT 1 FROM consent_log l WHERE l.patient_id = p.id AND l.purpose = 'data_storage' AND l.granted)
    AND NOT EXISTS (SELECT 1 FROM appointments a WHERE a.patient_id = p.id AND (a.source <> 'bot' OR a.status = 'attended'))
    AND NOT EXISTS (SELECT 1 FROM packages k WHERE k.patient_id = p.id) AND NOT EXISTS (SELECT 1 FROM treatment_plans t WHERE t.patient_id = p.id);
  IF ids IS NULL THEN RETURN 0; END IF;
  DELETE FROM messages WHERE conversation_id IN (SELECT id FROM conversations WHERE patient_id = ANY(ids));
  DELETE FROM messages WHERE conversation_id IS NULL AND created_at < cut;
  DELETE FROM reviews WHERE patient_id = ANY(ids);
  DELETE FROM identities WHERE patient_id = ANY(ids);
  UPDATE conversations SET summary = NULL, pending_media = NULL, mode = 'closed' WHERE patient_id = ANY(ids);
  UPDATE appointments SET status = 'cancelled', notes = NULL WHERE patient_id = ANY(ids) AND status IN ('booked','confirmed');
  UPDATE tasks SET status = 'cancelled', payload = NULL, note = NULL WHERE patient_id = ANY(ids);
  UPDATE patients SET full_name = NULL, phone = NULL, source_meta = NULL, notes = NULL WHERE id = ANY(ids);
  RETURN array_length(ids, 1);
END $$;
REVOKE ALL ON FUNCTION demo_purge(timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION demo_purge(timestamptz) TO n8n_user;

-- ===== 1) create what is due and update states (safe to run any number of times) =====
CREATE FUNCTION scheduler_tick(p_now timestamptz DEFAULT now()) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r jsonb := setting('rules'); tz text := clinic_tz(); loc timestamp := p_now AT TIME ZONE clinic_tz();
  today date := (p_now AT TIME ZONE clinic_tz())::date; c record; e int; step int; demo jsonb := setting('demo_mode');
BEGIN
  IF NOT pg_try_advisory_xact_lock(hashtext('scheduler')) THEN RETURN; END IF;
  -- an interrupted send is never repeated (no double messages); staff are told
  WITH x AS (UPDATE tasks SET status = 'failed', outcome = 'interrupted' WHERE status = 'sending' AND claimed_at < p_now - interval '15 minutes' RETURNING patient_id)
  INSERT INTO alerts(kind, patient_id) SELECT 'send_failed', patient_id FROM x;

  UPDATE appointments SET status = 'attended' WHERE status IN ('booked','confirmed') AND arrived_at IS NOT NULL AND upper(blocked) < p_now;
  IF (r->>'auto_no_show')::boolean THEN
    UPDATE appointments SET status = 'no_show' WHERE status IN ('booked','confirmed') AND arrived_at IS NULL
      AND starts_at < p_now - make_interval(mins => (r->>'no_show_grace_min')::int) AND starts_at > p_now - interval '24 hours';
  END IF;
  UPDATE patients p SET status = 'dormant' WHERE status IN ('active','in_follow_up') AND last_visit < today - (r->>'dormant_days')::int
    AND NOT has_future_appt(p.id, p_now);
  UPDATE patients p SET status = 'in_follow_up' WHERE status = 'active' AND EXISTS (SELECT 1 FROM treatment_plans t JOIN plan_steps s ON s.plan_id = t.id
    WHERE t.patient_id = p.id AND t.status = 'open' AND s.done_at IS NULL);

  -- reminders: the key holds the start time, so a rescheduled appointment gets new ones
  PERFORM add_task(format('rem24-%s-%s', id, extract(epoch FROM starts_at)::bigint), 'reminder_24h', patient_id, p_now, id)
    FROM appointments WHERE status IN ('booked','confirmed') AND starts_at BETWEEN p_now + interval '4 hours' AND p_now + interval '24 hours'
    AND created_at < p_now - interval '3 hours';
  PERFORM add_task(format('rem2-%s-%s', id, extract(epoch FROM starts_at)::bigint), 'reminder_2h', patient_id, p_now, id)
    FROM appointments WHERE status IN ('booked','confirmed') AND starts_at BETWEEN p_now + interval '30 minutes' AND p_now + interval '2 hours'
    AND created_at < p_now - interval '1 hour';
  PERFORM add_task('risk-' || a.id, 'call', a.patient_id, p_now, a.id, '{}', 'خطر غياب: أكّد الموعد هاتفياً')
    FROM appointments a JOIN patients p ON p.id = a.patient_id WHERE a.status = 'booked'
    AND a.starts_at BETWEEN p_now AND p_now + interval '24 hours' AND p.no_show_count >= (r->>'risk_threshold')::int;

  -- after the appointment. Only recent events, so a first run on imported data does not blast old patients
  PERFORM add_task('noshow-' || id, 'no_show', patient_id, ((starts_at AT TIME ZONE tz)::date + 1 + time '10:00') AT TIME ZONE tz, id)
    FROM appointments WHERE status = 'no_show' AND starts_at > p_now - interval '48 hours';
  PERFORM add_task('care-' || a.id, 'aftercare', a.patient_id, p_now, a.id) FROM appointments a WHERE a.status = 'attended'
    AND upper(a.blocked) BETWEEN p_now - interval '24 hours' AND p_now
    AND EXISTS (SELECT 1 FROM kb_docs d WHERE d.service_id = a.service_id AND d.kind = 'aftercare' AND d.approved);
  PERFORM add_task('review-' || id, 'review_request', patient_id, p_now, id), add_task('sat-' || id, 'satisfaction', patient_id, p_now, id)
    FROM appointments WHERE status = 'attended' AND starts_at BETWEEN p_now - make_interval(days => (r->>'review_after_days')::int + 3)
                                                              AND p_now - make_interval(days => (r->>'review_after_days')::int);

  -- leads who did not book: 1st inside the 24h window (free text), 2nd and 3rd need a consented template, then stop
  FOR c IN SELECT k.id cid, k.patient_id pid, k.channel, k.last_inbound_at li FROM conversations k JOIN patients p ON p.id = k.patient_id
    WHERE p.status = 'lead' AND p.opted_out_at IS NULL AND k.mode = 'bot' AND k.channel <> 'web' AND k.last_inbound_at > p_now - interval '10 days'
      AND NOT has_future_appt(p.id, k.last_inbound_at)
      AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.patient_id = p.id AND t.type = 'call' AND t.status = 'pending')
  LOOP
    e := extract(epoch FROM c.li)::bigint;
    step := CASE WHEN p_now BETWEEN c.li + interval '20 hours' AND c.li + interval '23 hours 50 minutes' THEN 1
                 WHEN p_now - c.li - make_interval(days => (setting('follow_up')->'after_days'->>1)::int) BETWEEN interval '0' AND interval '2 days' THEN 2
                 WHEN p_now - c.li - make_interval(days => (setting('follow_up')->'after_days'->>2)::int) BETWEEN interval '0' AND interval '2 days' THEN 3 END;
    IF step IS NOT NULL THEN
      PERFORM add_task(format('fu-%s-%s-%s', c.cid, e, step), 'follow_up', c.pid, p_now, NULL, jsonb_build_object('channel', c.channel, 'li', c.li));
    END IF;
  END LOOP;

  -- treatment plans, periodic recalls, packages
  PERFORM add_task(format('plan-%s-%s', t.id, s.seq), 'plan', t.patient_id, p_now, NULL, jsonb_build_object('service_id', s.service_id))
    FROM treatment_plans t JOIN plan_steps s ON s.plan_id = t.id WHERE t.status = 'open' AND s.done_at IS NULL
    AND s.due_on BETWEEN today - 30 AND today AND NOT has_future_appt(t.patient_id, p_now, s.service_id);
  PERFORM add_task(format('plancall-%s-%s', t.id, s.seq), 'call', t.patient_id, p_now, NULL, '{}', 'خطة علاج متوقفة')
    FROM treatment_plans t JOIN plan_steps s ON s.plan_id = t.id WHERE t.status = 'open' AND s.done_at IS NULL
    AND s.due_on < today - 14 AND NOT has_future_appt(t.patient_id, p_now, s.service_id);
  PERFORM add_task('recall-' || a.id, 'recall', a.patient_id, p_now, a.id) FROM appointments a JOIN services s ON s.id = a.service_id
    WHERE a.status = 'attended' AND s.recall_months IS NOT NULL
    AND a.starts_at + make_interval(months => s.recall_months) BETWEEN p_now - interval '14 days' AND p_now
    AND NOT has_future_appt(a.patient_id, a.starts_at, a.service_id);
  PERFORM add_task(format('pkg-%s-%s', id, expires_on), 'package_expiry', patient_id, p_now, NULL, jsonb_build_object('package_id', id))
    FROM packages WHERE used < total AND expires_on BETWEEN today AND today + (r->>'expiry_notice_days')::int;
  PERFORM add_task(format('idle-%s-%s', k.id, to_char(loc, 'YYYY-MM')), 'recall', k.patient_id, p_now, NULL, jsonb_build_object('service_id', k.service_id))
    FROM packages k WHERE k.used > 0 AND k.used < k.total AND (k.expires_on IS NULL OR k.expires_on > today + (r->>'expiry_notice_days')::int)
    AND (SELECT max(starts_at) FROM appointments a WHERE a.patient_id = k.patient_id AND a.service_id = k.service_id AND a.status = 'attended')
        < p_now - make_interval(days => (r->>'package_idle_days')::int)
    AND NOT has_future_appt(k.patient_id, p_now, k.service_id);

  -- dormant patients: consent, capped count, spaced
  PERFORM add_task(format('react-%s-%s', p.id, to_char(loc, 'YYYY-MM')), 'reactivation', p.id, p_now) FROM patients p
    WHERE p.status = 'dormant' AND p.marketing_consent AND p.opted_out_at IS NULL AND p.phone IS NOT NULL
    AND (SELECT count(*) FROM tasks t WHERE t.patient_id = p.id AND t.type = 'reactivation' AND t.status IN ('pending','sending','done')) < (r->>'reactivation_max')::int
    AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.patient_id = p.id AND t.type = 'reactivation' AND t.due_at > p_now - make_interval(days => (r->>'reactivation_gap_days')::int));

  -- A slot freed BY A PATIENT is offered to one waiting patient at a time (one hour each).
  -- Clinic-side cancellations are not offered: the doctor may be away.
  FOR c IN SELECT id, doctor_id, service_id, starts_at FROM appointments WHERE status = 'cancelled' AND cancel_reason = 'patient'
      AND starts_at > p_now + interval '2 hours' ORDER BY starts_at LOOP
    IF is_free(c.doctor_id, c.service_id, c.starts_at) AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.type = 'waitlist'
         AND t.payload->>'slot' = c.id::text AND (t.status IN ('pending','sending') OR t.due_at > p_now - interval '1 hour')) THEN
      PERFORM add_task(format('wl-%s-%s', w.id, c.id), 'waitlist', w.patient_id, p_now, NULL, jsonb_build_object('waitlist_id', w.id,
          'service_id', c.service_id, 'doctor_id', c.doctor_id, 'start', c.starts_at, 'slot', c.id))
        FROM waitlist w WHERE w.status = 'waiting' AND w.service_id = c.service_id AND (w.doctor_id IS NULL OR w.doctor_id = c.doctor_id)
          AND w.wanted @> c.starts_at AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.dedupe_key = format('wl-%s-%s', w.id, c.id))
          -- many slots freed at once must not flood one patient
          AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.type = 'waitlist' AND t.patient_id = w.patient_id
                          AND (t.status IN ('pending','sending') OR t.due_at > p_now - make_interval(hours => (r->>'waitlist_gap_hours')::int)))
          -- nothing to offer someone who already holds an earlier appointment for this service
          AND NOT EXISTS (SELECT 1 FROM appointments x WHERE x.patient_id = w.patient_id AND x.service_id = c.service_id
                          AND x.status IN ('booked','confirmed') AND x.starts_at > p_now AND x.starts_at <= c.starts_at)
        ORDER BY w.id LIMIT 1;
    END IF;
  END LOOP;

  -- nobody answered (staff did not reply, or processing failed after the message was stored)
  FOR c IN SELECT k.id cid, k.patient_id pid, m.id mid FROM conversations k
    JOIN LATERAL (SELECT id, created_at FROM messages WHERE conversation_id = k.id AND direction = 'in' ORDER BY id DESC LIMIT 1) m ON true
    WHERE k.mode IN ('bot','staff') AND k.channel <> 'web'
      AND m.created_at BETWEEN p_now - interval '24 hours' AND p_now - make_interval(mins => (r->>'handoff_timeout_min')::int)
      AND NOT EXISTS (SELECT 1 FROM messages o WHERE o.conversation_id = k.id AND o.id > m.id
                      AND (o.direction = 'note' OR (o.direction = 'out' AND o.status <> 'failed')))
      AND NOT ((demo->>'enabled')::boolean AND (SELECT count(*) FROM messages x WHERE x.conversation_id = k.id AND x.direction = 'in') > (demo->>'message_limit')::int)
  LOOP
    IF add_task('unans-' || c.mid, 'escalation', c.pid, p_now, NULL, jsonb_build_object('reason', 'رسالة بلا رد')) THEN
      INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('unanswered', c.pid, c.cid);
    END IF;
  END LOOP;

  IF extract(hour FROM loc) >= (r->>'report_hour')::int THEN
    PERFORM add_task('report-' || today, 'report', NULL, p_now, NULL, jsonb_build_object('text', daily_report(today - 1)));
  END IF;
  PERFORM demo_purge(p_now);
END $$;

-- ===== 2) turn one task into a send request, or NULL when it is no longer needed =====
CREATE FUNCTION task_send(t tasks, p_now timestamptz) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := setting('rules'); tz text := clinic_tz(); p patients%ROWTYPE; a appointments%ROWTYPE; k packages%ROWTYPE; o offers%ROWTYPE;
  ch text; lng text; tname text; vars jsonb := '[]'; btn jsonb; cat text := 'utility'; svc_id int; svc text; d text; tm text; at timestamptz; body text; send jsonb;
BEGIN
  IF t.type IN ('escalation','report') AND coalesce(r->>'escalation_phone', '') = '' THEN RETURN NULL; END IF;
  IF t.type = 'report' THEN
    RETURN jsonb_build_object('category','staff_alert','channel','whatsapp','to_phone', r->>'escalation_phone',
      'template', jsonb_build_object('name','daily_report','vars', jsonb_build_array(t.payload->>'text')));
  END IF;
  SELECT * INTO p FROM patients WHERE id = t.patient_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF t.type = 'escalation' THEN
    RETURN jsonb_build_object('category','staff_alert','channel','whatsapp','to_phone', r->>'escalation_phone',
      'template', jsonb_build_object('name','staff_escalation','vars', jsonb_build_array(t.payload->>'reason', coalesce(p.full_name,'-'), coalesce(p.phone,'-'))));
  END IF;
  lng := coalesce(p.lang, 'ar');
  ch := coalesce(t.payload->>'channel', CASE WHEN p.phone IS NOT NULL THEN 'whatsapp' ELSE
        (SELECT channel FROM conversations WHERE patient_id = p.id AND channel <> 'web' ORDER BY last_inbound_at DESC NULLS LAST LIMIT 1) END);
  IF ch IS NULL THEN RETURN NULL; END IF;
  IF t.appointment_id IS NOT NULL THEN
    SELECT * INTO a FROM appointments WHERE id = t.appointment_id;
    svc_id := a.service_id; at := a.starts_at;
  END IF;
  svc_id := coalesce((t.payload->>'service_id')::int, svc_id);
  at := coalesce((t.payload->>'start')::timestamptz, at);
  SELECT CASE WHEN lng = 'en' THEN coalesce(name_en, name_ar) ELSE name_ar END INTO svc FROM services WHERE id = svc_id;
  d := to_char(at AT TIME ZONE tz, 'YYYY-MM-DD'); tm := to_char(at AT TIME ZONE tz, 'HH24:MI');

  IF t.type IN ('reminder_24h','reminder_2h') THEN
    IF a.status NOT IN ('booked','confirmed') OR a.starts_at <= p_now OR split_part(t.dedupe_key,'-',3)::bigint <> extract(epoch FROM a.starts_at)::bigint THEN RETURN NULL; END IF;
    tname := t.type;
    vars := CASE WHEN t.type = 'reminder_24h' THEN jsonb_build_array(d, tm) ELSE jsonb_build_array(tm) END;
    btn := jsonb_build_array(
      jsonb_build_object('id','ap_confirm_' || a.id, 'title', CASE WHEN lng='en' THEN 'Confirm' ELSE 'تأكيد' END),
      jsonb_build_object('id','ap_move_' || a.id, 'title', CASE WHEN lng='en' THEN 'Reschedule' ELSE 'تأجيل' END),
      jsonb_build_object('id','ap_cancel_' || a.id, 'title', CASE WHEN lng='en' THEN 'Cancel' ELSE 'إلغاء' END));
  ELSIF t.type = 'no_show' THEN
    IF a.status <> 'no_show' OR has_future_appt(p.id, p_now) THEN RETURN NULL; END IF;
    tname := 'no_show';
  ELSIF t.type IN ('aftercare','review_request','satisfaction') THEN
    IF a.status <> 'attended' THEN RETURN NULL; END IF;
    tname := t.type;
    IF t.type = 'aftercare' THEN
      SELECT string_agg(x.body, ' ') INTO body FROM kb_docs x WHERE x.service_id = a.service_id AND x.kind = 'aftercare' AND x.approved;
      IF body IS NULL THEN RETURN NULL; END IF;
      vars := jsonb_build_array(svc, body);
    ELSIF t.type = 'review_request' THEN
      IF coalesce(setting('clinic')->>'google_review_url','') = '' THEN RETURN NULL; END IF;
      vars := jsonb_build_array(d, setting('clinic')->>'google_review_url');   -- same link for everyone: no review gating
    ELSE vars := jsonb_build_array(d); END IF;
  ELSIF t.type = 'follow_up' THEN
    IF p.opted_out_at IS NOT NULL OR has_future_appt(p.id, (t.payload->>'li')::timestamptz)
       OR NOT EXISTS (SELECT 1 FROM conversations WHERE patient_id = p.id AND channel = ch AND mode = 'bot' AND last_inbound_at = (t.payload->>'li')::timestamptz)
    THEN RETURN NULL; END IF;
    tname := 'follow_up'; cat := 'followup';
  ELSIF t.type IN ('recall','plan') THEN
    IF has_future_appt(p.id, p_now, svc_id) THEN RETURN NULL; END IF;
    tname := CASE WHEN t.type = 'plan' THEN 'plan_next' ELSE 'recall' END; vars := jsonb_build_array(svc);
  ELSIF t.type = 'package_expiry' THEN
    SELECT * INTO k FROM packages WHERE id = (t.payload->>'package_id')::int;
    IF k.used >= k.total OR k.expires_on < (p_now AT TIME ZONE tz)::date THEN RETURN NULL; END IF;
    SELECT CASE WHEN lng = 'en' THEN coalesce(name_en, name_ar) ELSE name_ar END INTO svc FROM services WHERE id = k.service_id;
    tname := 'package_expiry'; vars := jsonb_build_array(svc, (k.total - k.used)::text, k.expires_on::text);
  ELSIF t.type = 'waitlist' THEN
    IF at <= p_now OR NOT is_free((t.payload->>'doctor_id')::int, svc_id, at) THEN RETURN NULL; END IF;
    tname := 'waitlist_slot'; vars := jsonb_build_array(d, tm, svc);
    btn := jsonb_build_array(jsonb_build_object('id','wl_yes_' || t.id, 'title', CASE WHEN lng='en' THEN 'Yes, book it' ELSE 'نعم، احجز' END));
  ELSIF t.type = 'reactivation' THEN
    IF p.status <> 'dormant' OR p.marketing_consent IS NOT TRUE OR p.opted_out_at IS NOT NULL THEN RETURN NULL; END IF;
    tname := 'reactivation'; cat := 'marketing';
  ELSIF t.type = 'offer' THEN
    SELECT * INTO o FROM offers WHERE id = (t.payload->>'offer_id')::int AND approved_by IS NOT NULL AND (p_now AT TIME ZONE tz)::date BETWEEN starts AND ends;
    IF NOT FOUND OR p.marketing_consent IS NOT TRUE OR p.opted_out_at IS NOT NULL THEN RETURN NULL; END IF;
    tname := 'offer'; vars := jsonb_build_array(o.title, o.terms); cat := 'marketing';
  ELSE RETURN NULL;
  END IF;

  -- if Meta registered the template as marketing, treat it as such (consent required)
  IF cat = 'utility' AND EXISTS (SELECT 1 FROM templates WHERE name = tname AND category = 'marketing' AND lang IN (lng,'ar')) THEN cat := 'followup'; END IF;
  send := jsonb_build_object('patient_id', p.id, 'channel', ch, 'category', cat, 'text', render(tname, lng, vars),
    'template', jsonb_build_object('name', tname, 'vars', vars));
  IF btn IS NOT NULL THEN
    send := jsonb_set(send || jsonb_build_object('buttons', btn), '{template,payloads}', (SELECT jsonb_agg(b->>'id') FROM jsonb_array_elements(btn) b));
  END IF;
  RETURN send;
END $$;

CREATE FUNCTION claim_tasks(p_limit int DEFAULT 30, p_now timestamptz DEFAULT now()) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := setting('rules'); l time := (p_now AT TIME ZONE clinic_tz())::time; quiet boolean; out jsonb := '[]'; t tasks%ROWTYPE; s jsonb; promos int;
BEGIN
  quiet := NOT (l >= (r->>'send_from')::time AND l < (r->>'send_to')::time);
  SELECT count(*) INTO promos FROM tasks WHERE type IN ('reactivation','offer') AND status IN ('sending','done')
    AND claimed_at >= date_trunc('day', p_now AT TIME ZONE clinic_tz()) AT TIME ZONE clinic_tz();
  FOR t IN SELECT * FROM tasks WHERE status = 'pending' AND due_at <= p_now AND type <> 'call' AND (NOT quiet OR type = 'escalation')
    ORDER BY CASE type WHEN 'escalation' THEN 0 WHEN 'reminder_2h' THEN 1 WHEN 'waitlist' THEN 2 WHEN 'reactivation' THEN 9 WHEN 'offer' THEN 9 ELSE 5 END, due_at
    LIMIT p_limit FOR UPDATE SKIP LOCKED
  LOOP
    IF t.type IN ('reactivation','offer') THEN
      CONTINUE WHEN promos >= (r->>'marketing_daily_cap')::int;
      promos := promos + 1;
    END IF;
    s := task_send(t, p_now);
    IF s IS NULL THEN UPDATE tasks SET status = 'cancelled', completed_at = p_now, outcome = 'not_needed' WHERE id = t.id;
    ELSE
      UPDATE tasks SET status = 'sending', claimed_at = p_now WHERE id = t.id;
      out := out || jsonb_build_array(jsonb_build_object('send', s || jsonb_build_object('after', jsonb_build_object('task_id', t.id))));
    END IF;
  END LOOP;
  RETURN out;
END $$;

-- ===== 3) record the result. A patient we could not reach becomes a phone task =====
CREATE FUNCTION complete_task(p jsonb) RETURNS void LANGUAGE plpgsql AS $$
DECLARE tid int := (p->'after'->>'task_id')::int; t tasks%ROWTYPE; why text := coalesce(p->>'reason', 'channel_error');
BEGIN
  IF tid IS NULL THEN RETURN; END IF;
  IF (p->>'ok')::boolean THEN UPDATE tasks SET status = 'done', completed_at = now() WHERE id = tid AND status = 'sending'; RETURN; END IF;
  UPDATE tasks SET status = 'failed', completed_at = now(), outcome = why WHERE id = tid AND status = 'sending' RETURNING * INTO t;
  IF t.type IN ('reminder_24h','reminder_2h','follow_up','no_show','recall','plan','package_expiry','waitlist') AND why <> 'opted_out' THEN
    PERFORM add_task('fb-' || t.id, 'call', t.patient_id, now(), t.appointment_id, '{}', 'تعذر الإرسال (' || t.type || '): ' || why);
  END IF;
END $$;

-- ===== Answers to our messages, decided by code =====
CREATE FUNCTION quick_reply(pid int, cid int, txt text, btn text, lng text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE n text := ar_norm(translate(txt, '٠١٢٣٤٥٦٧٨٩', '0123456789')); act text; aid int; t tasks%ROWTYPE; res jsonb; en boolean := lng = 'en';
BEGIN
  IF btn ~ '^ap_(confirm|cancel)_\d+$' THEN
    act := split_part(btn, '_', 2); aid := split_part(btn, '_', 3)::int;
  ELSIF btn ~ '^wl_yes_\d+$' THEN
    SELECT * INTO t FROM tasks WHERE id = split_part(btn, '_', 3)::int AND patient_id = pid AND type = 'waitlist';
    IF NOT FOUND THEN RETURN NULL; END IF;
    res := tool_book(t.payload || jsonb_build_object('patient_id', pid, 'conversation_id', cid));
    IF (res->>'ok')::boolean THEN
      UPDATE waitlist SET status = 'booked' WHERE id = (t.payload->>'waitlist_id')::int;
      RETURN jsonb_build_object('text', CASE WHEN en THEN 'Booked for you.' ELSE 'تم الحجز لك.' END);
    END IF;
    RETURN jsonb_build_object('text', CASE WHEN en THEN 'Sorry, that time was just taken. You stay on the waiting list.' ELSE 'للأسف حُجز الموعد قبلك، وستبقى في قائمة الانتظار.' END);
  ELSIF n IN ('تاكيد','اكد','اوكد','confirm','الغاء','الغي','cancel') THEN
    -- only when a reminder was actually sent; otherwise the assistant handles the words
    SELECT a.id INTO aid FROM tasks k JOIN appointments a ON a.id = k.appointment_id WHERE k.patient_id = pid AND k.type IN ('reminder_24h','reminder_2h')
      AND k.status = 'done' AND k.completed_at > now() - interval '48 hours' AND a.starts_at > now() AND a.status IN ('booked','confirmed')
      ORDER BY k.completed_at DESC LIMIT 1;
    IF aid IS NULL THEN RETURN NULL; END IF;
    act := CASE WHEN n IN ('الغاء','الغي','cancel') THEN 'cancel' ELSE 'confirm' END;
  ELSIF n ~ '^[1-5]$' THEN
    SELECT * INTO t FROM tasks WHERE patient_id = pid AND type = 'satisfaction' AND status = 'done' AND outcome IS NULL
      AND completed_at > now() - interval '72 hours' ORDER BY completed_at DESC LIMIT 1;
    IF NOT FOUND THEN RETURN NULL; END IF;
    UPDATE tasks SET outcome = 'rated ' || n WHERE id = t.id;
    INSERT INTO reviews(source, patient_id, rating, body) VALUES ('private', pid, n::int, '');
    IF n::int <= 2 THEN
      INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('negative_feedback', pid, cid);
      RETURN jsonb_build_object('escalate', 'تقييم سلبي ' || n || '/5',
        'text', CASE WHEN en THEN 'We are sorry. A manager will contact you.' ELSE 'نأسف لذلك، وسيتواصل معك المسؤول.' END);
    END IF;
    RETURN jsonb_build_object('text', CASE WHEN en THEN 'Thank you for your feedback.' ELSE 'شكراً على تقييمك.' END);
  ELSE RETURN NULL;
  END IF;

  res := tool_change(jsonb_build_object('patient_id', pid, 'appointment_id', aid, 'action', act, 'conversation_id', cid));
  IF (res->>'ok')::boolean IS NOT TRUE THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('text', CASE WHEN act = 'confirm' THEN (CASE WHEN en THEN 'Thank you, see you then.' ELSE 'شكراً، ننتظرك.' END)
                                         ELSE (CASE WHEN en THEN 'Cancelled. When would suit you instead?' ELSE 'تم الإلغاء. متى يناسبك موعد آخر؟' END) END);
END $$;
