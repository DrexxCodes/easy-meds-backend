# Changelog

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
