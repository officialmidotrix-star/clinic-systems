\ir helpers.sql
-- Fixed clock: 12:00 clinic time today
CREATE FUNCTION noon() RETURNS timestamptz LANGUAGE sql AS $$ SELECT ((now() AT TIME ZONE 'Asia/Dubai')::date + time '12:00') AT TIME ZONE 'Asia/Dubai' $$;
CREATE FUNCTION mk(pid int, at timestamptz, st text DEFAULT 'booked', svc int DEFAULT 1) RETURNS int LANGUAGE sql AS $$
  INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source, status, created_at)
  VALUES (pid, 1, svc, at, 'phone', st, at - interval '10 days') RETURNING id $$;
CREATE FUNCTION n_tasks(typ text, pid int, st text DEFAULT 'pending') RETURNS int LANGUAGE sql AS
  $$ SELECT count(*)::int FROM tasks WHERE type = typ AND patient_id = pid AND status = st $$;
DELETE FROM appointments WHERE starts_at > noon() - interval '6 days';   -- controlled calendar

CREATE TABLE ids AS SELECT mk(34, noon() + interval '21 hours 30 minutes') AS rem;   -- 09:30 tomorrow
SELECT scheduler_tick(noon()) \g /dev/null
CREATE TABLE before AS SELECT count(*) n FROM tasks;
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('tick is idempotent', (SELECT count(*) FROM tasks) = n) FROM before;
SELECT t('24h reminder created', n_tasks('reminder_24h', 34) = 1);
SELECT t('dormant consented patients queued, others not', n_tasks('reactivation', 31) = 1 AND n_tasks('reactivation', 32) = 1 AND n_tasks('reactivation', 33) = 0);
SELECT t('quiet hours: nothing is claimed at 23:00', claim_tasks(100, noon() + interval '11 hours') = '[]');
UPDATE settings SET value = value || '{"marketing_daily_cap":1}' WHERE key = 'rules';
CREATE TABLE got AS SELECT claim_tasks(100, noon()) j;
SELECT t('marketing daily cap', (SELECT count(*) FROM tasks WHERE type = 'reactivation' AND status = 'sending') = 1);
SELECT t('reminder carries 3 buttons and matching payloads', EXISTS (SELECT 1 FROM got, jsonb_array_elements(j) x
  WHERE x->'send'->'template'->>'name' = 'reminder_24h' AND jsonb_array_length(x->'send'->'buttons') = 3 AND x->'send'->'template'->'payloads'->>0 LIKE 'ap_confirm_%'));
SELECT t('claimed tasks are not claimed twice', claim_tasks(100, noon()) = '[]');

-- rescheduling retires the old reminder and makes a new one
UPDATE tasks SET status = 'pending' WHERE type = 'reminder_24h' AND patient_id = 34;
UPDATE appointments SET starts_at = starts_at + interval '1 hour' WHERE id = (SELECT rem FROM ids);
SELECT claim_tasks(100, noon()) \g /dev/null
SELECT t('old reminder dropped after reschedule', n_tasks('reminder_24h', 34, 'cancelled') = 1);
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('new reminder for the new time', n_tasks('reminder_24h', 34) = 1);

-- counters follow status
CREATE TABLE ns AS SELECT mk(35, noon() - interval '3 hours') id;
UPDATE settings SET value = value || '{"auto_no_show":false}' WHERE key = 'rules';
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('auto no-show off by default', (SELECT status FROM appointments WHERE id = (SELECT id FROM ns)) = 'booked');
UPDATE settings SET value = value || '{"auto_no_show":true}' WHERE key = 'rules';
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('auto no-show on: marked and counted', (SELECT no_show_count FROM patients WHERE id = 35) = 1);
SELECT t('no-show message waits until next day 10:00', (SELECT (due_at AT TIME ZONE 'Asia/Dubai')::time = '10:00' AND due_at > noon() FROM tasks WHERE type = 'no_show' AND patient_id = 35));
UPDATE appointments SET status = 'attended' WHERE id = (SELECT id FROM ns);
SELECT t('correcting it restores the count and activates the lead', (SELECT no_show_count = 0 AND status = 'active' FROM patients WHERE id = 35));
CREATE TABLE pk AS SELECT used FROM packages WHERE id = 2;
CREATE TABLE ps AS SELECT mk(22, noon() - interval '2 days', 'booked', 1) id;
INSERT INTO doctor_services VALUES (1,7);
UPDATE appointments SET service_id = 7 WHERE id = (SELECT id FROM ps);
UPDATE appointments SET status = 'attended' WHERE id = (SELECT id FROM ps);
SELECT t('attended laser session uses the package', (SELECT used FROM packages WHERE id = 2) = (SELECT used + 1 FROM pk));
UPDATE appointments SET status = 'cancelled' WHERE id = (SELECT id FROM ps);
SELECT t('undo returns the session', (SELECT used FROM packages WHERE id = 2) = (SELECT used FROM pk));

-- follow-up rules
INSERT INTO conversations(patient_id, channel, last_inbound_at) VALUES (36,'instagram', noon() - interval '21 hours');
UPDATE patients SET status = 'lead' WHERE id = 36;
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('first follow-up inside the window', n_tasks('follow_up', 36) = 1);
UPDATE patients SET opted_out_at = now() WHERE id = 36;
SELECT claim_tasks(100, noon()) \g /dev/null
SELECT t('STOP cancels the queued follow-up', n_tasks('follow_up', 36, 'cancelled') = 1);
SELECT complete_task(jsonb_build_object('ok', false, 'reason', 'window_closed', 'after', jsonb_build_object('task_id', id)))
  FROM tasks WHERE status = 'sending' AND type = 'reminder_24h' AND patient_id = 34 \g /dev/null
SELECT t('failed reminder becomes a phone task', n_tasks('call', 34) = 1);
SELECT t('daily report renders', daily_report(current_date) LIKE '%استفسارات جديدة%');

-- demo purge: only silent testers without consent or history
UPDATE settings SET value = value || '{"enabled":true,"purge_after_hours":72}' WHERE key = 'demo_mode';
SELECT inbound('{"channel":"whatsapp","type":"text","user_id":"000555","msg_id":"p1","text":"hello there","name":"Tester One"}') \g /dev/null
SELECT inbound('{"channel":"whatsapp","type":"text","user_id":"000556","msg_id":"p2","text":"hello there","name":"Tester Two"}') \g /dev/null
INSERT INTO consent_log(patient_id, purpose, granted) SELECT id, 'data_storage', true FROM patients WHERE phone = '+000556';
CREATE TABLE cnt AS SELECT count(*) n FROM patients WHERE full_name IS NOT NULL;
SELECT t('purge removes exactly the non-consenting tester', demo_purge(now() + interval '4 days') = 1);
SELECT t('consented and seed patients kept', (SELECT count(*) FROM patients WHERE full_name IS NOT NULL) = n - 1 AND EXISTS (SELECT 1 FROM patients WHERE phone = '+000556')) FROM cnt;
UPDATE settings SET value = value || '{"enabled":false}' WHERE key = 'demo_mode';
SELECT t('purge does nothing outside demo mode', demo_purge(now() + interval '400 days') = 0);

-- waitlist: many slots freed at once must not flood anyone
DELETE FROM working_hours;
INSERT INTO working_hours SELECT 1, w, '00:00', '23:59' FROM generate_series(0,6) w;
INSERT INTO waitlist(patient_id, service_id, wanted) VALUES (33, 1, tstzrange(noon(), noon() + interval '10 days'));
CREATE TABLE w1 AS SELECT mk(10, noon() + interval '2 days') a, mk(11, noon() + interval '3 days') b;
UPDATE appointments SET status = 'cancelled' WHERE id IN (SELECT a FROM w1 UNION SELECT b FROM w1);
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('clinic cancellations are not offered automatically', n_tasks('waitlist', 33) = 0);
UPDATE appointments SET cancel_reason = 'patient' WHERE id IN (SELECT a FROM w1 UNION SELECT b FROM w1);
SELECT scheduler_tick(noon()) \g /dev/null
SELECT scheduler_tick(noon()) \g /dev/null
SELECT t('two freed slots: one offer to the patient', n_tasks('waitlist', 33) = 1);
