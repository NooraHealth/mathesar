-- Noora Health audit trail for databases that Mathesar edits.
--
-- Records every insert, update, delete, and truncate on the tables you turn
-- tracking on for, with who made the change and the row before and after.
--
-- Run this once per user database, as a role that Mathesar users don't sign
-- in as (for example, the database owner or a dedicated audit_owner role).
-- That role owns the audit table, so Mathesar users can't change or delete
-- audit rows. The script is safe to run again.
--
-- Who made the change:
--   * mathesar_user / mathesar_user_id: set by the Noora patch to Mathesar
--     (db/connection.py, set_audit_identity). Empty for changes made outside
--     Mathesar.
--   * db_role: the PostgreSQL role that signed in. Always present.
--
-- See noora/audit/README.md for how to turn tracking on and read the log.

BEGIN;

CREATE SCHEMA IF NOT EXISTS audit;

CREATE TABLE IF NOT EXISTS audit.record_changes (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  transaction_id bigint NOT NULL DEFAULT txid_current(),
  mathesar_user text,
  mathesar_user_id integer,
  db_role text NOT NULL,
  table_oid oid NOT NULL,
  table_schema text NOT NULL,
  table_name text NOT NULL,
  operation text NOT NULL
    CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')),
  old_row jsonb,
  new_row jsonb,
  changed_columns text[]
);

COMMENT ON TABLE audit.record_changes IS
  'One row per changed record in tables with audit tracking turned on. '
  'Written only by audit.log_change(); see noora/audit/README.md.';

CREATE INDEX IF NOT EXISTS record_changes_table_time_idx
  ON audit.record_changes (table_oid, changed_at);
CREATE INDEX IF NOT EXISTS record_changes_time_idx
  ON audit.record_changes (changed_at);
CREATE INDEX IF NOT EXISTS record_changes_user_time_idx
  ON audit.record_changes (mathesar_user, changed_at);


-- The trigger function. It runs as the owner of this script (SECURITY
-- DEFINER), so it can write to audit.record_changes even though the roles
-- Mathesar connects as can't. Inside it, current_user is the owner, so the
-- signed-in role comes from session_user.
CREATE OR REPLACE FUNCTION audit.log_change() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_changed text[];
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    v_old := to_jsonb(OLD);
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    v_new := to_jsonb(NEW);
  END IF;

  IF TG_OP = 'UPDATE' THEN
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(v_new) AS n
    WHERE n.value IS DISTINCT FROM v_old -> n.key;
    -- Skip updates that didn't change anything.
    IF v_changed IS NULL THEN
      RETURN NULL;
    END IF;
  END IF;

  INSERT INTO audit.record_changes (
    mathesar_user, mathesar_user_id, db_role,
    table_oid, table_schema, table_name,
    operation, old_row, new_row, changed_columns
  ) VALUES (
    nullif(current_setting('mathesar.user', true), ''),
    nullif(current_setting('mathesar.user_id', true), '')::integer,
    session_user,
    TG_RELID, TG_TABLE_SCHEMA, TG_TABLE_NAME,
    TG_OP, v_old, v_new, v_changed
  );
  RETURN NULL;
END;
$$;


-- Turn tracking on for one table. Safe to run again.
CREATE OR REPLACE FUNCTION audit.enable_tracking(target regclass) RETURNS void
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  EXECUTE format('DROP TRIGGER IF EXISTS noora_audit_row ON %s', target);
  EXECUTE format(
    'CREATE TRIGGER noora_audit_row'
    ' AFTER INSERT OR UPDATE OR DELETE ON %s'
    ' FOR EACH ROW EXECUTE FUNCTION audit.log_change()',
    target
  );
  EXECUTE format('DROP TRIGGER IF EXISTS noora_audit_truncate ON %s', target);
  EXECUTE format(
    'CREATE TRIGGER noora_audit_truncate'
    ' AFTER TRUNCATE ON %s'
    ' FOR EACH STATEMENT EXECUTE FUNCTION audit.log_change()',
    target
  );
END;
$$;


-- Turn tracking off for one table. Existing audit rows are kept.
CREATE OR REPLACE FUNCTION audit.disable_tracking(target regclass) RETURNS void
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  EXECUTE format('DROP TRIGGER IF EXISTS noora_audit_row ON %s', target);
  EXECUTE format('DROP TRIGGER IF EXISTS noora_audit_truncate ON %s', target);
END;
$$;


-- Turn tracking on for every ordinary table in a schema. Returns the number
-- of tables. Tables created later need audit.enable_tracking().
CREATE OR REPLACE FUNCTION audit.enable_tracking_for_schema(target_schema text)
RETURNS integer
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  t regclass;
  n integer := 0;
BEGIN
  FOR t IN
    SELECT c.oid::regclass
    FROM pg_class c
    JOIN pg_namespace ns ON ns.oid = c.relnamespace
    WHERE ns.nspname = target_schema
      AND c.relkind IN ('r', 'p')
      AND NOT c.relispartition
  LOOP
    PERFORM audit.enable_tracking(t);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;


-- Which tables have tracking on.
CREATE OR REPLACE VIEW audit.tracked_tables AS
SELECT DISTINCT
  c.oid AS table_oid,
  ns.nspname AS table_schema,
  c.relname AS table_name
FROM pg_trigger tg
JOIN pg_class c ON c.oid = tg.tgrelid
JOIN pg_namespace ns ON ns.oid = c.relnamespace
WHERE tg.tgname = 'noora_audit_row';


-- Permissions. Nobody but the owner can write to the audit table or change
-- what is tracked. To let a role read the log, run:
--   GRANT USAGE ON SCHEMA audit TO <role>;
--   GRANT SELECT ON audit.record_changes, audit.tracked_tables TO <role>;
REVOKE ALL ON SCHEMA audit FROM PUBLIC;
REVOKE ALL ON audit.record_changes FROM PUBLIC;
REVOKE ALL ON audit.tracked_tables FROM PUBLIC;
REVOKE ALL ON FUNCTION audit.log_change() FROM PUBLIC;
REVOKE ALL ON FUNCTION audit.enable_tracking(regclass) FROM PUBLIC;
REVOKE ALL ON FUNCTION audit.disable_tracking(regclass) FROM PUBLIC;
REVOKE ALL ON FUNCTION audit.enable_tracking_for_schema(text) FROM PUBLIC;

COMMIT;
