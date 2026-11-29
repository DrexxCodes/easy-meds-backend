# Changelog

## Unreleased

### Fixed (inventory grants)
- `20261204000002_inventory_grants.sql`: `service_role` could not read the new ledgers (`permission denied for table stock_movements`), so opening a drug in the inventory failed with a 500. It now has SELECT and INSERT on `stock_movements` and `product_price_history`

### Added (inventory, cost price, audit trail)
- `20261204000001_inventory.sql`: `products.cost_price_kobo` (never in a public view) and `order_items.unit_cost_kobo` (snapshotted at checkout, back-filled the first time a cost is set). Append-only ledgers `stock_movements` and `product_price_history`, written by a trigger on `products`, so checkout and order release are audited without changes. New `inventory_adjust_stock` (add to what is left, or set the new total), `inventory_set_prices`, `inventory_list` (filters, totals, health counts) and `inventory_detail`. `product_create` takes a cost price and opening stock
- `GET /wholesaler/inventory`, `GET /wholesaler/inventory/export` (up to 1000 rows, with `truncated`), `GET /wholesaler/inventory/:id`, `POST /wholesaler/inventory/:id/stock` (`{ mode, quantity, note }`) and `POST /wholesaler/inventory/:id/prices` (`{ priceKobo, costKobo, note }`). Writes need a verified seller
- Realized sales count orders that are paid, dispatched or delivered. Gain is profit over cost, in basis points
- SQL test `inventory.test.sql`, unit tests for the new schemas

### Changed (stock and prices)
- `POST /wholesaler/products` requires `costPriceKobo`. `PATCH /wholesaler/products/:id` no longer accepts `stock`, `priceKobo` or `costPriceKobo`; change them through the inventory so each change is audited. Drugs made before this release have no cost until the seller sets one

### Added (order notes, orders search, account type)
- `20261203000001_order_notes_orders_page_account_type.sql`: `cart_items.note` and `order_items.note` (up to 300 characters). Checkout copies each cart note onto its order item, and `cart_lines_v`, `checkout_create` and `order_details_v` carry it. `wholesaler_product_orders` returns `hasNote`. New `wholesaler_orders_page` (status, Lagos date range, drug and a text search over buyer, reference, delivery address, city, phone and item names, with `strpos` so `%` is a plain character; returns the total and a page; at most 100 rows a call; 404 for a drug that is not the seller's) and `wholesaler_ordered_products` (the drugs a seller has orders on, for the filter). `wholesaler_profiles.operating_as` (`individual` or `business`, null until chosen)
- `PUT /cart/items/:id/note` (`{ note }`, empty or null clears it). Cart lines include `note`
- `GET /wholesaler/orders` takes `status`, `from`, `to`, `q`, `product`, `page` and `pageSize`. With none of the filters it keeps the cheap list the dashboard uses. `GET /wholesaler/orders/products` lists the drugs for the filter
- `PATCH /wholesaler/account-type` (`{ operatingAs }`). It is refused with `account_type_locked` while a licence of the other kind is waiting or approved. Rules are in `wholesalers/account-type-rules.ts` (pure, tested in `account-type.test.ts`)
- Sellers must upload the licence that matches how they sell: a business a Premises Licence (a CAC certificate is allowed), an individual a Practice Licence (no CAC certificate). Without a choice on record the upload is refused with `account_type_required`. Buyers are not affected
- SQL test `ordernotes.test.sql`

### Added (drug orders, counters)
- `20261202000003_product_orders_and_counts.sql`: `wholesaler_product_orders` (one drug's paid orders for its owner, with status, Lagos date range and buyer or reference filters, a page of rows and the totals of everything the filters match, in one round trip; search uses `strpos`, so a `%` typed in the box is a character, not a wildcard) and a partial index `orders_wholesaler_paid_idx` over paid orders
- `GET /wholesaler/products/:id/orders` (paged) and `GET /wholesaler/products/:id/orders/export` (everything the filters match, up to 1000 rows, with `truncated`). Only the drug's owner can ask, anyone else gets 404
- `GET /wholesaler/order-counts`: orders waiting to be dispatched, for the menu badge. One head count on the partial index, instead of the whole dashboard query
- SQL test `productorders.test.sql`

### Changed (loading)
- Order lists no longer count on `order_details_v`, which joins the items and the payment of every row it counts. A first page that is not full is the whole list and needs no count. Past that the count runs on the `orders` table with its index

### Added
- `20261202000001_admin_hide_and_drug_stats.sql`: `products.admin_hidden`. A hidden drug drops out of `is_public` and `purchasable`, the two rules every buyer read and the checkout already use, so it leaves search, the product page, the store count and carts without any other change. The seller still sees and edits it (`hiddenByAdmin` on the seller's drug). `product_set_hidden` (audited as `product.hide` and `product.unhide`), `admin_product_stats` (buyers, orders, units and revenue of one drug, by Lagos day, month and year, zero filled, paid orders only), and an index on `order_items (product_id)`
- `GET /admin/products/:id` (the drug with its stats), `PATCH /admin/products/:id/visibility` (`{ hidden, reason }`, a reason is required to hide). Both need `catalog.manage`, which only a super admin has. `hidden` is on every row of `GET /admin/products`
- `GET /admin/orders/:id`: one order for an admin (both sides, buyer email, delivery, the whole checkout, the payment trail). Needs `payments.view`
- `GET /admin/payments` takes `total=none` to skip the exact count
- `20261202000002_practice_licence_and_document_cap.sql`: a new document kind, `practice` (Practice Licence). It gates the account like a Premises Licence. Premises and Practice share one slot: one at a time, switch only after a rejection or a withdrawal. At most 5 `other` (supporting) documents per person. The CAC certificate keeps its own slot. Accounts with more than 5 keep them
- SQL tests `adminhide.test.sql` and `licence.test.sql`

### Changed
- `verification_add_document` (the 10 document limit is now 5), `getMine` (the licence slot covers both kinds), `MAX_SUPPORTING_DOCUMENTS` in `config/constants.ts`
- `identity.test.sql` follows the new limit

### Added
- `pnpm dev --prod`, `pnpm build --prod` and `pnpm start --prod` (`scripts/run.mjs`): read `.env.prod` and nothing else. `pnpm build --prod` also checks `.env.prod` against the env schema and the production start-up checks. `.env.prod.example` lists the settings

### Changed
- `dev`, `build` and `start` in `package.json` now go through `scripts/run.mjs`. Without `--prod` they run the same commands as before (`.env`)

## 0.11.0 - 2026-12-01

Free delivery with loyalty coins, analytics, reports and hardening (PRD phases 6 and 7).

### Added
- Free delivery: `platform_settings.free_delivery_coins`, `checkouts.free_delivery` and `delivery_waived_kobo` (`20261130000001_free_delivery.sql`), `loyalty_balance()`, a new `delivery_changed` checkout error, and the numbers on orders, loyalty and admin loyalty overview
- Analytics (`20261201000001_analytics.sql`): day, month and year rollups kept by triggers, `analytics_truth`, `analytics_reconcile`, `analytics_series`, `analytics_point`. Endpoints `GET /wholesaler/analytics` and `GET /admin/analytics` (`range` = 7d, 30d, 6m, 12m, with comparison against the period before). Nightly `rollup-reconcile` job
- Reports (`20261201000002_reports.sql`): `report_create`, `report_update`, queue views. Endpoints `POST /reports`, `GET /reports/mine`, `GET /admin/reports`, `GET` and `PATCH /admin/reports/:id`
- Permissions `analytics.view`, `reports.view`, `reports.manage`
- Hardening: `20261201000003_lockdown.sql` (revokes leftover function and sequence grants and turns the defaults off), log redaction, `x-request-id`, `/ready`, graceful shutdown, production start-up checks, `scripts/load-test.mjs`, `scripts/backup-restore-drill.sh`, `docs/SECURITY_REVIEW.md`, `docs/BACKUP_RESTORE.md`, `docs/LAUNCH_CHECKLIST.md`
- Tests: `freedelivery`, `analytics`, `reports` and `hardening` SQL suites; unit tests for free delivery pricing and rules, analytics ranges, report moves, the reconcile window, log redaction and production checks

## 0.10.0 - 2026-11-29

Who you are, and documents instead of registration numbers.

### Added
- `20261129000001_identity_documents.sql`: `users.profession` (doctor, pharmacist, nurse or other) and `profession_other`. `verification_submissions` rows are now documents: `name`, a private file (`document_key`) and `gates_account`. `verification_kind` gains `other`. New function `verification_add_document` (one Premises Licence and one CAC certificate at a time, replaceable after a rejection or revocation; up to 10 other documents). New private storage bucket `verification-documents` (5 MB; PDF, JPG, PNG, WebP). `SUPABASE_DOCUMENTS_BUCKET` setting (default `verification-documents`)
- Endpoints: `POST /uploads/verification-document`, `POST /verification/documents`, `DELETE /verification/documents/:id`, `GET /verification/documents/:id/file`, `GET /admin/verifications/:id/file`. Files are only reachable through 5-minute signed links, to the owner or to a reviewer
- `GET /me` carries `profession`, `professionOther` and `documents` (name, kind, status, reviewer reason). The review queue carries the document name and who the person says they are
- `supabase/tests/identity.test.sql`

### Changed
- `POST /auth/register`: `profession` is required for buyers and wholesalers (`professionOther` when it is `other`). `pcnNumber`, `registrationKind` and `registrationNumber` are gone. Signup creates the account and profile only; there is no review row until a document is uploaded
- An account becomes verified when its Premises Licence is verified, and goes back to pending if that licence is revoked. A CAC certificate or other document can be approved or rejected without changing the account. Old number-only submissions keep working the way they did (`gates_account` defaults to true)
- `admin_users_v.verification_status` reports the Premises Licence (verified if any gating document is verified). `admin_set_status` restores "verified" only for someone with a verified gating document
- `buyer_profiles.pcn_number` is nullable and the "CAC or Premises number" check on `wholesaler_profiles` is dropped

### Removed
- `POST /verification` (the number-based resubmit) and `src/shared/security/normalise.ts` (see `REMOVED_FILES.txt`). `verification_resubmit` stays in the database for old rows but nothing calls it

### Fixed
- `supabase/tests/location.test.sql` from 0.9.0 was missing its closing `END $$;` and failed when run. Fixed

## 0.9.1 - 2026-11-28

### Fixed
- Browsers could not call any PATCH, PUT or DELETE endpoint (store profile, product edit and archive, admin edits, order status, settings). `@fastify/cors` only allows GET, HEAD and POST unless `methods` is set, so the preflight request returned 204 but the browser then refused to send the real request. The allowed methods are now listed, and the CORS options live in `src/shared/http/cors.ts` with `src/shared/http/cors.test.ts`

## 0.9.0 - 2026-11-28

State and address for wholesalers.

### Added
- `20261128000001_wholesaler_location.sql`: `wholesaler_profiles.state` and `.address` (nullable, because earlier signups have neither). `register_account` takes `p_state` and `p_address` as two trailing parameters, so the old 10-argument version is dropped and the new one is granted to `service_role` only. `product_listing_v` gains `store_state` and `store_public_v` gains `state` and `address`, both at the end of the column list, so existing grants and callers are untouched
- `src/config/nigeria.ts`: the 36 states and the Federal Capital Territory, the one list the API validates against (the web app ships a copy)
- `supabase/tests/location.test.sql`, run by `run.sh`

### Changed
- `POST /auth/register` (wholesaler): `state` (one of the listed states), `city` (2 to 60 characters) and `address` (5 to 200 characters) are now required. `city` used to be optional
- `PATCH /wholesaler/store` takes `state`, `city` and `address`. When sent they must be valid, and `city` can no longer be set to `null`
- `GET /me` profile carries `state` and `address`. `GET /stores/:slug` carries `state` and `address`. Product and supplier objects in catalog responses carry `supplier.state`

## 0.8.0 - 2026-11-27

Storefront branding, seller dashboard data, category-level loyalty control.

### Added
- `20261127000001_storefront_branding_and_loyalty_policy.sql`: `wholesaler_profiles.logo_key` / `cover_key`; `categories.loyalty_policy` (`per_drug`, `always_on`, `always_off`); views `admin_categories_v`, `admin_products_v`; functions `category_set_loyalty`, `product_set_loyalty`, `wholesaler_overview`
- `PATCH /wholesaler/store` now takes `logoKey` and `coverKey` (null brings back the generated logo / default cover); `POST /uploads/store-image` (`kind`: logo or cover); `GET /wholesaler/overview?range=7d|30d|90d|1y` (counts, sales series, best sellers)
- `GET /admin/products` and `PATCH /admin/products/:id/loyalty` (super admin, `catalog.manage`)
- `GET /admin/categories` returns `loyaltyPolicy` and `productCount`; `POST` / `PATCH` accept `loyaltyPolicy`
- Stores and suppliers in catalog responses carry `logoUrl` (stores also `coverUrl`); `/me` profile carries `logo_url`, `cover_url`
- `pnpm seed:categories` puts the starting categories (`src/config/categories.ts`) in the database. It only adds missing slugs, so anything the super admin changed stays changed
- `supabase/tests/storefront.test.sql`

### Changed
- Loyalty eligibility is no longer set by the wholesaler. `products.eligible_for_points` defaults to false and the migration resets every existing drug to false. The flag buyers get is the effective one: a category set to always on or always off decides for all its drugs, otherwise the drug's own flag applies
- `categoryId` is required when creating a product, and must be an active category (also checked when a product changes category)
- Two assertions in `settlement.test.sql` depended on the calendar day and failed on other dates; they no longer do

## 0.7.1 - 2026-11-25

### Fixed
- The API refused to start when an optional setting was left blank in `.env` (for example `ASSET_BASE_URL=`), with "Invalid URL". A blank value now counts as not set for `ASSET_BASE_URL`, `COOKIE_DOMAIN`, `PAYSTACK_SECRET_KEY`, `SEED_ADMIN_EMAIL` and `SEED_ADMIN_PASSWORD`. The same crash would have hit a blank `SEED_ADMIN_PASSWORD`, which `.env.example` ships with

## 0.7.0 - 2026-11-26

Phase 5: loyalty coins and discount tiers.

### Added
- `20261126000001_loyalty.sql`: `discount_tiers`, append-only `loyalty_ledger` (earn, redeem, reverse, expire) with a trigger that locks the owner and refuses a negative balance, checkout columns `loyalty_tier_id`, `loyalty_tier_bps`, `coins_redeemed`, read models `loyalty_balances_v`, `loyalty_history_v`, `loyalty_summary_v`
- SQL functions (service role only): `tier_create`, `tier_update`, `loyalty_reverse_checkout`, plus internal `loyalty_award`, `loyalty_return_redeemed`, `loyalty_retake_redeemed`
- `modules/loyalty`: `GET /loyalty/balance`, `/loyalty/tiers`, `/loyalty/history`; admin `GET /admin/loyalty` (tiers with margin warnings, coin totals), `POST /admin/loyalty/tiers`, `PATCH /admin/loyalty/tiers/:id`, `POST /admin/loyalty/reversals`
- Permission `loyalty.reverse` (super admin, finance)
- `GET /checkout/preview?tierId=` now returns `loyalty` (balance, every tier with its discount and whether it can be chosen, coins to earn). `POST /checkout` accepts `tierId`
- Buyer order detail returns `discountKobo`, `coinsRedeemed`, `coinsEarned`
- `supabase/tests/loyalty.test.sql` and `modules/loyalty/rules.test.ts` (the earn arithmetic is covered in both so the API preview cannot drift from the database)

### Changed
- `checkout_create` takes a tier (new `p_tier`, default null, so old callers still work), re-checks it under locks and spends the coins in the same transaction
- `release_checkout` gives spent coins back. `payment_apply_outcome` earns coins on success and re-spends them on a late payment
- `order_details_v` gains `checkout_discount_kobo`, `coins_redeemed`, `coins_earned` (appended columns)

### Decisions made (PRD left these open)
- Coins are awarded on payment success, not delivery
- Tier percentage is capped at 50%, two active tiers cannot cost the same coins, a tier that would discount nothing on a small cart cannot be used
- Earned coins = floor(cash in naira x rate), where cash is the eligible items minus their proportional share of the discount
- A late payment re-spends the coins if the buyer still has them. If not, it takes what is left and records the shortfall, so the balance never goes negative and the payment is never refused over coins
- A refund reversal takes back earned coins only up to the buyer's balance (shortfall is audited) and returns spent coins. Each half happens once per checkout. Partial refunds are not handled
- The margin warning uses Paystack's 1.5% + 100 naira (from 2,500 naira) capped at 2,000 naira, worked out at carts of 5k, 50k, 500k and 5m naira
- `discount_given_kobo` in the admin summary counts every paid checkout, refunded ones included

### Not verified
- The new routes were not run over HTTP against live Supabase/PostgREST. The SQL is tested on Postgres 16 and the TypeScript compiles with passing unit tests.

## 0.6.0 - 2026-11-25

Phase 4: settlement. Hold release, payable days, bank accounts and withdrawals through Paystack transfers.

### Added
- `20261125000001_settlement.sql`: `bank_accounts`, `withdrawals`, insert-only `withdrawal_items`, `payments.payable_at`, `wallet_ledger.withdrawal_id` (one debit and one reversal per withdrawal, enforced by a unique index), read models `wallet_entries_v`, `wallet_days_v`, `wallet_summary_v`, `wallet_transactions_v`, `withdrawals_admin_v`
- SQL functions (service role only): `withdrawal_create`, `withdrawal_apply_outcome`, `withdrawal_mark_payments`, `payments_release_holds`
- Wallet: `GET /wallet/summary` (accrued, pending, available, withdrawing, withdrawn), `GET /wallet/days?month=`, `GET /wallet/days/:day` (transactions plus the fee and net a withdrawal would have)
- Bank accounts: `GET /banks` (Paystack list, cached 12 hours), `POST /bank-accounts/resolve`, `POST /bank-accounts`, `GET /bank-accounts`, `DELETE /bank-accounts/:id`. The account name always comes from Paystack, never from the browser. Up to 5 saved accounts
- Withdrawals: `POST /withdrawals`, `GET /withdrawals`, `GET /withdrawals/:id`. One whole Lagos day per withdrawal, fee shown and confirmed before sending
- Transfer webhooks (`transfer.success`, `transfer.failed`, `transfer.reversed`) on the existing `/webhooks/paystack`, signature checked and confirmed with Paystack's verify call
- Background jobs: hold release (every 5 minutes) and withdrawal reconcile (every 2 minutes), on a shared `jobs/runner.ts` so a failing job can never crash the server
- Admin: `GET /admin/withdrawals`, `GET /admin/withdrawals/:id`, `POST /admin/withdrawals/:id/recheck` (audited). New permission `withdrawals.view` for super admin and finance
- Fake Paystack now serves banks, account lookup, recipients and transfers, with `/_transfer/:ref/:status` and `/_mode/:mode` helpers
- Tests: `settlement.test.sql`, withdrawal pricing, transfer references, Lagos month helpers, the new permission

### Decisions
- Payable money is derived from the ledger, never stored, so it cannot drift. A day is payable when it has matured, unclaimed credits. A sale that matures later on the same day appears as a new payable amount for that day (this is how PRD answer 5, "payable as long as the webhook updates it", was read)
- A withdrawal claims ledger rows through `withdrawal_items` and posts one debit. A failure releases the claim and posts one reversal credit. Nothing is ever edited, and the same money can never be claimed twice
- The wholesaler sends the gross and fee they confirmed. If the day moved (a sale matured, settings changed) the call fails with `amount_changed` and changes nothing
- The withdrawal fee is taken from the day's total, so net = gross minus fee. The smallest net is 100 naira (`MIN_WITHDRAWAL_NET_KOBO`). Paystack's own transfer fee is the platform's cost
- A clear refusal from Paystack returns the money at once. A timeout or 5xx leaves the withdrawal pending, because the transfer may exist, and the reconcile job asks Paystack. A transfer Paystack has never heard of is given up after 10 minutes
- If Paystack asks for an OTP the withdrawal is failed and returned, and the log tells the team to turn OTP off for transfers
- A failed withdrawal never turns into a success. If Paystack later reports one paid, the API logs `ATTENTION` for the finance team instead of silently re-debiting
- `withdrawn` appears on a payment only when every wholesaler credited in it has been paid out. A payment still `held` when it is withdrawn gets `payable` first, so the trail never skips a step
- Suspended and blocked wholesalers cannot withdraw. They can still read their wallet. Saving a bank account and resolving a name need a verified account too
- The release job is bookkeeping for the payment trail only. What can be withdrawn is always worked out from the ledger

### Changed
- `server.ts` starts jobs through `jobs/index.ts`. `expire-payments` now uses the shared runner (same behaviour, every 5 minutes)
- `payments/routes.ts` webhook also handles `transfer.*` events and logs handler failures
- `shared/paystack/client.ts` exports `call` and `assertPaystackConfigured`

### Not verified here
Real Paystack transfers have not been run. The settlement SQL ran against Postgres 16 and the services ran against PostgREST with the fake Paystack, covering success, refusal, outage, reconcile, reversal and the admin views. The HTTP routes were type checked but not called, because Supabase Auth is not available in this environment.

## 0.5.1 - 2026-11-24

### Fixed
- Sign out did nothing: the web client sends `content-type: application/json` on a POST with no body, and Fastify answered 400 before the handler ran, so the cookies were never cleared. Empty JSON bodies are now accepted as "no body" (bad JSON is still a 400). The same bug affected `POST /auth/refresh`

## 0.5.0 - 2026-11-24

The API now runs on Supabase: database through supabase-js, Auth, and Storage.

### Changed
- Database access uses `supabase-js` with the service role key instead of `pg`. Simple reads and writes use the query builder. Joins and aggregates are views, and multi-row or locking work is a SQL function called with `rpc()`. The `pg`, `@node-rs/argon2`, `@fastify/jwt` and AWS SDK packages are gone
- Migrations moved to `supabase/migrations` with timestamped names for the Supabase CLI. `001` to `003` are unchanged. The custom `migrate` runner is removed
- Login, refresh, logout and password reset use Supabase Auth. The cookies keep their names (`em_at`, `em_rt`) but now hold Supabase tokens. Endpoints and responses are unchanged
- Product image uploads use Supabase Storage signed upload URLs. The response shape is unchanged and the web app's `PUT` still works
- Timestamps in responses come from PostgREST (for example `2026-11-24T12:00:00.123456+00:00`) instead of `Date.toISOString()` for a few raw fields such as verification rows. Order, product and payment timeline times are still normalised to ISO `Z` strings
- Admin lists return the exact total from a Supabase count instead of a window function

### Added
- `20261124000001_supabase_auth.sql`: `users.id` references `auth.users`, password hash column renamed `legacy_password_hash`, `refresh_tokens` and `password_resets` dropped, API roles `anon` and `authenticated` lose all table access
- `20261124000002_read_views.sql`: read models for products, stores, cart, orders, payments, admin users, verification queue and audit log
- `20261124000003_rpc_functions.sql`: 12 SQL functions. Each is service_role only
- `20261124000004_storage.sql`: public `product-images` bucket, 2 MB, JPEG, PNG, WebP
- `supabase/tests`: SQL behaviour tests, run with `pnpm test:sql`
- `pnpm backfill:auth` carries existing users and their password hashes into Supabase Auth
- Tests for the Supabase error helpers

### Decisions
- Hybrid data access. Money paths (`checkout_create`, `payment_apply_outcome`) are SQL functions because PostgREST cannot hold a transaction or a row lock across calls. The payment rules from 0.4.0 were ported unchanged: amount mismatch never credits, late payments are accepted, replays change nothing
- The API still prices the cart (and the pricing tests still apply). `checkout_create` re-reads the cart under row locks and refuses with `cart_changed` if it no longer matches the quoted prices
- Sign up creates the login with email already confirmed. The PCN, CAC or Premises review is the gate. If the profile rows then fail, the login is deleted again
- Blocking an account also bans it in Supabase Auth. Suspending does not ban: a suspended user can still sign in but cannot transact, and the API checks the live status on every request. Previously suspension also ended their sessions
- Unblock lifts the ban before changing the status, and block changes the status before banning, so the safe state is always blocked in the database
- Logout needs a valid access token, so an expired one is refreshed first. Otherwise the refresh token would outlive the logout
- Password reset emails are sent by Supabase. The reset confirm endpoint takes the `token_hash` from the email link as `token`. Dev logging of reset tokens is removed. The web app has no reset page yet
- `anon` and `authenticated` have no grants on tables, views or functions, and every new object in `public` inherits that
- Access tokens are verified with `getClaims`: local for projects on asymmetric signing keys, one Auth call per request for projects still on the legacy secret

### Removed files
`migrations/*.sql`, `src/shared/db/*`, `src/shared/storage/s3.ts`, `src/shared/security/password.ts`, `package-lock.json`

### Not verified here
Supabase Auth and Storage calls (sign in, refresh, ban, reset email, signed uploads) were checked against the SDK types only, not a live project. The database layer was run end to end against a real Postgres 16 and PostgREST.

## 0.4.1 - 2026-11-23

Backend support for the first admin screens.

### Added
- Admin lists (`/admin/users`, `/admin/verifications`, `/admin/payments`, `/admin/audit-log`) now return `{ items, total, page, pageSize }`
- Each user in the admin list carries their latest `verification_status`; verification rows carry the wholesaler's business name and store name

### Changed
- Setting an account to `verified` now requires an approved verification (admins excepted), so "restore" can never skip review. Restore to `pending` instead

## 0.4.0 - 2026-11-23

Phase 3: cart, checkout and payments.

### Added
- `003_checkout.sql`: cart items, checkouts, payments, append-only `payment_events`, orders, order items, append-only `wallet_ledger`
- Cart: `GET /cart`, `PUT /cart/items`, `DELETE /cart`. Verified buyers only. Items from suspended or unverified sellers, expired or removed products are dropped on read and reported once
- Checkout: `GET /checkout/preview` and `POST /checkout`. Prices the cart, reserves stock, creates one order per wholesaler, one payment and an `ezm-{ms}-{AAA}` reference, then opens the Paystack transaction. A checkout stores the settings version it used
- Payment trail: `initialized`, `pending`, `success`, `held` (or `failed`, `abandoned`). One function changes payment state, under a row lock, so webhook, return visit and background job can race safely
- `POST /webhooks/paystack`: checks the HMAC SHA512 signature on the raw body, then confirms with Paystack's verify call before trusting anything. Replays change nothing
- `POST /checkout/verify` for the page Paystack returns the buyer to, and `GET /checkout/status/:ref`
- Wallet credit: each wholesaler is credited their items in full on success, with `hold_until` (settings hold hours) and the Lagos day, ready for settlement
- Background job closes checkouts nobody finished after 30 minutes (asking Paystack first) and returns the stock
- Orders: buyer list and detail with the payment trail, wholesaler list and detail (paid orders only, with delivery details), wholesaler `paid -> dispatched -> delivered`
- Admin read-only `GET /admin/payments` and `/admin/payments/:ref` for super admin and finance (`payments.view`)
- `npm run dev:paystack`: local stand-in for Paystack with a hosted-page lookalike and signed webhooks, so checkout works without keys
- Tests for pricing and webhook signatures

### Decisions
- Delivery fee is the admin's single uniform amount, charged once per order (one per wholesaler) and kept by the platform. Needs client confirmation
- The buyer fee is calculated on the subtotal and is not shared with wholesalers, as in the PRD
- Stock is reserved at checkout with a guarded update so two buyers cannot take the last unit
- If Paystack reports a different amount than the order, nothing is credited. A `failed` event records both amounts
- A payment that succeeds after the checkout was closed (late payment) is accepted: orders reopen, stock is retaken without going below zero, and the event is marked `late`
- Delivery address, city and phone are collected at checkout because the platform arranges delivery
- Prescription and controlled items set `needs_prescription` on the order and are shown to buyer and wholesaler. The review step is not built yet
- Loyalty discount is wired into pricing as zero. Coins arrive in Phase 5

### Changed
- `DATE` columns are read as plain `YYYY-MM-DD` strings
- Errors can carry a `details` object

## 0.3.0 - 2026-11-22

Phase 2: catalog and storefronts.

### Added
- `002_catalog.sql`: categories (10 seeded), products, product images, drug class (`otc`, `prescription`, `controlled`), wholesaler `city` and `about`, trigram indexes for search
- Public catalog: `GET /categories`, `/products` (search, category, sort, pagination), `/products/:id`, `/stores/:slug`, `/stores/:slug/products`
- Search matches substrings and typos ("parcetamol" finds paracetamol) and ranks by similarity
- A product is public only when it is active, not expired, and its wholesaler is verified. Suspending or unverifying a wholesaler hides their store and products at once
- Wholesaler products: create, edit, remove (archives), own list with drafts, all scoped to the owner and limited to verified wholesalers for writes
- Image uploads through short-lived presigned URLs for any S3-compatible store (`S3_*` and `ASSET_BASE_URL`). Answers 501 until configured
- Admin category management with audit log entries (`catalog.manage`, super admin only)
- `PATCH /wholesaler/store` for city and about text; optional `city` at registration
- Plain-text sanitiser for all wholesaler-supplied text

### Decisions
- Prescription and controlled drugs are flagged on the product (PRD answer 2). Prescription checking arrives with checkout
- Removing a product archives it so past orders can still point at it
- Image keys must sit under the wholesaler's own folder
- Search and store lists use one SQL query with a window count instead of a second count query

## 0.2.0 - 2026-11-22

Phase 1 foundation.

### Added
- Fastify 5 API with helmet, CORS limited to the web origin and its subdomains, cookies, JWT and rate limits
- `001_foundation.sql`: users, buyer and wholesaler profiles, verification submissions, refresh tokens, password resets, versioned platform settings, append-only audit log, deny-all RLS
- Auth: register (registration number required), login, refresh rotation, logout, password reset
- Verification review flow with legal transitions and `revoked` for admin revocation (PRD answers 1 and 4)
- Admin: user list, suspend and block with immediate session revocation, password reset trigger, audit log
- Settings: buyer fee, withdrawal fee, uniform delivery fee (PRD answer 3), hold hours, coins per naira, reserved slugs; every save is a new version
- Admin sub-role permission map shared by all guards
- Helpers: kobo and basis point money maths, `ezm-` payment reference, Lagos date, registration number normalisation
- Unit tests for money, refs, normalisation and permissions

### Decisions
- Percentages stored as basis points, not decimals, to avoid float drift
- `platform_settings` is insert-only so past versions can never change
- An admin cannot change their own status
- Rejected and revoked submissions end the review; the user resubmits with corrected details
- Login compares against a real hash for unknown emails so timing does not reveal which emails exist
