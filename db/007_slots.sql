-- Why a staff booking is refused, in one code (the dashboard turns it into Arabic)
CREATE FUNCTION slot_problem(doc int, svc int, at timestamptz, skip int DEFAULT NULL) RETURNS text LANGUAGE plpgsql STABLE AS $$
DECLARE s services%ROWTYPE; l timestamp := at AT TIME ZONE clinic_tz(); r tstzrange; room int; dev int;
BEGIN
  SELECT * INTO s FROM services WHERE id = svc;
  IF NOT EXISTS (SELECT 1 FROM doctor_services WHERE doctor_id = doc AND service_id = svc) THEN RETURN 'not_qualified'; END IF;
  r := tstzrange(at, at + make_interval(mins => s.duration_min + s.buffer_min));
  IF EXISTS (SELECT 1 FROM time_off o WHERE (o.doctor_id = doc OR o.doctor_id IS NULL) AND o.during && r) THEN RETURN 'time_off'; END IF;
  IF NOT EXISTS (SELECT 1 FROM working_hours w WHERE w.doctor_id = doc AND w.weekday = extract(dow FROM l)
                 AND l::time >= w.starts AND (l + make_interval(mins => s.duration_min))::time <= w.ends) THEN RETURN 'outside_hours'; END IF;
  SELECT room_id INTO room FROM doctors WHERE id = doc; dev := s.device_id;
  IF EXISTS (SELECT 1 FROM appointments a WHERE a.status <> 'cancelled' AND a.id IS DISTINCT FROM skip AND a.blocked && r
             AND (a.doctor_id = doc OR a.room_id = room OR a.device_id = dev)) THEN RETURN 'taken'; END IF;
  RETURN NULL;
END $$;

-- Every free start time of a day (30 min steps), for one service and optionally one doctor
CREATE FUNCTION free_times(svc int, d date, doc int DEFAULT NULL) RETURNS TABLE(doctor_id int, doctor text, hhmm text) LANGUAGE sql STABLE AS $$
  SELECT ds.doctor_id, dr.name, to_char(g, 'HH24:MI') FROM doctor_services ds JOIN doctors dr ON dr.id = ds.doctor_id AND dr.active
  JOIN working_hours w ON w.doctor_id = dr.id AND w.weekday = extract(dow FROM d)
  CROSS JOIN LATERAL generate_series(d + w.starts, d + w.ends, interval '30 minutes') g
  WHERE ds.service_id = svc AND (doc IS NULL OR ds.doctor_id = doc) AND (g AT TIME ZONE clinic_tz()) > now()
    AND slot_problem(ds.doctor_id, svc, g AT TIME ZONE clinic_tz()) IS NULL
  ORDER BY dr.id, g $$;
