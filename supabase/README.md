# GTS enquiry backend

This backend supports the existing static Contact and Tender forms through
Supabase Edge Functions and PostgreSQL. Resend sends GTS notifications through
an outbox worker. Cloudflare Turnstile and database rate limits protect both
submission endpoints. No enquiry-reading endpoint, document upload or admin
dashboard is included.

## Local configuration

Do not put privileged credentials in the repository or browser configuration.
The ignored `supabase/functions/.env` file is for local Edge Function secrets.
The ignored root `backend-config.js` file contains only public browser settings:
the Supabase project URL, publishable/anon key and Turnstile site key. Use
`backend-config.example.js` as its starting point. Never put the service-role
key, Resend key, Turnstile secret, HMAC keys or worker secret in that file.
When using `supabase functions serve`, the CLI supplies the reserved
`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` values from the local stack.
Do not add them to `supabase/functions/.env`; the CLI skips variables beginning
with `SUPABASE_`.

Local Edge Function variables:

| Variable | Use |
| --- | --- |
| `SUPABASE_URL` | Local Supabase project URL |
| `SUPABASE_SERVICE_ROLE_KEY` | Server-only access to the approved RPCs |
| `GTS_ALLOWED_ORIGINS` | Exact comma-separated browser origins |
| `TURNSTILE_SECRET_KEY` | Server-only Turnstile verification secret |
| `TURNSTILE_EXPECTED_HOSTNAME` | Exact hostname expected in Turnstile results |
| `TURNSTILE_TEST_MODE` | Optional local-only test compatibility; must be `true` only with Cloudflare's published dummy secret, `example.com`, and local Supabase/origins |
| `PRIVACY_NOTICE_VERSION` | Must match `gts-enquiry-privacy-v1` in the function code |
| `IDEMPOTENCY_HMAC_KEYS_JSON` | Version-to-secret JSON map; each secret must be at least 32 bytes |
| `IDEMPOTENCY_HMAC_ACTIVE_VERSION` | Version used for newly stored fingerprints |
| `RATE_LIMIT_HMAC_KEYS_JSON` | Version-to-secret JSON map; each secret must be at least 32 bytes |
| `RATE_LIMIT_HMAC_ACTIVE_VERSION` | Active version for rate-limit subjects |
| `INTERNAL_WORKER_SECRET` | Worker authentication secret; at least 32 characters |
| `RESEND_API_KEY` | Server-only Resend credential |
| `GTS_ENQUIRY_TO` | Approved GTS notification recipient |
| `GTS_FROM_EMAIL` | Sender on GTS's verified Resend domain |

Use synthetic values and Cloudflare's documented test keys for local tests.
Do not run the notification worker against a real Resend account unless GTS has
approved the sender and recipient. Secrets must be supplied out of band and
must never be copied into terminal transcripts, source control or browser code.

## Local testing

Prerequisites are Node.js, the Supabase CLI through `npx`, and Docker Desktop
(required by the local Supabase database).

1. Start the local Supabase stack:

   ```powershell
   npx supabase start
   npx supabase status
   ```

   This workspace uses API port `54331` because Docker could not bind the
   default `54321` on this machine. Use the URL printed by `supabase status`
   rather than assuming the default port. If startup reports that a port is
   unavailable, check for conflicts before choosing another free API port in
   `supabase/config.toml`. A restarting Vector log collector can be inspected
   with `docker logs --tail 80 supabase_vector_gts-backend`; it does not block
   database tests or the core API when those services are healthy.

2. Copy the status output's local project URL and publishable/anon key into the
   ignored `backend-config.js`, and set the Turnstile **site** test key there.
   Create `supabase/functions/.env` with the local variables above. For a local
   static server on port 8000, use exactly:
   `GTS_ALLOWED_ORIGINS=http://127.0.0.1:8000,http://localhost:8000`.
   Set `TURNSTILE_EXPECTED_HOSTNAME=127.0.0.1` when using that hostname.

3. Apply migrations and run database tests:

   ```powershell
   npx supabase test db
   ```

   The database tests verify RLS and permissions, atomic duplicate/conflict
   outcomes, rate-limit accounting, outbox creation and expired-lease reclaim.

4. In one terminal, serve Edge Functions:

   ```powershell
   npx supabase functions serve --env-file supabase/functions/.env
   ```

   In another terminal, serve the static frontend:

   ```powershell
   python -m http.server 8000 --bind 127.0.0.1
   ```

   Open `http://127.0.0.1:8000/contact.html` or
   `http://127.0.0.1:8000/tenders.html`. Use Turnstile's test site/secret keys.
   Do not select files: uploads are intentionally blocked. Confirm successful
   submissions return a reference and are recorded only once.

5. To test idempotency and limits, submit the same JSON and idempotency key
   concurrently to the local endpoint. Both responses should contain the same
   reference; a changed payload with that key should return 409. Three distinct
   requests for one email within 15 minutes should be accepted and the fourth
   rate-limited. An identical retry must not consume another allowance.

6. To test failures, stop the local database while submitting (safe 503 with no
   enquiry), make the database RPC return an error (safe 503), use invalid
   Turnstile test configuration (rejected before insertion), and use the
   notification helper tests for Resend network/5xx failures. Verify a worker
   crash leaves a processing lease that is reclaimed after five minutes, and
   that a failed database completion is reclaimed after lease expiry. Never use
   a real recipient for failure testing.

7. Run the standalone checks:

   ```powershell
   node --test supabase/functions/_shared/validation.test.mjs supabase/functions/_shared/crypto.test.mjs supabase/functions/_shared/notifications.test.mjs
   node --test supabase/functions/_shared/turnstile.test.mjs
   node --check script.js
   npx deno check supabase/functions/contact-enquiry/index.ts supabase/functions/tender-enquiry/index.ts supabase/functions/dispatch-enquiry-notifications/index.ts
   git diff --check
   ```

## Operational behavior

- Enquiry insertion, fingerprint-based idempotency, rate-limit counters and
  outbox insertion run in one transaction through restricted RPCs. Limits use
  fixed UTC windows: 3 per email per 15 minutes, 10 per email per 24 hours, and
  60 per workflow per minute. Invalid submissions and duplicate retries do not
  consume an allowance. Email HMACs are stored instead of raw addresses in
  rate-limit rows; raw IP addresses are not stored.
- HMAC rotation is versioned. Keep old fingerprint keys in the Edge Function
  key map until all records bearing that version have expired; retries are
  checked against the key/format version stored on their original enquiry.
  During rate-limit-key rotation, keep both old and new keys available so the
  function dual-checks and dual-writes active fixed windows. Retire the old
  rate-limit key only after the longest (24-hour) window and cleanup grace have
  elapsed.
- The optional `TURNSTILE_TEST_MODE=true` accepts Cloudflare's documented dummy
  response only when the exact dummy secret, `example.com` hostname, and local
  Supabase URL plus localhost origins are configured. Do not enable this mode
  remotely. Normal Turnstile checks still require the expected hostname and
  action.
- Outbox claims include due pending rows and processing rows with expired
  leases. Claims use `FOR UPDATE SKIP LOCKED`, increment attempts, and replace
  the lease token. Provider retries reuse the same Resend idempotency key and
  stop after 8 attempts or 20 hours, before Resend's 24-hour idempotency window.
  Rows that reach the cutoff are marked failed for reconciliation, not
  automatically resent.
- The retention migration seeds 365 days for both workflows and schedules
  daily cleanup at 02:15 UTC. This retention duration is provisional and must
  be approved by GTS before production use. Deleting an enquiry cascades to its
  outbox row; expired rate-limit rows are also purged.
- The privacy acknowledgement is an acknowledgement, not legal consent.
  Wording and notice version `gts-enquiry-privacy-v1` are provisional and must
  be approved before live use.
- `private` is not included in the Supabase Data API's exposed schemas.
  `service_role` can call only the approved submission and worker RPCs and has
  no direct enquiry/private-table grants.

## Deployment checklist (not run)

No remote project, production configuration or paid service has been changed.
Do not perform these steps until GTS explicitly approves remote deployment:

1. Approve the Privacy Notice wording/version, 365-day retention, exact allowed
   website origins, verified Resend sending domain, and notification recipient.
2. Create/configure the Supabase, Cloudflare and Resend accounts and keys through
   their secure dashboards. Add Edge Function values with
   `npx supabase secrets set --env-file supabase/functions/.env`.
3. Link the approved Supabase project, review the migration diff, then apply
   migrations with `npx supabase db push`.
4. Deploy `contact-enquiry`, `tender-enquiry` and
   `dispatch-enquiry-notifications`. Confirm JWT verification remains disabled
   only for these endpoints, which enforce their own origin, Turnstile and
   worker-secret checks.
5. Store `gts_supabase_url` and `gts_worker_secret` in Supabase Vault, then run
   `supabase/schedule_notifications.sql` once to schedule the worker. Confirm
   both the minute worker and daily retention jobs are active.
6. Provide the public browser values through a deployment-time generated
   `backend-config.js` artifact for GitHub Pages. Do not commit the generated
   file or any privileged secrets. Test the production domains, CORS, Turnstile
   hostname/action, notifications and database permissions before accepting
   public enquiries.

The current local database tests have not run because Docker and a local
Supabase/PostgreSQL service are unavailable in this environment. No migration
has been applied to any remote project.
