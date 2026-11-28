# Security review (Phase 7)

What was checked, how, and what is still on you. "Test" names the automated check that fails if it regresses.

## Access to data
| Area | State | Test |
| --- | --- | --- |
| Row level security | On for every table in `public`. No policies, so only the service role reaches data. | `hardening.test.sql` 1 |
| Browser roles | `anon` and `authenticated` hold no grants on tables, views, sequences or functions. A review pass found trigger and helper functions that still carried the default execute grant; `20261201000003_lockdown.sql` revokes them and turns the defaults off for future objects. | `hardening.test.sql` 2 |
| Views | All `security_invoker`, so they never widen access. | `hardening.test.sql` 3 |
| Function rights | No `SECURITY DEFINER` functions. | `hardening.test.sql` 4 |
| Append-only records | Audit log, settings versions, payment events, wallet ledger, withdrawal items and loyalty ledger refuse UPDATE and DELETE even for the API's own role. | `hardening.test.sql` 5 |
| Money type | Every `*_kobo` column is `bigint`. | `hardening.test.sql` 6 |

## API
- **Authorisation**: every route has an explicit guard (`authenticate`, `requireRole`, `requireAdmin(permission)`). A wholesaler's analytics scope is always their own id from the session, never a request parameter. Admin permissions are one map in `shared/permissions/roles.ts` (tests in `roles.test.ts`). Reopening a closed report is super admin only, checked in the API and again by the database call.
- **Rate limits**: 300/min per IP globally, tighter on sign-in (8/min), registration (10/h), password reset (5/h), checkout (10/min), withdrawals (6/min), bank lookups (20/min), reports (20/h per IP and 10/day per person in SQL). The Paystack webhook is exempt and protected by signature instead.
- **Input**: zod on every body and query, plain-text sanitising on free text, 1 MB body limit.
- **Secrets in logs**: cookies, authorization, Paystack signature, `set-cookie`, passwords, tokens, account and licence numbers are redacted (`hardening.test.ts`).
- **Tracing**: every response carries `x-request-id`. A caller supplied id is kept only if it is a short plain token, so it cannot forge log lines.
- **Start-up**: in production the server refuses to start with a missing or test Paystack key, a non-https or localhost `WEB_ORIGIN`, no `COOKIE_DOMAIN`, or a non-live Paystack address (`production-checks.test.ts`).
- **Shutdown**: SIGTERM stops the jobs, lets in-flight requests finish, then exits; forced exit after 15 s. Every job and money step is repeat-safe, so a forced exit loses nothing.
- **Readiness**: `/health` is liveness. `/ready` checks the database and that the settings, analytics and reports tables exist, returning 503 otherwise, so a half-migrated release is never put in rotation.

## Money
Verified by the existing suites: amounts are re-checked in SQL against the stored settings snapshot; a payment with a wrong amount credits nothing; webhook, return visit and job can all apply the same outcome safely; withdrawals lock the ledger; free delivery and loyalty discounts are re-validated by `checkout_create` (`delivery_changed`, `tier_changed`). The analytics rollups are reporting only and never feed a payout. A nightly job reconciles them against the source tables.

## Web app
Security headers (CSP, frame-ancestors, referrer, permissions, nosniff, HSTS) are set in `frontend/next.config.ts`. The CSP allows the API origin and Paystack. Check it in a browser console on staging after any new third-party script.

## Not covered here, do before launch
1. Penetration test of the live deployment by someone who did not write it.
2. Supabase: enable MFA on the dashboard accounts, restrict database network access, turn on Point in Time Recovery (see `BACKUP_RESTORE.md`).
3. A real SMTP provider for reset emails (the default sender is rate limited).
4. Rotate the service role key and Paystack secret once after the team's final staging session.
5. Review who holds `super_admin`. Finance and support have narrower permissions on purpose.
