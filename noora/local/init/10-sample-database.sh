#!/bin/bash
# Creates a sample user database with one table, a shared editor role, and
# the audit trail turned on. Runs once, when the local database volume is new.
set -euo pipefail

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<'SQL'
CREATE ROLE editor LOGIN PASSWORD 'editor';
CREATE DATABASE noora_sample;
SQL

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d noora_sample <<'SQL'
CREATE TABLE public.facilities (
  id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name text NOT NULL,
  state text,
  active boolean NOT NULL DEFAULT true
);
INSERT INTO public.facilities (name, state) VALUES
  ('District Hospital A', 'Karnataka'),
  ('District Hospital B', 'Punjab');

GRANT USAGE ON SCHEMA public TO editor;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.facilities TO editor;
SQL

# Install the audit trail as the database owner and track the sample table.
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d noora_sample -f /audit/audit.sql
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d noora_sample \
  -c "SELECT audit.enable_tracking('public.facilities');"
