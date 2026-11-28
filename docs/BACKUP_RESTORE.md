# Backup and restore

## What protects the data
- **Supabase backups**: daily on paid plans. Turn on **Point in Time Recovery** for production so a bad deploy can be undone to the minute.
- **Append-only ledgers** mean money history is never edited, so a restore never has to reconcile rewritten rows.
- **Storage** (product images, licence documents) is not inside the database dump. Licence documents are private and irreplaceable, so copy the bucket on a schedule (`supabase storage cp` or the S3 API) to a second location.

## The drill
Run the drill monthly, and before launch, against a staging copy of a real backup:

```bash
PGHOST=... PGUSER=postgres PGPASSWORD=... pnpm drill:backup SOURCE_DB
```

It dumps, restores into a scratch database (dropped first and last) and checks: every table's row count, wallet ledger and loyalty ledger totals, trigger count, row level security on everywhere, no grants for `anon` or `authenticated`, the restored ledger still refusing edits, and zero analytics drift. It prints how long the dump and restore took; that is your recovery time, write it in the table below.

| Date | Database size | Dump | Restore | Result | By |
| --- | --- | --- | --- | --- | --- |
| (local test database, 2026-11-27) | 272 KB | 0 s | 0 s | passed | build |

## Restoring production
1. Put the web app in maintenance (stop the API; the jobs stop with it).
2. Restore to a new Supabase project from the backup or PITR point, never over the live one.
3. Run `pnpm drill:backup`-style checks against it (point `SOURCE_DB` at the restored database, or run the compare queries by hand).
4. Run `analytics_reconcile` for the full history; it repairs the rollups if the restore point cut between a payment and its counters.
5. Point the API's `SUPABASE_URL` and keys at the restored project, start it, and watch `/ready`.
6. Payments made at Paystack during the gap: run the payment reconcile job (it re-verifies unpaid checkouts with Paystack) and check Paystack's dashboard for transfers in flight against `withdrawals` in `processing`.

## What a restore cannot know
Money moved at Paystack after the restore point. Treat Paystack's records as the truth for that window and let the reconcile jobs (`expire-payments`, `withdrawal-reconcile`) catch up before reopening.
