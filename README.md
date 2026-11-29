# Easy Meds API

Fastify + TypeScript API on Supabase. It is the only service that talks to Supabase (database, Auth and Storage) and Paystack.

## Run it

```bash
cp .env.example .env      # fill the three SUPABASE_* values and WEB_ORIGIN
pnpm install
npx supabase init         # once, creates supabase/config.toml next to the migrations
npx supabase link --project-ref YOUR-REF
npx supabase db push      # applies supabase/migrations/*.sql in order
pnpm seed:admin           # creates the first super admin in Supabase Auth and the users table
pnpm dev
pnpm test                 # unit tests for pure logic
pnpm test:sql             # migrations and SQL functions against a scratch Postgres (see below)
pnpm typecheck
pnpm seed:categories      # adds the starting categories; safe to run again
```

### Production settings (`--prod`)

`pnpm dev`, `pnpm build` and `pnpm start` read `.env`. Add `--prod` and they read `.env.prod` instead, and nothing else:

```bash
cp .env.prod.example .env.prod   # once, then fill it in (it is gitignored)
pnpm dev --prod
pnpm build --prod
pnpm start --prod
```

- Values in `.env.prod` win over anything already set in your shell. Any setting the API knows about that `.env.prod` leaves out is dropped, so it uses the code default.
- `pnpm build --prod` compiles, then checks `.env.prod` against the same rules the server uses at start-up (the schema in `src/config/env.ts` and `production-checks.ts`). A missing key or a test Paystack key fails the build.
- `pnpm start --prod` runs with `NODE_ENV=production` unless `.env.prod` sets it.
- `pnpm dev --prod` uses your live database and Paystack account. Set `RUN_JOBS=false` in `.env.prod` if you run it on your own machine.
- The `seed:*`, `backfill:auth` and `dev:paystack` scripts still read `.env`.

## How Supabase is used

| Part | How |
| --- | --- |
| Database | `supabase-js` with the service role key. Simple reads and writes use the query builder. Joins and aggregates are views (`*_v`). Anything that must change several rows together or lock a row is a SQL function called with `supabase.rpc()`. |
| Auth | Supabase Auth owns passwords, sessions and reset emails. The API sets the Supabase access and refresh tokens as httpOnly cookies (`em_at`, `em_rt`) and verifies them on each request, then reads `users` for role and status. Blocking a user also bans them in Supabase Auth. |
| Storage | Licence documents go to the private `verification-documents` bucket (PDF, JPG, PNG or WebP, 5 MB). `POST /uploads/verification-document` returns a single-use upload URL; every read is a 5-minute signed link from the API, to the owner or a reviewer. Product images go to the public `product-images` bucket. `POST /uploads/product-image` returns a single-use signed upload URL; the browser PUTs the file bytes to it. The bucket enforces 2 MB and JPEG, PNG or WebP. |
| Safety | RLS is on for every table with no policies, and `anon` and `authenticated` have no grants on tables, views or functions. Only `service_role` can reach them. |

The SQL functions (`supabase/migrations/20261124000003_rpc_functions.sql`) are `register_account`, `verification_resubmit` (old number-based path, no longer called), `verification_add_document`, `verification_decide`, `admin_set_status`, `settings_publish`, `category_create`, `category_update`, `product_create`, `product_update`, `catalog_search`, `checkout_create`, `payment_apply_outcome`. The API decides what is allowed (pricing, transition tables, validation) and the functions re-check state under a lock.

### Supabase dashboard setup

1. Authentication > Sign In / Providers > Email: allow email sign in. Email confirmation is not required (the API creates users already confirmed).
2. Authentication > URL Configuration: add `WEB_ORIGIN/reset-password` to the redirect URLs.
3. Authentication > Emails > Reset password: use this link so the API can verify the token itself:
   `<a href="{{ .RedirectTo }}?token_hash={{ .TokenHash }}&type=recovery">Reset password</a>`
   The web app's reset page must POST `{ token: <token_hash>, password }` to `/auth/reset-password/confirm`. That page is not built yet.
4. Project Settings > Auth > SMTP: set a real SMTP provider before launch. The built-in sender is limited to a few emails an hour.
5. Optional: Authentication > Sessions, to set the access token lifetime.

### Moving an existing database

Fresh project: just `supabase db push`. If you already applied the old `migrations/001` to `003` with the old runner, mark them as applied first so the CLI does not rerun them:
`supabase migration repair --status applied 20261120000001 20261121000001 20261122000001`
then `supabase db push`, then `pnpm backfill:auth` to carry existing users into Supabase Auth with their old password hashes, then run `ALTER TABLE users VALIDATE CONSTRAINT users_auth_fk;` in the SQL editor. Images already stored elsewhere must be copied into the `product-images` bucket under the same keys.

### SQL tests

`pnpm test:sql` creates a scratch database named `easymeds_test` on the Postgres that the usual `PGHOST`, `PGPORT`, `PGUSER` and `PGPASSWORD` variables point at, applies every migration (with small stand-ins for the Supabase-only schemas, in `supabase/tests/stubs.sql`) and runs `supabase/tests/rpc.test.sql`, `supabase/tests/settlement.test.sql` and `supabase/tests/loyalty.test.sql`. It covers registration rollback, verification and status rules, search, checkout stock reservation, the payment states including late and mismatched payments, wallet credit, append-only tables and who may call what. The settlement tests cover payable days, hold release, withdrawals (success, failure, reversal, stale amounts, frozen accounts) and the payment trail. The loyalty tests cover tiers, spending, earning on eligible cash, returns on failure, late payments, refunds and the ledger guard. Needs Postgres 15 or newer.

## Status: Phase 5 (loyalty), on Supabase

Done: auth, roles and permissions, verification review, versioned settings, append-only audit log, catalog, search, storefront data, wholesaler product management, image upload URLs, cart, checkout, Paystack payments and webhook, payment status trail, wallet credit, orders, wallet figures, payable days, hold release, saved bank accounts, withdrawals through Paystack transfers, transfer webhooks, reconcile job, admin withdrawals view, loyalty tiers and coins (spend at checkout, earn on payment, return on failure, reverse on refund).
Not started: analytics, reports (see section 16 of the PRD).

### How loyalty works

- `discount_tiers` (admin): a percentage (1 to 50%) and a coin price. Editing a tier never changes past checkouts, which copy the percentage and coin cost.
- `loyalty_ledger` is append-only and signed. A balance is the sum of a user's rows. A trigger locks the user's row and refuses any row that would take the balance below zero, so two checkouts cannot spend the same coins.
- **Spend:** `POST /checkout` with `tierId`. `checkout_create` re-reads the tier under locks, re-works the discount, spends the coins and creates the checkout in one transaction. The discount is the tier percentage of the whole cart subtotal. Wholesalers are still credited in full.
- **Return:** a failed or abandoned payment releases the checkout and gives the coins back, once.
- **Earn:** when a payment succeeds, `payment_apply_outcome` awards `floor(cash in naira x earn rate)` on the cash paid for items flagged `eligible_for_points` (the discount is shared across items by value and taken off first). Delivery and the buyer fee never earn. The rate is the one in the settings version the checkout used.
- **Late payment:** a success after the checkout was released spends the coins again, as many as the buyer still has (the shortfall is recorded), and still earns.
- **Refund:** `POST /admin/loyalty/reversals` (`loyalty.reverse`: super admin, finance) takes back earned coins up to what the buyer still holds and returns spent coins, once per checkout. Refunds are not built yet, so this is the hook they will call.
- Coins are awarded on payment, not delivery (PRD open question, decided here, see the CHANGELOG).
- The margin warning on `GET /admin/loyalty` uses `PAYSTACK_FEE` in `src/config/constants.ts`. Check it against your Paystack plan.

### How settlement works

- A sale credits the wholesaler's wallet ledger in full, with a `hold_until` (settings hold hours) and the Lagos day of the payment.
- A day's payable money is never stored. It is the ledger rows of that day whose hold has passed and that no live withdrawal has claimed (`wallet_days_v`). A sale that matures later on the same day shows up as a new payable amount for that day.
- A withdrawal takes the whole payable amount of one Lagos day. `withdrawal_create` claims the rows, debits the wallet and records the fee, in one transaction under a lock. The wholesaler confirms exact figures, and the call is refused with `amount_changed` if the day moved.
- Paystack sends the net amount. Only the verify call decides the result: the webhook (`transfer.success`, `transfer.failed`, `transfer.reversed`), the reconcile job (every 2 minutes) and the admin recheck all call `verifyTransfer`.
- A clear refusal from Paystack, or a transfer Paystack never received after 10 minutes, returns the money. A silent failure (timeout, 5xx) leaves the withdrawal pending until the job learns the truth.
- `payments_release_holds` (every 5 minutes) writes the `payable` step of the payment trail. `withdrawn` is written when every wholesaler credit in a payment has been paid out. Neither affects what can be withdrawn.

### Paystack setup for payouts

1. Add the transfer events to the webhook at `https://api.easymeds.ng/webhooks/paystack` (the same URL as payments, signed the same way).
2. Turn OTP confirmation for transfers off (Settings, Preferences). With OTP on, every withdrawal fails and is returned, and the log says so.
3. Fund the Paystack balance that transfers draw from. Card collections settle separately. If the balance is too low Paystack refuses, wholesalers see "temporarily unavailable" and the API logs `ATTENTION: Paystack refused a transfer`.
4. Paystack charges the platform its own transfer fee. It is not taken from the wholesaler. The admin withdrawal fee is the platform's income.

### Payments in development

The fake also stands in for banks, account lookup and transfers. After a withdrawal, settle it with `GET http://localhost:4100/_transfer/<reference>/success?webhook=1` (or `failed`, `reversed`). `GET /_mode/balance` makes it refuse transfers like an empty balance, `/_mode/down` makes it answer 503, `/_mode/ok` restores it. Account numbers ending in 000 do not resolve.

Run `pnpm dev:paystack` in a second terminal and set `PAYSTACK_BASE_URL=http://localhost:4100` and any `PAYSTACK_SECRET_KEY`. Checkout then returns a fake hosted page where you can pay, fail or close, and the fake sends signed webhooks like Paystack does. In production set the real key and point Paystack's webhook at `https://api.easymeds.ng/webhooks/paystack`.

## Layout

```text
src/
  config/         env parsing, constants
  modules/<area>/ routes.ts (parse input, call service), service.ts (rules), repo.ts (Supabase calls), schema.ts, types.ts
    auth users verification settings admin catalog products categories wholesalers cart checkout payments orders
    wallet bank-accounts withdrawals
  jobs/           runner (every), expire-payments, hold-release, withdrawal-reconcile
  shared/         supabase (client, errors), storage, errors, guards, money, refs, time, security, validation, permissions
  scripts/        seed-admin
supabase/migrations/   plain SQL for the Supabase CLI, applied in filename order
supabase/tests/        SQL behaviour tests
```

## Endpoints

| Method and path | Who |
| --- | --- |
| `POST /auth/register`, `/auth/login`, `/auth/refresh`, `/auth/logout` | public |
| `POST /auth/reset-password`, `/auth/reset-password/confirm` | public |
| `GET /me` | any signed in user |
| `GET /verification/me`, `POST /uploads/verification-document` (single-use upload link), `POST /verification/documents` (add a Premises Licence, CAC certificate or other named document), `DELETE /verification/documents/:id` (a rejected supporting document), `GET /verification/documents/:id/file` (5-minute link to your own file) | customer, wholesaler |
| `GET /admin/verifications?status=`, `GET /admin/verifications/:id/file` (5-minute link), `POST /admin/verifications/:id/decision` | super admin, verifier |
| `GET /admin/users`, `PATCH /admin/users/:id/status` | view: any admin. status: super admin only |
| `POST /admin/users/:id/reset` | super admin, support |
| `GET /admin/settings`, `PUT /admin/settings` | view: super admin, finance. edit: super admin |
| `GET /admin/audit-log` | super admin |
| `GET /categories`, `/products`, `/products/:id`, `/stores/:slug`, `/stores/:slug/products` | public |
| `POST /products`, `PATCH /products/:id`, `DELETE /products/:id`, `POST /uploads/product-image` | verified wholesaler |
| `GET /wholesaler/products`, `GET /wholesaler/products/:id`, `PATCH /wholesaler/store` (state, city, address, about, logoKey, coverKey) | wholesaler |
| `GET /wholesaler/inventory`, `/inventory/export`, `/inventory/:id`; `POST /wholesaler/inventory/:id/stock`, `/inventory/:id/prices` (stock and price changes are audited) | wholesaler |
| `POST /uploads/store-image`, `GET /wholesaler/overview?range=` | wholesaler |
| `GET/POST /admin/categories`, `PATCH /admin/categories/:id` (name, order, active, `loyaltyPolicy`) | super admin |
| `GET /admin/products`, `PATCH /admin/products/:id/loyalty` | super admin |
| `GET /cart`, `PUT /cart/items`, `DELETE /cart` | customer (writes need verified) |
| `GET /checkout/preview?tierId=`, `POST /checkout` (optional `tierId`), `POST /checkout/verify`, `GET /checkout/status/:ref` | verified customer |
| `POST /webhooks/paystack` | Paystack only (signature checked) |
| `GET /orders`, `GET /orders/:id` | customer |
| `GET /wholesaler/orders`, `GET /wholesaler/orders/:id`, `PATCH /wholesaler/orders/:id/status` | wholesaler |
| `GET /admin/payments`, `GET /admin/payments/:ref` | super admin, finance |
| `GET /wallet/summary`, `GET /wallet/days?month=YYYY-MM`, `GET /wallet/days/:day` | wholesaler |
| `GET /banks`, `GET /bank-accounts`, `DELETE /bank-accounts/:id` | wholesaler |
| `POST /bank-accounts/resolve`, `POST /bank-accounts` | verified wholesaler |
| `GET /loyalty/balance`, `GET /loyalty/tiers`, `GET /loyalty/history?page=` | customer |
| `GET /admin/loyalty`, `POST /admin/loyalty/tiers`, `PATCH /admin/loyalty/tiers/:id` | admin (view: `settings.view`, edit: `settings.edit`) |
| `POST /admin/loyalty/reversals` | super admin, finance |
| `GET /withdrawals`, `GET /withdrawals/:id` | wholesaler |
| `POST /withdrawals` | verified wholesaler |
| `GET /admin/withdrawals`, `GET /admin/withdrawals/:id`, `POST /admin/withdrawals/:id/recheck` | super admin, finance |
| `GET /health` | public |

Product list query: `q`, `category` (slug), `sort` (`recent`, `price_asc`, `price_desc`), `page`, `pageSize`.

Errors are always `{ error: { code, message, fields? } }`.

## Categories and loyalty coins

- Run `pnpm seed:categories` once after the migrations. It adds the starting list from `src/config/categories.ts` and never touches a category that already exists, so the super admin can rename, reorder, hide or add categories afterwards in the admin dashboard.
- Wholesalers pick from active categories only. They do not control loyalty coins. Every drug starts with coins off.
- The super admin decides per drug, or sets a whole category to `always_on` / `always_off`. A category policy overrides the drug's own switch (`product_listing_v` and `cart_lines_v` compute the effective flag).

## Store look

Each wholesaler can upload a logo and a cover photo (2 MB, JPG/PNG/WebP, stored under `stores/<id>/`). With no logo the frontend draws one from the business name; with no cover it uses the default green image.

## Rules worth knowing

- Money is integer kobo. Percentages are integer basis points (250 = 2.5%).
- Sessions: 15 minute access JWT in an httpOnly cookie, 30 day rotating refresh token (hashed in the database). Set `COOKIE_DOMAIN=.easymeds.ng` in production.
- Every request re-reads the account row, so a suspension or block applies immediately.
- `admin_audit_log` and `platform_settings` reject UPDATE and DELETE through triggers. A settings save inserts a new version.
- Registration numbers are normalised (upper case, no spaces or dashes) and unique across accounts.
- Password reset tokens are created but not emailed yet. In development they are written to the log. Email delivery is a later phase.
