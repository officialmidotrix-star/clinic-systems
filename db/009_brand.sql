-- What the login screen may show before anyone signs in: name, colour, logo. Nothing else.
CREATE FUNCTION public_brand() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object('name', coalesce(value->>'name', 'العيادة'),
    'color', CASE WHEN value->>'color' ~ '^#[0-9a-fA-F]{6}$' THEN value->>'color' ELSE '#0f766e' END,
    'logo', CASE WHEN value->>'logo' ~ '^data:image/(png|jpeg|webp);base64,' THEN value->>'logo' END)
  FROM settings WHERE key = 'clinic' $$;
REVOKE ALL ON FUNCTION public_brand() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public_brand() TO dashboard_login;
