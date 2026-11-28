# Launch checklist

Tick every line on staging, then again on production.

## Environment
- [ ] `NODE_ENV=production`. The server refuses to start if the Paystack key, `WEB_ORIGIN`, `COOKIE_DOMAIN` or Paystack address are wrong.
- [ ] All migrations applied (`supabase db push`), including `20261201000003_lockdown.sql`. `/ready` returns `{ "ok": true }`.
- [ ] `RUN_JOBS=true` on exactly one API instance (or several: every job is repeat-safe and takes row locks).
- [ ] Supabase: Email sign in on, reset redirect URL added, real SMTP configured, PITR on, dashboard MFA on.
- [ ] Paystack: live keys, webhook URL `https://API/webhooks/paystack`, a live transfer recipient test with the smallest real amount.
- [ ] `pnpm seed:admin` run once; seed password changed on first sign-in.

## Platform settings (super admin, Settings)
- [ ] Fees, delivery fee, hold hours, coins per naira, loyalty tiers, free delivery coins (blank = off).

## Tests to run on the release candidate
- [ ] Backend: `pnpm typecheck && pnpm test && pnpm test:sql`.
- [ ] Frontend: `pnpm typecheck && pnpm build`.
- [ ] `pnpm drill:backup` against a staging copy. Record the times in `BACKUP_RESTORE.md`.
- [ ] `pnpm load-test --base https://staging-api... --seconds 120 --concurrency 40` passes (p95 under 800 ms, errors under 1%). Run it from more than one IP or expect 429s.
- [ ] Browser pass on a phone and a laptop: register buyer, register wholesaler, verify both as admin, upload a drug, buy it with a test card, see the order and the wallet, withdraw, report a seller, work the report as support.
- [ ] Analytics: numbers on `/wholesaler/analytics` and `/admin/analytics` match a hand count for the day.

## After go live (first week)
- [ ] Watch logs for `analytics drift repaired`. It should be rare; a pattern means a trigger and a source disagree.
- [ ] Watch `/ready`, 5xx rate, and `withdrawals` stuck in `processing`.
- [ ] Review the open reports queue daily.
