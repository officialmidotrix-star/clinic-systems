\ir helpers.sql
SELECT t('seed: 36 patients, appointments exist', (SELECT count(*) FROM patients) = 36 AND (SELECT count(*) FROM appointments) > 80);
SELECT t('seed: appointments inside working hours', NOT EXISTS (SELECT 1 FROM appointments
  WHERE extract(hour FROM starts_at AT TIME ZONE 'Asia/Dubai') NOT BETWEEN 10 AND 17));
-- consent and media
SELECT t('media: only consented + approved is sendable', (SELECT count(*) FROM sendable_media) = 1);
INSERT INTO consent_log(patient_id, purpose, granted) VALUES (1,'marketing',false);
SELECT t('consent: marketing withdrawn', NOT (SELECT marketing_consent FROM patients WHERE id = 1));
INSERT INTO consent_log(patient_id, purpose, granted) VALUES (2,'before_after_photos',false);
SELECT t('consent: photo withdrawal hides media', (SELECT count(*) FROM sendable_media) = 0);
-- redaction
SELECT t('redact: arabic digits, email, own name', redact('أنا سارة رقمي ٠٥٠ ١٢٣ ٤٥٦٧ و a@b.com', 1) !~ '(050|a@b|سارة)')
  FROM patients WHERE id = 1 AND full_name LIKE 'سارة%';
SELECT t('redact: dates survive', redact('موعدي 2026-12-20') LIKE '%2026-12-20%');

-- roles: the dashboard login has nothing until SET ROLE
SET SESSION AUTHORIZATION dashboard_login;
SELECT t('login without role is denied', denied('SELECT * FROM patients'));
SELECT t('login: auth_lookup works', (SELECT role FROM auth_lookup('OMAR@demo.test')) = 'doctor');

SET ROLE app_doctor;
SELECT t('no user id -> no rows', (SELECT count(*) FROM appointments) = 0);
SET app.user_id = '4';
SELECT t('doctor: only own appointments', (SELECT count(*) > 0 AND bool_and(doctor_id = 1) FROM appointments));
SELECT t('doctor: only own patients', (SELECT count(*) = 12 AND max(id) <= 12 FROM patients));
SELECT t('doctor: no phone column', denied('SELECT phone FROM patients'));
SELECT t('doctor: no conversations', denied('SELECT * FROM messages'));
WITH u AS (UPDATE patients SET notes = 'x' WHERE id = 20 RETURNING 1) SELECT t('doctor: cannot edit other patient', count(*) = 0) FROM u;
SELECT t('doctor: cannot book another patient', denied($q$INSERT INTO appointments(patient_id,doctor_id,service_id,starts_at,source) VALUES (20,1,1,'2027-05-02 10:00+04','x')$q$));
INSERT INTO appointments(patient_id,doctor_id,service_id,starts_at,source) VALUES (1,1,1,'2027-05-02 10:00+04','followup');
SELECT t('doctor: books follow-up for own patient', true);

SET app.user_id = '3';
SELECT t('role mismatch (reception as doctor) -> no rows', (SELECT count(*) FROM appointments) = 0);
SET ROLE app_reception;
SELECT t('reception: sees all patients', (SELECT count(*) FROM patients) = 36);
WITH u AS (UPDATE appointments SET arrived_at = now() WHERE id = 1 RETURNING 1) SELECT t('reception: records arrival', count(*) = 1) FROM u;
SELECT t('reception: cannot change prices', denied('UPDATE services SET price = 1'));
SELECT t('reception: no audit log', denied('SELECT * FROM audit_log'));
SELECT t('reception: no password hashes', denied('SELECT password_hash FROM users'));
SELECT t('reception: cannot flip consent directly', denied('UPDATE patients SET marketing_consent = true'));
SELECT t('reception: consent log is append only', denied('DELETE FROM consent_log'));

SET app.user_id = '2';
SET ROLE app_manager;
UPDATE services SET price = 260 WHERE id = 1;
SELECT t('manager: price change is audited', EXISTS (SELECT 1 FROM audit_log WHERE table_name = 'services' AND action = 'UPDATE' AND user_id = 2));
SELECT t('manager: cannot erase audit', denied('DELETE FROM audit_log'));
SELECT t('manager: cannot create users', denied($q$INSERT INTO users(email,role,password_hash) VALUES ('z','admin','z')$q$));

SET SESSION AUTHORIZATION n8n_user;
SELECT t('n8n: reads price', (SELECT price FROM services WHERE id = 1) = 260);
SELECT t('n8n: no raw media', denied('SELECT * FROM media'));
SELECT t('n8n: no password hashes', denied('SELECT password_hash FROM users'));
SELECT t('n8n: no auth_lookup', denied($q$SELECT * FROM auth_lookup('omar@demo.test')$q$));
SELECT t('n8n: cannot change prices', denied('UPDATE services SET price = 1'));
RESET SESSION AUTHORIZATION;
