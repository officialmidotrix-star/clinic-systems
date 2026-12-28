\ir helpers.sql
CREATE FUNCTION call(u int, a text, extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS
  $$ SELECT staff_action(extra || jsonb_build_object('user_id', u, 'action', a, 'request_id', gen_random_uuid())) $$;
INSERT INTO users(email, name, role, password_hash) VALUES ('rec2@demo.test', 'R2', 'reception', 'x');   -- id 7
UPDATE conversations SET last_inbound_at = now() WHERE id = 1;
CREATE TABLE s AS SELECT call(3, 'send_message', '{"conversation_id":1,"text":"أهلاً"}') r;
SELECT t('staff message produces one send and assigns', jsonb_array_length(r->'sends') = 1 AND (SELECT assigned_to = 3 AND mode = 'staff' FROM conversations WHERE id = 1)) FROM s;
CREATE TABLE sent AS SELECT prepare_send(r->'sends'->0) r FROM s;
SELECT t('sender user is recorded', (SELECT user_id = 3 FROM messages WHERE id = (r->>'message_id')::bigint)) FROM sent;
SELECT t('second receptionist is refused', call(7, 'send_message', '{"conversation_id":1,"text":"x"}')->>'reason' = 'assigned_to_other');
SELECT t('manager may take over', call(2, 'take', '{"conversation_id":1}')->>'ok' = 'true');
SELECT t('doctor has no access to chats', call(4, 'take', '{"conversation_id":1}')->>'status' = '403');
SELECT t('AI reply is dropped while staff holds it', prepare_send('{"patient_id":34,"channel":"whatsapp","category":"reply","text":"x","ai":true}')->>'reason' = 'staff_took_over');
SELECT t('same request twice does nothing', staff_action('{"user_id":2,"action":"take","conversation_id":1,"request_id":"abcdefgh"}')->>'ok' = 'true');
SELECT t('replay is refused', staff_action('{"user_id":2,"action":"take","conversation_id":1,"request_id":"abcdefgh"}')->>'reason' = 'duplicate_request');
CREATE TABLE rel AS SELECT call(2, 'release', '{"conversation_id":3}') r;
SELECT t('release returns to bot and clears alerts', (SELECT mode = 'bot' AND assigned_to IS NULL FROM conversations WHERE id = 3)
  AND NOT EXISTS (SELECT 1 FROM alerts WHERE conversation_id = 3 AND resolved_at IS NULL));
-- offers
SELECT t('reception cannot send offers', call(3, 'send_offer', '{"offer_id":1}')->>'status' = '403');
UPDATE patients SET opted_out_at = now() WHERE id = 31;
CREATE TABLE dry AS SELECT call(2, 'send_offer', '{"offer_id":1,"dry_run":true}') r;
SELECT t('offer preview: consented, not opted out, in segment', (r->>'eligible')::int = 1) FROM dry;
CREATE TABLE q AS SELECT call(2, 'send_offer', '{"offer_id":1}') r;
SELECT t('offer queued', (r->>'queued')::int = 1) FROM q;
SELECT t('cannot be queued twice', call(2, 'send_offer', '{"offer_id":1}')->>'queued' = '0');
-- appointment notices
DELETE FROM appointments WHERE starts_at > now() - interval '1 day';
INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES
  (1,1,1, now() + interval '1 hour', 'phone'), (2,1,1, now() + interval '2 hours', 'phone'), (3,1,1, now() + interval '30 hours', 'phone');
SELECT t('delay: only the next hours of that doctor', jsonb_array_length(call(3, 'doctor_delay', '{"doctor_id":1,"minutes":20}')->'sends') = 2);
SELECT t('a doctor cannot announce for another', call(5, 'doctor_delay', '{"doctor_id":1,"minutes":20}')->>'status' = '403');
SELECT t('notice text comes from the database', call(3, 'notify_appointment', jsonb_build_object('appointment_id', id))->'sends'->0->>'text' LIKE '%د. عمر%')
  FROM appointments WHERE patient_id = 3 AND starts_at > now();
SELECT t('failed notice becomes a phone task', staff_result('{"results":[{"ok":false,"reason":"window_closed","after":{"kind":"notice","patient_id":1,"appointment_id":1}}]}')->>'ok' = 'false');
SELECT t('phone task exists', EXISTS (SELECT 1 FROM tasks WHERE type = 'call' AND patient_id = 1 AND note LIKE 'تعذر إشعار%'));
-- slot rules used by the dashboard
INSERT INTO time_off(doctor_id, during) VALUES (1, tstzrange(date_trunc('day', now()) + interval '10 days', date_trunc('day', now()) + interval '11 days'));
SELECT t('refuses non-working hour', slot_problem(1, 1, ((current_date + 1) + time '03:00') AT TIME ZONE 'Asia/Dubai') = 'outside_hours');
SELECT t('refuses a doctor on leave', slot_problem(1, 1, date_trunc('day', now()) + interval '10 days 12 hours') IN ('time_off'));
SELECT t('refuses a service the doctor does not do', slot_problem(2, 7, now() + interval '3 days') = 'not_qualified');
SELECT t('free times never include a refused slot', NOT EXISTS (SELECT 1 FROM free_times(1, current_date + 1) f WHERE f.hhmm < '09:00' OR f.hhmm > '16:30'));
