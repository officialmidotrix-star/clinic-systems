-- templates get a numeric id so the dashboard can edit a row
ALTER TABLE templates ADD COLUMN id serial UNIQUE;
