# Noora Health audit trail for Mathesar

This branch adds an audit trail to Mathesar 0.12.0. Every insert, update,
delete, and truncate on a tracked table is written to `audit.record_changes`.
Each row records who made the change, when, and the row before and after.

## How it works

The change has two halves.

1. **Mathesar tells the database who is acting.** Mathesar connects to your
   database as a PostgreSQL role, and several Mathesar users can share one
   role. So the role alone can't tell you who made a change. The patch sets two
   session settings on every connection Mathesar opens for a user:
   `mathesar.user` (the username) and `mathesar.user_id`. Form submissions
   have no signed-in user, so they're labeled `form:<form id>:<form name>`.
2. **A trigger records each change.** `audit.sql` installs a trigger function
   in your database. On a tracked table, the trigger reads
   `mathesar.user`, adds the signed-in PostgreSQL role, and writes one row to
   `audit.record_changes`.

Changes made outside Mathesar, such as direct SQL or a script, are still
recorded. They have an empty `mathesar_user` and show only `db_role`.

## What changed in the code

| File | Change |
|---|---|
| `db/connection.py` | Adds `set_audit_identity()`, which sets `mathesar.user` and `mathesar.user_id` on a connection and commits. |
| `mathesar/models/base.py` | `UserDatabaseRoleMap.connection` and `Form.connection` call `set_audit_identity()`. These are the only two places Mathesar opens connections for users' data edits. |
| `noora/audit/audit.sql` | The audit table, trigger function, and helper functions. You run it on each database you want to audit. Mathesar doesn't run it. |
| `noora/Dockerfile` | Builds the official `mathesar/mathesar:0.12.0` image with the two patched files copied in. |
| `noora/local/` | A local test stack and a smoke test. |

To see the exact code change, run:

```sh
git diff 0.12.0 -- db mathesar
```

### Why the settings are committed straight away

`set_audit_identity()` commits right after setting the values. Some Mathesar
code turns on `autocommit` later on the same connection, and psycopg refuses
that in the middle of a transaction. Committing also means a rolled-back edit
doesn't clear the settings. Each request gets a new connection, so the values
never carry over to another user.

### Why the trigger runs as the owner

The trigger function is `SECURITY DEFINER`, so it runs as the role that
installed `audit.sql`. That lets it write to `audit.record_changes` while the
roles Mathesar connects as have no access to the `audit` schema at all. Those
roles can't read, change, or delete audit rows, and they can't turn tracking
off.

## Try it locally

You need Docker.

1. Start the stack:

   ```sh
   cd noora/local
   docker compose up -d --build
   ```

   This starts PostgreSQL 17 and the patched Mathesar on
   <http://localhost:8010>. The database setup script creates a database
   called `noora_sample` with a `facilities` table, a shared `editor` role, and
   tracking turned on.

2. Run the smoke test:

   ```sh
   ./smoke_test.sh
   ```

   It creates three Mathesar users (`admin`, `alice`, and `bob`, each with
   password `password`). `alice` and `bob` both connect as the `editor` role.
   It then edits the table as each user, plus one direct SQL edit, and prints
   the audit log. You should see four rows, with `alice` and `bob` named
   separately.

3. Try it in the browser. Sign in at <http://localhost:8010> as `alice`, edit
   a cell in **facilities**, and then read the log:

   ```sh
   docker exec noora_mathesar_local_db psql -U mathesar -d noora_sample \
     -c "SELECT changed_at, mathesar_user, operation, changed_columns,
                old_row, new_row
         FROM audit.record_changes ORDER BY id DESC LIMIT 5"
   ```

4. To start over, run `docker compose down -v`, and then run step 1 again.

## Turn on tracking in a database

Run these as a role that Mathesar users don't connect as, such as the
database owner. That role owns the audit data.

```sql
-- Once per database. Safe to run again.
\i noora/audit/audit.sql

-- Track one table.
SELECT audit.enable_tracking('public.facilities');

-- Or track every table in a schema. Tables created later need
-- audit.enable_tracking().
SELECT audit.enable_tracking_for_schema('public');

-- See what is tracked.
SELECT * FROM audit.tracked_tables;

-- Stop tracking a table. Its audit rows are kept.
SELECT audit.disable_tracking('public.facilities');
```

To let a role read the log, for example to browse it in Mathesar:

```sql
GRANT USAGE ON SCHEMA audit TO some_role;
GRANT SELECT ON audit.record_changes, audit.tracked_tables TO some_role;
```

## Read the log

```sql
-- History of one record.
SELECT changed_at, mathesar_user, db_role, operation, changed_columns,
       old_row, new_row
FROM audit.record_changes
WHERE table_oid = 'public.facilities'::regclass
  AND coalesce(new_row, old_row) ->> 'id' = '1'
ORDER BY changed_at;

-- Everything one person did in the last week.
SELECT changed_at, table_schema, table_name, operation, changed_columns
FROM audit.record_changes
WHERE mathesar_user = 'alice'
  AND changed_at > now() - interval '7 days'
ORDER BY changed_at DESC;
```

## Columns in `audit.record_changes`

| Column | Meaning |
|---|---|
| `changed_at` | When the row changed. |
| `transaction_id` | Groups changes made in the same transaction. |
| `mathesar_user`, `mathesar_user_id` | The Mathesar user, or `form:<id>:<name>`. Empty for changes made outside Mathesar. |
| `db_role` | The PostgreSQL role that signed in. |
| `table_oid`, `table_schema`, `table_name` | The table. The name is as it was at the time; use `table_oid` to follow a table across renames. |
| `operation` | `INSERT`, `UPDATE`, `DELETE`, or `TRUNCATE`. |
| `old_row`, `new_row` | The full row before and after, as JSON. |
| `changed_columns` | For updates, the columns whose values changed. |

## Limits

- **Updates that change nothing aren't recorded.** If an edit leaves every
  value the same, no audit row is written.
- **Truncate records no row data.** It logs that the table was emptied, and by
  whom.
- **Structure changes aren't recorded.** Adding, renaming, or dropping
  columns or tables isn't captured. Dropping a tracked table keeps its audit
  rows.
- **Mathesar's own settings aren't covered.** Explorations, forms, users, and
  permissions live in Mathesar's internal database, not your data database.
- **`mathesar_user` can be faked through direct SQL.** Anyone with a direct
  SQL connection can set `mathesar.user` themselves. Edits made through the
  Mathesar interface can't, because Mathesar sets it on the server.
  `db_role` can't be faked.
- **Every Mathesar user can see that the `audit` schema exists.** Its name
  and the `record_changes` table appear in Mathesar's lists, because Mathesar
  reads them from the PostgreSQL catalog. A user without access gets a
  "permission denied" error when they try to open the records.
- **The log grows without limit.** Plan a retention job, such as deleting rows
  older than a set age, if the tracked tables change often.

## Moving to a new Mathesar release

1. Fetch the new release tag from `upstream`.
2. Rebase or cherry-pick this branch's commits onto it.
3. Change the `FROM` tag in `noora/Dockerfile` to match.
4. Run the local stack and smoke test again.

The patch touches only two short functions, so conflicts should be rare.
