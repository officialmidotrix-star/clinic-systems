\ir helpers.sql
SELECT t('a new clinic starts with no working hours', (SELECT count(*) FROM working_hours) = 0);
INSERT INTO rooms(name) VALUES ('R1'), ('R2');
INSERT INTO devices(name) VALUES ('Laser');
INSERT INTO doctors(name) VALUES ('D1'), ('D2'), ('D3');
INSERT INTO services(name_ar, duration_min, buffer_min, device_id) VALUES ('clean',30,10,NULL), ('laser',30,10,1);
INSERT INTO doctor_services VALUES (1,1), (2,1), (3,1), (2,2), (3,2);
INSERT INTO patients(full_name) VALUES ('P1'), ('P2'), ('P3');
CREATE FUNCTION book(d int, s int, r int, at timestamptz) RETURNS text LANGUAGE plpgsql AS $$
BEGIN INSERT INTO appointments(patient_id, doctor_id, service_id, room_id, starts_at, source) VALUES (d, d, s, r, at, 'test'); RETURN 'booked';
EXCEPTION WHEN exclusion_violation THEN RETURN 'rejected'; END $$;
SELECT t('doctor: first booking', book(1,1,NULL,'2027-01-01 10:00+03') = 'booked');
SELECT t('doctor: overlap inside buffer rejected', book(1,1,NULL,'2027-01-01 10:35+03') = 'rejected');
SELECT t('doctor: after buffer accepted', book(1,1,NULL,'2027-01-01 10:40+03') = 'booked');
UPDATE appointments SET status = 'cancelled' WHERE id = 1;
SELECT t('cancelled slot is free again', book(1,1,NULL,'2027-01-01 10:00+03') = 'booked');
SELECT t('room: first booking', book(2,1,1,'2027-02-01 10:00+03') = 'booked');
SELECT t('room: other doctor same room rejected', book(3,1,1,'2027-02-01 10:20+03') = 'rejected');
SELECT t('room: other room accepted', book(3,1,2,'2027-02-01 10:20+03') = 'booked');
SELECT t('device: first booking', book(2,2,1,'2027-03-01 10:00+03') = 'booked');
SELECT t('device: auto-filled from service', (SELECT bool_and(device_id = 1) FROM appointments WHERE service_id = 2));
SELECT t('device: other doctor and room rejected', book(3,2,2,'2027-03-01 10:20+03') = 'rejected');
SELECT t('device: free after buffer', book(3,2,2,'2027-03-01 10:40+03') = 'booked');
DO $$ BEGIN
  INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source) VALUES (1,1,2,'2027-04-01 10:00+03','test');
  RAISE EXCEPTION 'FAIL unqualified doctor was booked';
EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'PASS unqualified doctor cannot be booked'; END $$;
INSERT INTO messages(channel, external_id) VALUES ('wa','m1');
INSERT INTO messages(channel, external_id) VALUES ('wa','m1') ON CONFLICT DO NOTHING;
SELECT t('duplicate message ignored', (SELECT count(*) FROM messages) = 1);
