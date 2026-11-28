#!/usr/bin/env bash
# Proves a backup is a real backup. Dumps a database, restores it into a scratch database and checks that nothing was lost
# or loosened on the way: row counts, money totals, triggers, row level security, grants and the analytics rollups.
#   PGHOST=... PGUSER=... PGPASSWORD=... scripts/backup-restore-drill.sh SOURCE_DB [SCRATCH_DB]
# Run it against a staging copy or a restored Supabase backup, never with a scratch name that matters: SCRATCH_DB is dropped first.
# Exits 0 only when every check passes. Prints the time the dump and the restore took, which is the real recovery time to plan around.
set -euo pipefail

SRC="${1:?usage: backup-restore-drill.sh SOURCE_DB [SCRATCH_DB]}"
DST="${2:-${SRC}_restore_drill}"
[ "$SRC" != "$DST" ] || { echo "source and scratch must differ"; exit 2; }
FILE="$(mktemp -t easymeds-drill-XXXXXX.dump)"
trap 'rm -f "$FILE"' EXIT
fail=0
ok()  { echo "  ok    $1"; }
bad() { echo "  FAIL  $1"; fail=1; }

q() { psql -X -At -d "$1" -c "$2"; }

echo "1. Dump $SRC"
s=$(date +%s); pg_dump -Fc --no-owner -d "$SRC" -f "$FILE"; echo "   took $(( $(date +%s) - s ))s, $(du -h "$FILE" | cut -f1)"

echo "2. Restore into $DST"
psql -X -q -d postgres -c "DROP DATABASE IF EXISTS \"$DST\"" -c "CREATE DATABASE \"$DST\""
s=$(date +%s); pg_restore --no-owner -d "$DST" "$FILE" 2>/dev/null || true; echo "   took $(( $(date +%s) - s ))s"

echo "3. Compare"
tables=$(q "$SRC" "SELECT table_name FROM information_schema.tables WHERE table_schema='public' AND table_type='BASE TABLE' ORDER BY 1")
for t in $tables; do
  a=$(q "$SRC" "SELECT count(*) FROM public.\"$t\""); b=$(q "$DST" "SELECT count(*) FROM public.\"$t\"" 2>/dev/null || echo missing)
  [ "$a" = "$b" ] && ok "$t rows $a" || bad "$t rows source $a restored $b"
done

money="SELECT COALESCE(sum(amount_kobo),0) FROM wallet_ledger"
a=$(q "$SRC" "$money"); b=$(q "$DST" "$money")
[ "$a" = "$b" ] && ok "wallet ledger total $a kobo" || bad "wallet ledger total source $a restored $b"
coins="SELECT COALESCE(sum(coins),0) FROM loyalty_ledger"
a=$(q "$SRC" "$coins"); b=$(q "$DST" "$coins")
[ "$a" = "$b" ] && ok "loyalty ledger total $a coins" || bad "loyalty ledger total source $a restored $b"

trg="SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal"
a=$(q "$SRC" "$trg"); b=$(q "$DST" "$trg")
[ "$a" = "$b" ] && ok "triggers $a (append-only guards included)" || bad "triggers source $a restored $b"

rls="SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r' AND NOT c.relrowsecurity"
[ "$(q "$DST" "$rls")" = "0" ] && ok "row level security on for every table" || bad "a restored table has row level security off"

open="SELECT count(*) FROM information_schema.role_table_grants WHERE table_schema='public' AND grantee IN ('anon','authenticated','PUBLIC')"
[ "$(q "$DST" "$open")" = "0" ] && ok "no table grants for anon or authenticated" || bad "restored database grants tables to anon or authenticated"

# The restored ledger must still refuse edits.
if psql -X -q -d "$DST" -c "UPDATE wallet_ledger SET amount_kobo = amount_kobo WHERE ctid = (SELECT ctid FROM wallet_ledger LIMIT 1)" >/dev/null 2>&1; then
  bad "restored wallet ledger accepted an update"
else ok "restored wallet ledger is still append-only"; fi

drift=$(q "$DST" "SELECT analytics_reconcile(DATE '2020-01-01', lagos_day(now()))")
[ "$drift" = '{"daily": 0, "yearly": 0, "monthly": 0}' ] && ok "analytics rollups agree with the source tables" || bad "analytics drift after restore: $drift"

psql -X -q -d postgres -c "DROP DATABASE \"$DST\""
[ "$fail" = 0 ] && echo "DRILL PASSED" || { echo "DRILL FAILED"; exit 1; }
