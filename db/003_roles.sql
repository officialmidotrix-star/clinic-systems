-- Roles. Passwords are set by the setup step, never stored in this file.
DO $$ DECLARE r text; BEGIN
  FOREACH r IN ARRAY ARRAY['app_reception','app_doctor','app_manager','app_admin','dashboard_login','n8n_user'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN EXECUTE format('CREATE ROLE %I', r); END IF;
  END LOOP;
END $$;
ALTER ROLE dashboard_login LOGIN NOINHERIT;  -- no rights until it does SET ROLE
ALTER ROLE n8n_user LOGIN;
GRANT app_reception, app_doctor, app_manager, app_admin TO dashboard_login;

-- Per request the dashboard runs:  SET LOCAL ROLE app_x; SET LOCAL app.user_id = 'N';
CREATE FUNCTION app_uid() RETURNS int LANGUAGE sql STABLE AS
  $$ SELECT nullif(current_setting('app.user_id', true), '')::int $$;
-- The chosen DB role must match the user's real role, otherwise no rows
CREATE FUNCTION app_ok() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS
  $$ SELECT EXISTS (SELECT 1 FROM users WHERE id = app_uid() AND active AND 'app_' || role = current_setting('role')) $$;
CREATE FUNCTION my_doctor_id() RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS
  $$ SELECT id FROM doctors WHERE user_id = app_uid() $$;
CREATE FUNCTION my_patient(p int) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS
  $$ SELECT EXISTS (SELECT 1 FROM appointments WHERE patient_id = p AND doctor_id = my_doctor_id())
         OR EXISTS (SELECT 1 FROM treatment_plans WHERE patient_id = p AND doctor_id = my_doctor_id()) $$;

-- Reception (manager and admin get the same)
GRANT SELECT ON settings, branches, services, doctors, doctor_services, working_hours, time_off, rooms, devices,
  templates, offers, consent_log, patients TO app_reception, app_manager, app_admin;
GRANT SELECT, INSERT, UPDATE ON identities, conversations, messages, appointments, waitlist, tasks, alerts
  TO app_reception, app_manager, app_admin;
GRANT INSERT (full_name, phone, lang, source, notes), UPDATE (full_name, phone, lang, source, status, notes)
  ON patients TO app_reception, app_manager, app_admin;
GRANT INSERT ON consent_log TO app_reception, app_manager, app_admin;
GRANT SELECT (id, name, role, active) ON users TO app_reception, app_doctor, app_manager, app_admin;

-- Doctor: own patients only, limited columns, no conversations
GRANT SELECT ON settings, services, doctors, doctor_services, rooms, devices TO app_doctor;
GRANT SELECT (id, full_name, lang, status, first_visit, last_visit, no_show_count, notes), UPDATE (notes) ON patients TO app_doctor;
GRANT SELECT, INSERT, UPDATE ON appointments, treatment_plans, plan_steps TO app_doctor;
GRANT SELECT, UPDATE (used) ON packages TO app_doctor;

-- Manager and admin
GRANT INSERT, UPDATE, DELETE ON services, doctor_services, working_hours, time_off, rooms, devices, branches,
  doctors, templates, offers, kb_docs, media, settings TO app_manager, app_admin;
GRANT SELECT ON kb_docs, media, sendable_media, reviews, treatment_plans, plan_steps, packages, audit_log TO app_manager, app_admin;
GRANT INSERT, UPDATE ON reviews, treatment_plans, plan_steps, packages TO app_manager, app_admin;
GRANT SELECT, INSERT, DELETE ON kb_chunks TO app_manager, app_admin;
GRANT SELECT (email) ON users TO app_manager, app_admin;
GRANT INSERT, UPDATE ON users TO app_admin;  -- can set password_hash, cannot read it

-- n8n
GRANT SELECT ON settings, branches, services, doctors, doctor_services, working_hours, time_off, rooms, devices,
  templates, offers, kb_docs, sendable_media, patients TO n8n_user;
GRANT SELECT (id, name, role, active) ON users TO n8n_user;
GRANT SELECT, INSERT, UPDATE ON identities, conversations, messages, appointments, waitlist, tasks, alerts, reviews,
  treatment_plans, plan_steps, packages TO n8n_user;
GRANT INSERT (full_name, phone, lang, status, source, source_meta, notes),
  UPDATE (full_name, lang, status, source, source_meta, first_visit, last_visit, no_show_count, opted_out_at, notes)
  ON patients TO n8n_user;
GRANT SELECT, INSERT ON consent_log TO n8n_user;
GRANT SELECT, INSERT, DELETE ON kb_chunks TO n8n_user;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO app_reception, app_doctor, app_manager, app_admin, n8n_user;

-- Row level security on every table
DO $$ DECLARE t text; r text; BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    FOREACH r IN ARRAY ARRAY['app_reception','app_doctor','app_manager','app_admin','n8n_user'] LOOP
      IF has_any_column_privilege(r, format('public.%I', t), 'SELECT, INSERT, UPDATE') THEN
        EXECUTE format('CREATE POLICY %I ON %I TO %I USING (%s) WITH CHECK (%s)', r, t, r,
          CASE WHEN r = 'n8n_user' THEN 'true' ELSE 'app_ok()' END,
          CASE WHEN r = 'n8n_user' THEN 'true' ELSE 'app_ok()' END);
      END IF;
    END LOOP;
  END LOOP;
END $$;
ALTER POLICY app_doctor ON patients USING (app_ok() AND my_patient(id)) WITH CHECK (app_ok() AND my_patient(id));
ALTER POLICY app_doctor ON appointments USING (app_ok() AND doctor_id = my_doctor_id())
  WITH CHECK (app_ok() AND doctor_id = my_doctor_id() AND my_patient(patient_id));
ALTER POLICY app_doctor ON treatment_plans USING (app_ok() AND doctor_id = my_doctor_id())
  WITH CHECK (app_ok() AND doctor_id = my_doctor_id() AND my_patient(patient_id));
ALTER POLICY app_doctor ON plan_steps
  USING (app_ok() AND EXISTS (SELECT 1 FROM treatment_plans p WHERE p.id = plan_id))
  WITH CHECK (app_ok() AND EXISTS (SELECT 1 FROM treatment_plans p WHERE p.id = plan_id));
ALTER POLICY app_doctor ON packages USING (app_ok() AND my_patient(patient_id)) WITH CHECK (app_ok() AND my_patient(patient_id));

-- Audit: who changed which row, no sensitive text
ALTER TABLE audit_log ADD COLUMN actor text;
CREATE FUNCTION audit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb;
BEGIN
  IF TG_OP = 'DELETE' THEN j := to_jsonb(OLD); ELSE j := to_jsonb(NEW); END IF;
  INSERT INTO audit_log(user_id, actor, action, table_name, row_id)
  VALUES (app_uid(), session_user, TG_OP, TG_TABLE_NAME, coalesce(j->>'id', j->>'key'));
  RETURN NULL;
END $$;
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['patients','appointments','services','settings','offers','users','kb_docs','media',
                           'consent_log','treatment_plans','packages','doctors'] LOOP
    EXECUTE format('CREATE TRIGGER audit AFTER INSERT OR UPDATE OR DELETE ON %I FOR EACH ROW EXECUTE FUNCTION audit()', t);
  END LOOP;
END $$;

-- Login lookup for the dashboard auth server only
CREATE FUNCTION auth_lookup(e text) RETURNS TABLE(id int, role text, password_hash text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS
  $$ SELECT id, role, password_hash FROM users WHERE email = lower(e) AND active $$;
REVOKE ALL ON FUNCTION auth_lookup(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth_lookup(text) TO dashboard_login;
