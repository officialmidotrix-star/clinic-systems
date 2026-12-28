-- Found by tests/perf.sh (8k patients, 96k messages, 17k appointments): missing indexes and per-row permission checks.
CREATE INDEX messages_conversation ON messages (conversation_id, id);
CREATE INDEX messages_created ON messages (created_at);
CREATE INDEX appointments_start ON appointments (starts_at);
CREATE INDEX appointments_patient ON appointments (patient_id, starts_at);
CREATE INDEX appointments_doctor ON appointments (doctor_id, starts_at);
CREATE INDEX conversations_last_inbound ON conversations (last_inbound_at DESC);
CREATE INDEX alerts_open ON alerts (conversation_id) WHERE resolved_at IS NULL;
CREATE INDEX tasks_due ON tasks (due_at) WHERE status IN ('pending', 'sending');
CREATE INDEX tasks_patient ON tasks (patient_id, type);
CREATE INDEX treatment_plans_patient ON treatment_plans (patient_id);
CREATE INDEX packages_patient ON packages (patient_id);
CREATE INDEX plan_steps_open ON plan_steps (due_on) WHERE done_at IS NULL;
CREATE INDEX reviews_rating ON reviews (rating);

-- A permission function called inside a policy runs once per ROW. Wrapped in (SELECT ...) it runs once per QUERY.
DO $$ DECLARE p record; q text; c text; BEGIN
  FOR p IN SELECT tablename, policyname, qual, with_check FROM pg_policies WHERE schemaname = 'public'
           AND (qual ~ '(app_ok|my_doctor_id)\(\)' OR with_check ~ '(app_ok|my_doctor_id)\(\)') LOOP
    q := replace(replace(coalesce(p.qual, ''), 'app_ok()', '(SELECT app_ok())'), 'my_doctor_id()', '(SELECT my_doctor_id())');
    c := replace(replace(coalesce(p.with_check, ''), 'app_ok()', '(SELECT app_ok())'), 'my_doctor_id()', '(SELECT my_doctor_id())');
    EXECUTE format('ALTER POLICY %I ON %I USING (%s)%s', p.policyname, p.tablename, q, CASE WHEN p.with_check IS NOT NULL THEN format(' WITH CHECK (%s)', c) ELSE '' END);
  END LOOP;
END $$;
