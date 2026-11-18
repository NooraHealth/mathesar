#!/bin/bash
# End-to-end check of the audit trail against the local stack.
#
# Run it once after `docker compose up -d --build` on a fresh volume. It
# creates an admin and two users (alice and bob) who share one PostgreSQL
# role, makes edits as each of them, and prints the audit log. The log should
# name alice and bob separately even though both connect as `editor`.
#
# To start over: docker compose down -v && docker compose up -d --build
set -euo pipefail
cd "$(dirname "$0")"

URL=http://localhost:8010
DB=noora_mathesar_local_db
APP=noora_mathesar_local

until curl -sf -o /dev/null "$URL/healthz/ready/"; do sleep 2; done

rpc() {
  curl -sf -u "$1:password" -H 'Content-Type: application/json' "$URL/api/rpc/v0/" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":$3}" >/dev/null
}
sql() { docker exec "$DB" psql -U mathesar -d noora_sample "$@"; }

echo "Creating users admin, alice, and bob (password: password)"
docker exec -e DJANGO_SUPERUSER_PASSWORD=password "$APP" \
  python manage.py createsuperuser --noinput --username admin --email admin@example.com
rpc admin databases.setup.connect_existing \
  '{"host":"db","port":5432,"database":"noora_sample","role":"mathesar","password":"mathesar"}'
docker exec -i "$APP" python manage.py shell <<'PY'
from mathesar.models.users import User
from mathesar.models.base import ConfiguredRole, UserDatabaseRoleMap, Database, Server
db = Database.objects.get(name='noora_sample')
srv = db.server
editor = ConfiguredRole.objects.create(name='editor', server=srv, password='editor')
for name in ['alice', 'bob']:
    user = User.objects.create_user(username=name, password='password')
    UserDatabaseRoleMap.objects.create(
        user=user, database=db, configured_role=editor, server=srv
    )
PY

OID=$(sql -tAc "SELECT 'public.facilities'::regclass::oid")
DBID=1

echo "Making edits"
rpc alice records.patch "{\"record_def\":{\"2\":\"District Hospital A (renamed)\"},\"record_id\":1,\"table_oid\":$OID,\"database_id\":$DBID}"
rpc bob records.add "{\"record_def\":{\"2\":\"PHC Mandya\",\"3\":\"Karnataka\"},\"table_oid\":$OID,\"database_id\":$DBID}"
rpc admin records.delete "{\"record_ids\":[2],\"table_oid\":$OID,\"database_id\":$DBID}"
docker exec -e PGPASSWORD=editor "$DB" psql -q -h localhost -U editor -d noora_sample \
  -c "UPDATE public.facilities SET active = false WHERE id = 1"

echo "Audit log:"
sql -c "
SELECT id, mathesar_user, db_role, operation, changed_columns,
       old_row ->> 'name' AS old_name, new_row ->> 'name' AS new_name
FROM audit.record_changes ORDER BY id"

echo "Expect: alice UPDATE, bob INSERT, admin DELETE, and an UPDATE with no"
echo "mathesar_user (made directly in SQL as editor)."
