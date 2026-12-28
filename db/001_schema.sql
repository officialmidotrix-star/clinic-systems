CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE EXTENSION IF NOT EXISTS vector;
CREATE TABLE settings(key text PRIMARY KEY, value jsonb NOT NULL);
CREATE TABLE branches(id serial PRIMARY KEY, name text NOT NULL);
CREATE TABLE users(id serial PRIMARY KEY, email text UNIQUE NOT NULL, name text, role text NOT NULL CHECK(role IN('reception','doctor','manager','admin')), password_hash text NOT NULL);
CREATE TABLE doctors(id serial PRIMARY KEY, user_id int REFERENCES users, branch_id int REFERENCES branches, name text NOT NULL, active bool DEFAULT true);
CREATE TABLE rooms(id serial PRIMARY KEY, branch_id int REFERENCES branches, name text);
CREATE TABLE devices(id serial PRIMARY KEY, branch_id int REFERENCES branches, name text);
CREATE TABLE services(id serial PRIMARY KEY, name_ar text NOT NULL, name_en text, price numeric(10,2), duration_min int NOT NULL CHECK(duration_min>0), buffer_min int NOT NULL DEFAULT 0, recall_months int, aftercare text, active bool DEFAULT true);
CREATE TABLE doctor_services(doctor_id int REFERENCES doctors, service_id int REFERENCES services, PRIMARY KEY(doctor_id,service_id));
CREATE TABLE working_hours(doctor_id int REFERENCES doctors, weekday int CHECK(weekday BETWEEN 0 AND 6), starts time, ends time);
CREATE TABLE time_off(doctor_id int REFERENCES doctors, during tstzrange NOT NULL);
CREATE TABLE patients(id serial PRIMARY KEY, full_name text, phone text UNIQUE, lang text, status text DEFAULT 'lead' CHECK(status IN('lead','active','in_follow_up','dormant')), source text, source_meta jsonb, first_visit date, last_visit date, no_show_count int DEFAULT 0, marketing_consent bool DEFAULT false, opted_out_at timestamptz, notes text);
CREATE TABLE identities(patient_id int NOT NULL REFERENCES patients, channel text, external_id text, PRIMARY KEY(channel,external_id));
CREATE TABLE conversations(id serial PRIMARY KEY, patient_id int REFERENCES patients, channel text, mode text DEFAULT 'bot' CHECK(mode IN('bot','staff','closed')), assigned_to int REFERENCES users, summary text, last_inbound_at timestamptz, first_response_at timestamptz, no_booking_reason text);
CREATE TABLE messages(id bigserial PRIMARY KEY, conversation_id int REFERENCES conversations, channel text NOT NULL, external_id text, direction text CHECK(direction IN('in','out','note')), sender text, body text, media jsonb, status text, created_at timestamptz DEFAULT now(), UNIQUE(channel,external_id));
CREATE TABLE appointments(id serial PRIMARY KEY, patient_id int NOT NULL REFERENCES patients, doctor_id int NOT NULL REFERENCES doctors, service_id int NOT NULL REFERENCES services, room_id int REFERENCES rooms, device_id int REFERENCES devices, starts_at timestamptz NOT NULL, blocked tstzrange NOT NULL, status text DEFAULT 'booked' CHECK(status IN('booked','confirmed','attended','no_show','cancelled')), source text NOT NULL, cancel_reason text, notes text,
 EXCLUDE USING gist(doctor_id WITH =, blocked WITH &&) WHERE (status<>'cancelled'),
 EXCLUDE USING gist(room_id WITH =, blocked WITH &&) WHERE (status<>'cancelled'),
 EXCLUDE USING gist(device_id WITH =, blocked WITH &&) WHERE (status<>'cancelled'));
CREATE FUNCTION set_blocked() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 SELECT tstzrange(NEW.starts_at, NEW.starts_at+make_interval(mins=>duration_min+buffer_min)) INTO NEW.blocked FROM services WHERE id=NEW.service_id;
 RETURN NEW;
END $$;
CREATE TRIGGER appt_blocked BEFORE INSERT OR UPDATE OF starts_at,service_id ON appointments FOR EACH ROW EXECUTE FUNCTION set_blocked();
CREATE TABLE waitlist(id serial PRIMARY KEY, patient_id int REFERENCES patients, service_id int REFERENCES services, doctor_id int REFERENCES doctors, wanted tstzrange, status text DEFAULT 'waiting');
CREATE TABLE tasks(id serial PRIMARY KEY, type text NOT NULL, patient_id int REFERENCES patients, appointment_id int REFERENCES appointments, due_at timestamptz NOT NULL, status text DEFAULT 'pending', payload jsonb, dedupe_key text UNIQUE NOT NULL);
CREATE TABLE treatment_plans(id serial PRIMARY KEY, patient_id int REFERENCES patients, doctor_id int REFERENCES doctors, title text, status text DEFAULT 'open');
CREATE TABLE plan_steps(plan_id int REFERENCES treatment_plans, seq int, service_id int REFERENCES services, due_on date, done_at timestamptz, PRIMARY KEY(plan_id,seq));
CREATE TABLE packages(id serial PRIMARY KEY, patient_id int REFERENCES patients, service_id int REFERENCES services, total int, used int DEFAULT 0, expires_on date, CHECK(used<=total));
CREATE TABLE templates(name text, lang text, category text, body text, approved bool DEFAULT false, PRIMARY KEY(name,lang));
CREATE TABLE offers(id serial PRIMARY KEY, title text, terms text, starts date, ends date, segment jsonb, approved_by int REFERENCES users);
CREATE TABLE kb_docs(id serial PRIMARY KEY, title text, body text, approved bool DEFAULT false);
CREATE TABLE kb_chunks(id serial PRIMARY KEY, doc_id int REFERENCES kb_docs ON DELETE CASCADE, content text, embedding vector(1024));
CREATE TABLE media(id serial PRIMARY KEY, service_id int REFERENCES services, path text, consent_on_file bool DEFAULT false, medically_approved bool DEFAULT false, disclaimer text);
CREATE TABLE reviews(id serial PRIMARY KEY, source text, patient_id int REFERENCES patients, rating int, body text, draft_reply text, status text DEFAULT 'new');
CREATE TABLE alerts(id serial PRIMARY KEY, kind text, patient_id int REFERENCES patients, conversation_id int REFERENCES conversations, created_at timestamptz DEFAULT now(), resolved_at timestamptz);
CREATE TABLE audit_log(id bigserial PRIMARY KEY, user_id int, action text, table_name text, row_id text, at timestamptz DEFAULT now());
