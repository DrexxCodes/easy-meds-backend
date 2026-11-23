# Easy Meds API

Fastify + TypeScript API. It is the only service that talks to Postgres (Supabase used as plain managed Postgres), storage and Paystack.

## Run it

```bash
cp .env.example .env      # fill DATABASE_URL and a 32+ character JWT_SECRET
npm install
npm run migrate           # applies migrations/*.sql in order
npm run seed:admin        # creates the first super admin from SEED_ADMIN_* values
npm run dev
npm test                  # unit tests for pure logic
npm run typecheck
```

## Status: Phase 2 (catalog and storefronts)

Done: auth, roles and permissions, verification review, versioned settings, append-only audit log, catalog, search, storefront data, wholesaler product management, image upload URLs.
Not started: checkout, payments, wallet, loyalty, analytics (see section 16 of the PRD).

## Layout

```text
src/
  config/         env parsing, constants
  modules/<area>/ routes.ts (parse input, call service), service.ts (rules), repo.ts (SQL), schema.ts, types.ts
    auth users verification settings admin catalog products categories wholesalers
  shared/         db, errors, guards, money, refs, time, security, validation, permissions
  scripts/        seed-admin
migrations/       plain SQL, applied in filename order
```

## Endpoints

| Method and path | Who |
| --- | --- |
| `POST /auth/register`, `/auth/login`, `/auth/refresh`, `/auth/logout` | public |
| `POST /auth/reset-password`, `/auth/reset-password/confirm` | public |
| `GET /me` | any signed in user |
| `GET /verification/me`, `POST /verification` (resubmit after rejection or revocation) | customer, wholesaler |
| `GET /admin/verifications?status=`, `POST /admin/verifications/:id/decision` | super admin, verifier |
| `GET /admin/users`, `PATCH /admin/users/:id/status` | view: any admin. status: super admin only |
| `POST /admin/users/:id/reset` | super admin, support |
| `GET /admin/settings`, `PUT /admin/settings` | view: super admin, finance. edit: super admin |
| `GET /admin/audit-log` | super admin |
| `GET /categories`, `/products`, `/products/:id`, `/stores/:slug`, `/stores/:slug/products` | public |
| `POST /products`, `PATCH /products/:id`, `DELETE /products/:id`, `POST /uploads/product-image` | verified wholesaler |
| `GET /wholesaler/products`, `GET /wholesaler/products/:id`, `PATCH /wholesaler/store` | wholesaler |
| `GET/POST /admin/categories`, `PATCH /admin/categories/:id` | super admin |
| `GET /health` | public |

Product list query: `q`, `category` (slug), `sort` (`recent`, `price_asc`, `price_desc`), `page`, `pageSize`.

Errors are always `{ error: { code, message, fields? } }`.

## Rules worth knowing

- Money is integer kobo. Percentages are integer basis points (250 = 2.5%).
- Sessions: 15 minute access JWT in an httpOnly cookie, 30 day rotating refresh token (hashed in the database). Set `COOKIE_DOMAIN=.easymeds.ng` in production.
- Every request re-reads the account row, so a suspension or block applies immediately.
- `admin_audit_log` and `platform_settings` reject UPDATE and DELETE through triggers. A settings save inserts a new version.
- Registration numbers are normalised (upper case, no spaces or dashes) and unique across accounts.
- Password reset tokens are created but not emailed yet. In development they are written to the log. Email delivery is a later phase.
