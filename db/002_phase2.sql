-- Phase 2: consent log, arrival, call tasks, media library, knowledge base, settings
ALTER TABLE users ADD COLUMN active boolean NOT NULL DEFAULT true;
ALTER TABLE appointments ADD COLUMN arrived_at timestamptz;
ALTER TABLE doctors ADD COLUMN room_id int REFERENCES rooms;
ALTER TABLE services ADD COLUMN device_id int REFERENCES devices;
ALTER TABLE services DROP COLUMN aftercare;  -- single source: kb_docs (kind='aftercare')

-- A doctor can only be booked for a service he performs
ALTER TABLE appointments ADD FOREIGN KEY (doctor_id, service_id) REFERENCES doctor_services;

-- Room and device are filled automatically, so conflict checks cannot be skipped
CREATE OR REPLACE FUNCTION set_blocked() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE s services%ROWTYPE;
BEGIN
  SELECT * INTO s FROM services WHERE id = NEW.service_id;
  NEW.blocked := tstzrange(NEW.starts_at, NEW.starts_at + make_interval(mins => s.duration_min + s.buffer_min));
  NEW.device_id := coalesce(NEW.device_id, s.device_id);
  NEW.room_id := coalesce(NEW.room_id, (SELECT room_id FROM doctors WHERE id = NEW.doctor_id));
  RETURN NEW;
END $$;
DROP TRIGGER appt_blocked ON appointments;
CREATE TRIGGER appt_blocked BEFORE INSERT OR UPDATE OF starts_at, service_id, blocked, room_id, device_id
  ON appointments FOR EACH ROW EXECUTE FUNCTION set_blocked();

-- Consent log (append only)
CREATE TABLE consent_log(
  id bigserial PRIMARY KEY,
  patient_id int NOT NULL REFERENCES patients,
  purpose text NOT NULL CHECK (purpose IN ('data_storage','marketing','before_after_photos')),
  granted boolean NOT NULL,
  channel text,
  evidence text,
  recorded_by int REFERENCES users,
  at timestamptz NOT NULL DEFAULT now());

-- Media library
ALTER TABLE media ADD COLUMN patient_id int REFERENCES patients,
  ADD COLUMN approved_by int REFERENCES users, ADD COLUMN approved_at timestamptz;
CREATE VIEW sendable_media AS SELECT id, service_id, path, disclaimer FROM media
  WHERE consent_on_file AND medically_approved AND approved_by IS NOT NULL
    AND coalesce(trim(disclaimer), '') <> '';

CREATE FUNCTION apply_consent() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.purpose = 'marketing' THEN
    UPDATE patients SET marketing_consent = NEW.granted WHERE id = NEW.patient_id;
  ELSIF NEW.purpose = 'before_after_photos' AND NOT NEW.granted THEN
    UPDATE media SET consent_on_file = false WHERE patient_id = NEW.patient_id;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER consent_apply AFTER INSERT ON consent_log FOR EACH ROW EXECUTE FUNCTION apply_consent();

-- Call tasks
ALTER TABLE tasks ADD COLUMN assigned_to int REFERENCES users, ADD COLUMN note text,
  ADD COLUMN outcome text, ADD COLUMN completed_at timestamptz;
ALTER TABLE tasks ADD CONSTRAINT tasks_type CHECK (type IN ('reminder_24h','reminder_2h','follow_up','call',
  'no_show','review_request','aftercare','recall','package_expiry','reactivation','offer','report'));

-- Knowledge base
ALTER TABLE kb_docs ADD COLUMN kind text NOT NULL DEFAULT 'faq' CHECK (kind IN ('faq','pre_care','aftercare','policy')),
  ADD COLUMN service_id int REFERENCES services;
ALTER TABLE kb_chunks ADD COLUMN model text NOT NULL, ADD COLUMN doc_hash text NOT NULL;
CREATE INDEX ON kb_chunks (model, doc_id);

-- Only approved, up to date chunks of the SAME embedding model are searchable.
-- No ANN index: one clinic has few chunks, exact search is fast and complete.
CREATE FUNCTION search_kb(q vector, m text, k int DEFAULT 3)
RETURNS TABLE(doc_id int, title text, content text, score float8) LANGUAGE sql STABLE AS $$
  SELECT d.id, d.title, c.content, 1 - (c.embedding <=> q)
  FROM kb_chunks c JOIN kb_docs d ON d.id = c.doc_id
  WHERE d.approved AND c.model = m AND c.doc_hash = md5(d.body)
  ORDER BY c.embedding <=> q LIMIT k $$;

-- Mask contact data and the patient's own name before text leaves the server
CREATE FUNCTION redact(t text, pid int DEFAULT NULL) RETURNS text LANGUAGE plpgsql STABLE AS $$
DECLARE part text;
BEGIN
  t := translate(t, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
  t := regexp_replace(t, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[email]', 'g');
  t := regexp_replace(t, '(?!\d{4}-\d{2}-\d{2})\+?\d([ ()-]?\d){7,}', '[number]', 'g');
  FOR part IN SELECT unnest(regexp_split_to_array(full_name, '\s+')) FROM patients WHERE id = pid LOOP
    IF length(part) > 2 THEN
      t := regexp_replace(t, regexp_replace(part, '([^[:alnum:]])', '\\\1', 'g'), '[name]', 'gi');
    END IF;
  END LOOP;
  RETURN t;
END $$;

INSERT INTO settings(key, value) VALUES
 ('embeddings', '{"provider":"api","base_url":"https://api.openai.com/v1","model":"text-embedding-3-small","dimensions":1024}'),
 ('ai_model', '{"enabled":true,"base_url":"https://api.groq.com/openai/v1","model":""}'),
 ('demo_mode', '{"enabled":false,"message_limit":5}'),
 ('reminders', '{"hours_before":[24,2]}'),
 ('follow_up', '{"after_days":[1,3,7]}'),
 ('rules', '{"no_show_grace_min":30,"dormant_days":90,"handoff_timeout_min":15}');
