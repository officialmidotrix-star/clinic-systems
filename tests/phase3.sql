\ir helpers.sql
SELECT t('demo history: bot bookings never exceed inquiries (30 days)', (SELECT count(*) FROM appointments WHERE source = 'bot' AND created_at > now() - interval '30 days') <= (SELECT count(*) FROM conversations WHERE last_inbound_at > now() - interval '30 days'));
SELECT t('demo history: no booking is dated after its visit', NOT EXISTS (SELECT 1 FROM appointments WHERE created_at > starts_at));
SELECT t('demo hours are 09:00-17:00 with Friday off', (SELECT count(*) FROM working_hours WHERE weekday = 5) = 0 AND (SELECT min(starts) FROM working_hours) = '09:00' AND (SELECT max(ends) FROM working_hours) = '17:00');
UPDATE settings SET value = value || '{"graph_url":"http://x","whatsapp_phone_number_id":"1"}' WHERE key = 'channels';
CREATE FUNCTION slot(i int) RETURNS jsonb LANGUAGE sql AS $$ SELECT tool_slots('{"service_id":1}')->i $$;
CREATE TABLE s AS SELECT slot(0) a, slot(1) b;
CREATE TABLE r AS SELECT tool_book(jsonb_build_object('patient_id',34,'service_id',1,'doctor_id',a->'doctor_id','start',a->>'start')) j FROM s;
SELECT t('book a real slot', (j->>'ok')::boolean) FROM r;
SELECT t('same slot for another patient refused', tool_book(jsonb_build_object('patient_id',35,'service_id',1,'doctor_id',a->'doctor_id','start',a->>'start'))->>'reason' = 'slot_not_available') FROM s;
SELECT t('retry of same booking is not duplicated', tool_book(jsonb_build_object('patient_id',34,'service_id',1,'doctor_id',a->'doctor_id','start',a->>'start'))->>'already' = 'true') FROM s;
SELECT t('confirm', tool_change(jsonb_build_object('patient_id',34,'appointment_id',j->'appointment_id','action','confirm'))->>'ok' = 'true') FROM r;
SELECT t('reschedule', tool_change(jsonb_build_object('patient_id',34,'appointment_id',j->'appointment_id','action','reschedule',
  'start', x->>'start', 'doctor_id', x->'doctor_id'))->>'ok' = 'true') FROM r, (SELECT tool_slots('{"service_id":1}')->2 x) y;
SELECT t('reschedule moved the room with the doctor', (SELECT a.room_id = d.room_id FROM appointments a JOIN doctors d ON d.id = a.doctor_id, r WHERE a.id = (r.j->>'appointment_id')::int));
SELECT t('cancel', tool_change(jsonb_build_object('patient_id',34,'appointment_id',j->'appointment_id','action','cancel'))->>'ok' = 'true') FROM r;
SELECT tool_book(jsonb_build_object('patient_id',34,'conversation_id',1,'service_id',1,'doctor_id',x->'doctor_id','start',x->>'start'))
  FROM (SELECT tool_slots('{"service_id":1}')->0 x) y \g /dev/null
SELECT t('confirmation text comes from the database', (SELECT pending_media->0->>'text' LIKE 'تأكيد الموعد:%' FROM conversations WHERE id = 1));
SELECT t('slots on a Friday: none', tool_slots(jsonb_build_object('service_id',1,'date',
  (current_date + ((5 - extract(dow FROM current_date)::int + 7) % 7 + 7))::text)) = '[]');
SELECT t('outcome + callback task', tool_outcome(jsonb_build_object('patient_id',35,'conversation_id',2,'reason','thinking',
  'callback_at', to_char(now() + interval '3 days','YYYY-MM-DD"T"HH24:MI')))->>'call_scheduled' = 'true');
SELECT t('reason stored', (SELECT no_booking_reason = 'thinking' FROM conversations WHERE id = 2));
SELECT t('handoff accepted', tool_handoff('{"patient_id":35,"conversation_id":2}')->>'ok' = 'true');
SELECT t('handoff switched to staff', (SELECT mode='staff' FROM conversations WHERE id=2));
SELECT t('no media URL configured: nothing sent', tool_examples('{"conversation_id":1,"service_id":5}')->>'images_will_be_sent' = '0');
SELECT t('emergency words', is_emergency('عندي تورّم') AND is_emergency('خدي وارم') AND is_emergency('I have severe pain') AND is_emergency('فيه دم'));
SELECT t('no false alarm', NOT is_emergency('موعدي في رمضان') AND NOT is_emergency('أنا من الدمام') AND NOT is_emergency('كم سعر الحشوة'));
SELECT t('language switch', detect_lang('مرحبا', 'en') = 'ar' AND detect_lang('how much is it', 'ar') = 'en' AND detect_lang('ok', 'ar') = 'ar' AND detect_lang('123', 'en') = 'en');
INSERT INTO identities VALUES (34, 'instagram', 'ig34');
INSERT INTO conversations(patient_id, channel, last_inbound_at) VALUES (34, 'instagram', now() - interval '2 days');
SELECT t('Instagram after 24h: bot blocked', prepare_send('{"patient_id":34,"channel":"instagram","category":"reply","text":"x"}')->>'reason' = 'window_closed');
SELECT t('Instagram after 24h: staff uses human agent tag', prepare_send('{"patient_id":34,"channel":"instagram","category":"reply","sender":"staff","text":"x"}')->'body'->>'tag' = 'HUMAN_AGENT');
