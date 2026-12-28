-- Fake demo clinic. Usage: psql -v pwd=SOME_PASSWORD -f db/seed.sql  (empty database only)
\set ON_ERROR_STOP on
CREATE EXTENSION IF NOT EXISTS pgcrypto;
BEGIN;
DO $$ BEGIN IF EXISTS (SELECT 1 FROM patients) THEN RAISE EXCEPTION 'seed: database is not empty'; END IF; END $$;

INSERT INTO settings VALUES ('clinic', '{"name":"عيادة الابتسامة (تجريبية)","name_en":"Demo Smile Clinic","timezone":"Asia/Dubai","currency":"AED","color":"#0f766e"}') ON CONFLICT (key) DO UPDATE SET value = excluded.value || settings.value;
UPDATE settings SET value = value || '{"enabled":true,"message_limit":5}' WHERE key = 'demo_mode';
UPDATE settings SET value = value || '{"google_review_url":"https://example.test/review"}' WHERE key = 'clinic';
INSERT INTO branches(name) VALUES ('الفرع الرئيسي');
INSERT INTO users(email, name, role, password_hash)
SELECT e, n, r, crypt(:'pwd', gen_salt('bf', 10)) FROM (VALUES
 ('admin@demo.test','مدير النظام','admin'), ('manager@demo.test','سلمى المديرة','manager'),
 ('reception@demo.test','ريم الاستقبال','reception'), ('omar@demo.test','د. عمر','doctor'),
 ('lina@demo.test','د. لينا','doctor'), ('huda@demo.test','د. هدى','doctor')) v(e, n, r);
INSERT INTO rooms(branch_id, name) VALUES (1,'غرفة 1'), (1,'غرفة 2'), (1,'غرفة الليزر');
INSERT INTO devices(branch_id, name) VALUES (1,'جهاز الليزر');
INSERT INTO doctors(user_id, branch_id, name, room_id) VALUES (4,1,'د. عمر',1), (5,1,'د. لينا',2), (6,1,'د. هدى',3);
INSERT INTO services(name_ar, name_en, price, duration_min, buffer_min, recall_months, device_id) VALUES
 ('تنظيف أسنان','Cleaning',250,30,10,6,NULL), ('حشوة','Filling',350,45,10,NULL,NULL),
 ('خلع','Extraction',400,45,15,NULL,NULL), ('استشارة زراعة','Implant consultation',200,30,10,NULL,NULL),
 ('تبييض','Whitening',900,60,10,NULL,NULL), ('متابعة تقويم','Ortho adjustment',300,30,10,1,NULL),
 ('ليزر إزالة الشعر','Laser hair removal',500,45,15,NULL,1), ('بوتوكس','Botox',1200,30,10,NULL,NULL),
 ('فيلر','Filler',1500,45,10,NULL,NULL);
INSERT INTO doctor_services VALUES (1,1),(1,2),(1,3),(1,4),(1,5),(2,1),(2,6),(3,7),(3,8),(3,9);
-- demo only: a new clinic starts with NO working hours. Friday is the weekly day off.
INSERT INTO working_hours SELECT d, w, '09:00', '17:00' FROM generate_series(1,3) d, generate_series(0,6) w WHERE w <> 5;

-- Phones start with +000 so no real number can ever be messaged
INSERT INTO patients(full_name, phone, lang, source)
SELECT (ARRAY['أحمد','سارة','خالد','نورة','يوسف','مريم','فهد','ليان','سلطان','هند','ماجد','ريم'])[1 + i % 12] || ' ' ||
       (ARRAY['التجريبي','الوهمي','المثال'])[1 + i % 3] || ' ' || i,
       '+000000' || lpad(i::text, 5, '0'), CASE WHEN i % 5 = 0 THEN 'en' ELSE 'ar' END,
       (ARRAY['instagram_ad','google','referral','walk_in','whatsapp_ad'])[1 + i % 5]
FROM generate_series(1, 36) i;
INSERT INTO consent_log(patient_id, purpose, granted, channel, evidence, recorded_by)
SELECT id, 'marketing', true, 'form', 'seed', 3 FROM patients WHERE id % 3 <> 0;

-- Appointments: 60 days back to 14 days ahead, Sunday to Thursday, no overlaps
INSERT INTO appointments(patient_id, doctor_id, service_id, starts_at, source, status)
SELECT CASE d.id WHEN 1 THEN 1 + n % 12 WHEN 2 THEN 13 + n % 8 ELSE 21 + n % 10 END, d.id,
       CASE d.id WHEN 1 THEN 1 + n % 5 WHEN 2 THEN (ARRAY[1,6,6])[1 + n % 3] ELSE 7 + n % 3 END,
       t, (ARRAY['bot','phone','walk_in','followup'])[1 + n % 4],
       CASE WHEN t < now() THEN CASE WHEN n % 9 = 0 THEN 'no_show' WHEN n % 11 = 0 THEN 'cancelled' ELSE 'attended' END
            ELSE CASE WHEN n % 2 = 0 THEN 'confirmed' ELSE 'booked' END END
FROM doctors d
CROSS JOIN LATERAL (
  SELECT ((current_date + o) + make_interval(hours => h)) AT TIME ZONE 'Asia/Dubai' AS t,
         row_number() OVER (ORDER BY o, h)::int AS n
  FROM generate_series(-60, 14) o, unnest(ARRAY[10,12,15]) h
  WHERE extract(dow FROM current_date + o) <> 5 AND (abs(o) + d.id + h) % 3 <> 0) s;

-- patients arrive gradually over the last 60 days (a clinic grows), they do not all start on day one
DELETE FROM appointments WHERE starts_at < ((current_date - 60 + patient_id * 2)::timestamp AT TIME ZONE 'Asia/Dubai');
UPDATE appointments SET id = 1 WHERE id = (SELECT min(id) FROM appointments);   -- demo ids start at 1
UPDATE patients p SET first_visit = x.f, last_visit = x.l, status = 'active' FROM
 (SELECT patient_id, min(starts_at)::date f, max(starts_at)::date l FROM appointments WHERE status = 'attended' GROUP BY 1) x
 WHERE x.patient_id = p.id;
UPDATE patients p SET no_show_count = (SELECT count(*) FROM appointments a WHERE a.patient_id = p.id AND a.status = 'no_show');
UPDATE patients SET status = 'dormant', first_visit = current_date - 300, last_visit = current_date - 150 WHERE id IN (31,32,33);

INSERT INTO identities(patient_id, channel, external_id) SELECT id, 'whatsapp', phone FROM patients;
INSERT INTO conversations(patient_id, channel, mode, last_inbound_at, no_booking_reason) VALUES
 (34,'whatsapp','bot', now() - interval '3 hours', 'price'), (35,'instagram','bot', now() - interval '1 day', 'thinking'),
 (36,'whatsapp','staff', now() - interval '20 minutes', NULL);
INSERT INTO messages(conversation_id, channel, external_id, direction, sender, body) VALUES
 (1,'whatsapp','seed-1','in','patient','كم سعر التبييض؟'), (1,'whatsapp','seed-2','out','bot','سعر التبييض 900 درهم. هل أعرض عليك مواعيد؟'),
 (2,'instagram','seed-3','in','patient','سأفكر وأرجع لكم'), (3,'whatsapp','seed-4','in','patient','عندي شكوى بخصوص موعد أمس');
-- Coherent history: only a patient's FIRST visit comes from a channel, later ones are follow-ups booked after a visit.
WITH f AS (SELECT id, row_number() OVER (PARTITION BY patient_id ORDER BY starts_at) rn FROM appointments)
UPDATE appointments a SET source = CASE WHEN f.rn > 1 THEN 'followup' ELSE (ARRAY['bot','phone','walk_in','bot','phone'])[1 + a.patient_id % 5] END,
  created_at = LEAST(now(), a.starts_at - interval '2 days') FROM f WHERE f.id = a.id;
-- every bot booking has its chat: a question, then the assistant's answer a minute later
INSERT INTO conversations(patient_id, channel, last_inbound_at, first_response_at)
  SELECT DISTINCT ON (patient_id) patient_id, 'whatsapp', created_at - interval '1 hour', created_at - interval '59 minutes' FROM appointments WHERE source = 'bot' ORDER BY patient_id, starts_at
  ON CONFLICT DO NOTHING;
INSERT INTO messages(conversation_id, channel, external_id, direction, sender, body, created_at)
  SELECT id, 'whatsapp', 'seed-in-' || id, 'in', 'patient', 'أريد حجز موعد', last_inbound_at FROM conversations WHERE id > 3
  UNION ALL SELECT id, 'whatsapp', 'seed-out-' || id, 'out', 'bot', 'أهلاً بك، أي وقت يناسبك؟', first_response_at FROM conversations WHERE id > 3;
INSERT INTO tasks(type, patient_id, due_at, dedupe_key, assigned_to, note)
 VALUES ('call', 35, now() + interval '1 day', 'seed-call-35', 3, 'طلب التواصل لاحقاً');
INSERT INTO alerts(kind, patient_id, conversation_id) VALUES ('complaint', 36, 3);
INSERT INTO waitlist(patient_id, service_id, doctor_id, wanted) VALUES
 (34,5,1, tstzrange(now(), now() + interval '14 days')), (21,8,3, tstzrange(now(), now() + interval '7 days'));
INSERT INTO treatment_plans(patient_id, doctor_id, title) VALUES (1,1,'زراعة ضرس'), (13,2,'تقويم');
INSERT INTO plan_steps VALUES (1,1,4,current_date - 40, now() - interval '40 days'), (1,2,3,current_date - 10, NULL),
 (2,1,6,current_date + 20, NULL);
INSERT INTO packages(patient_id, service_id, total, used, expires_on) VALUES (21,7,6,4,current_date + 20), (22,7,8,2,current_date + 90);
INSERT INTO reviews(source, patient_id, rating, body) VALUES ('google',NULL,5,'تجربة ممتازة (تجريبي)'),
 ('google',NULL,2,'انتظرت طويلاً (تجريبي)'), ('private',2,5,'شكراً (تجريبي)'), ('private',5,1,'لم أرتح (تجريبي)');
INSERT INTO offers(title, terms, starts, ends, segment, approved_by) VALUES
 ('خصم على التنظيف','عرض تجريبي، مرة واحدة لكل مريض', current_date, current_date + 30, '{"status":["dormant"]}', 2);
UPDATE templates SET approved = true;   -- demo only: a real clinic needs Meta approval
-- Demo texts only. A real clinic must write and approve its own medical instructions.
INSERT INTO kb_docs(title, body, kind, service_id, approved) VALUES
 ('تعليمات بعد الخلع', E'اضغط على الشاش لمدة 30 دقيقة بعد الخلع.\n\nتجنب المضمضة القوية والشفاطة في اليوم الأول.\n\nإذا استمر النزيف اتصل بالعيادة.', 'aftercare', 3, true),
 ('تعليمات بعد البوتوكس', E'لا تدلك منطقة الحقن.\n\nتجنب الاستلقاء لمدة أربع ساعات.', 'aftercare', 8, true),
 ('سياسة الإلغاء', 'يرجى إبلاغنا بالإلغاء أو التأجيل قبل 24 ساعة من الموعد.', 'policy', NULL, true),
 ('أسئلة التبييض', E'جلسة التبييض تتم داخل العيادة بإشراف الطبيب.\n\nقد تظهر حساسية مؤقتة، والنتيجة تختلف من شخص لآخر.', 'faq', 5, true),
 ('تحضير جلسة الليزر', E'احلق المنطقة قبل جلسة الليزر بيوم.\n\nتجنب التعرض للشمس قبل الجلسة.', 'pre_care', 7, true),
 ('مسودة غير معتمدة', 'مسودة عن التقسيط لم يعتمدها المدير بعد.', 'policy', NULL, false);
INSERT INTO media(service_id, patient_id, path, consent_on_file, medically_approved, approved_by, approved_at, disclaimer) VALUES
 (5, 2, 'demo/whitening-1.jpg', true, true, 2, now(), 'صورة توضيحية تجريبية. النتائج تختلف.'),
 (9, 24, 'demo/filler-1.jpg', true, false, NULL, NULL, 'غير معتمدة');
COMMIT;
