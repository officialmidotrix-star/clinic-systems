\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
CREATE FUNCTION t(name text, ok boolean) RETURNS text LANGUAGE plpgsql AS $$
BEGIN IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %', name; END IF; RETURN 'PASS ' || name; END $$;
CREATE FUNCTION denied(q text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN EXECUTE q; RETURN false; EXCEPTION WHEN insufficient_privilege THEN RETURN true; END $$;
