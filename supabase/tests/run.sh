#!/usr/bin/env bash
# Applies every migration to a scratch database (with stand-ins for the Supabase-only pieces) and runs rpc.test.sql, settlement.test.sql, loyalty.test.sql, freedelivery.test.sql, analytics.test.sql, storefront.test.sql, location.test.sql, identity.test.sql, adminhide.test.sql, licence.test.sql, productorders.test.sql, ordernotes.test.sql and inventory.test.sql.
# Connection comes from the usual libpq variables: PGHOST, PGPORT, PGUSER, PGPASSWORD. The user must be a superuser
# on a server where it is fine to create and drop the database "easymeds_test". Needs Postgres 15 or newer.
#   PGHOST=localhost PGUSER=postgres PGPASSWORD=postgres ./run.sh
set -euo pipefail
cd "$(dirname "$0")"
DB=easymeds_test
psql -d postgres -v ON_ERROR_STOP=1 -q -c "DROP DATABASE IF EXISTS $DB" -c "CREATE DATABASE $DB"
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f stubs.sql
for f in ../migrations/*.sql; do
  echo "applying $(basename "$f")"
  psql -d "$DB" -v ON_ERROR_STOP=1 -q -f "$f"
done
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f rpc.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f settlement.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f loyalty.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f freedelivery.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f analytics.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f reports.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f storefront.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f location.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f identity.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f adminhide.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f licence.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f productorders.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f ordernotes.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f inventory.test.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -q -f hardening.test.sql
echo "SQL tests passed"
