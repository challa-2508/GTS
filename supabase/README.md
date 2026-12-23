# GTS enquiry backend

This backend supports the existing static Contact and Tender forms through
Supabase Edge Functions and PostgreSQL. Resend sends GTS notifications through
an outbox worker. Cloudflare Turnstile and database rate limits protect both
submission endpoints. A local staff-workflow migration adds role-aware enquiry
access and internal workflow tables. Standalone staff sign-in and dashboard
pages support authorized enquiry work for existing accounts. Uploads are not
enabled.

## Staff workflow

`migrations/20261216174500_add_staff_workflow_foundation.sql` is an additive
local migration. It adds staff profiles, work items, notes, follow-ups,
activity events, document metadata, Admin audit events and email delivery
events while preserving the existing public submission RPCs and notification
outbox. Admin operations require an `aal2` Auth session; Staff access is limited
to assigned enquiries. The migration also backfills one work item per existing
enquiry and creates one for each newly accepted enquiry.

The migration has been applied to the local Supabase stack and passed the
database test suite. It has not been applied to the hosted project and is not
production-ready. The dashboard reads data under RLS and uses the migration's
MFA- and role-checked RPCs for workflow changes. Admin assignment choices use
the active Staff account's Supabase user ID; staff account provisioning remains
a trusted operator task.

The migration does not create staff Auth accounts, a Storage bucket, upload
endpoints, malware scanning or reminder dispatch. The
`gts-private` Storage policy allows reads only for clean, authorized documents;
it deliberately adds no upload, update or delete policy. Any future bucket
must be private, and signed URLs must be issued only after authorization.
Before uploads can be enabled, implement and validate the scanner and
server-side Storage workflow.
The metadata constraints currently allow PDF, Word, Excel, JPEG and PNG files
up to 20 MiB. Document retention is assigned from the configured policy when
metadata is created; note, task, activity and email-delivery retention defaults
are 365 days, and metadata-only Admin audit history defaults to 2,555 days.
Source-enquiry cleanup waits until its separately retained notes, tasks,
activity, documents and delivery events have expired; it also leaves pending
or processing notification outbox rows intact. Once related retention periods
have elapsed, source deletion cascades to its work item and remaining linked
records.

## Staff sign-in

`staff-login.html` provides email/password sign-in, password recovery, and TOTP
enrollment and verification for existing active staff profiles.
`staff-dashboard.html` provides authorized enquiry review, workflow status
changes, internal notes, follow-ups, activity history, and Admin assignment
and priority controls. Admins can invite users as Staff, change a profile's
Staff/Admin role, and deactivate or reactivate access. The invitation Edge
Function requires an authenticated active Admin with `aal2`; it creates Auth
users server-side and uses the existing audited profile-management RPC.
Invitations always create Staff profiles; promoting an account to Admin is a
separate MFA-protected action. Public signup remains disabled.

The pages use only the public Supabase publishable key from
`backend-config.js`; never put a service-role key in browser code. Database row
level security and the `aal2` checks remain the authorization boundary; hiding
a page in the browser is not access control. The invitation redirect must be
allowed in Supabase Auth and match `GTS_STAFF_INVITE_REDIRECT_URL`.

Password recovery returns through `auth-callback.html`. The local Supabase
configuration allowlists its local callback URL. Before enabling recovery on
the hosted project, add
`https://groundtosuperstructure.com/auth-callback.html` to the hosted Auth
redirect allowlist and configure a trusted email delivery provider. Production
Auth settings have not been changed.

## Local-only first Admin bootstrap

The private function
`private.bootstrap_initial_gts_admin(uuid)` is a local database operator
operation, not an Auth signup flow or a browser-callable RPC. It accepts an
existing Auth user ID, refuses if any Admin profile already exists (including
an inactive one), and writes the Admin profile and its audit event atomically.
It serializes attempts with a transaction-level advisory lock. It does not
create an Auth user or create or change a password.
The initial bootstrap audit event has `actor_user_id = NULL` by design because
it is created through a trusted database operator process, not by an
authenticated application user. The database event records the bootstrap
action and source, but it does not independently identify the human operator.
Human-operator accountability must come from separate controlled operator
processes or logs.

Create the intended Auth account separately through a trusted Auth
administrator process. Verify the intended person's control of the GTS
mailbox out of band before proceeding. Local email confirmations are disabled
for development, so a locally auto-confirmed email is not proof of identity.
Do not enable public signup for this operation.

For local development only, use a trusted local database operator session
that can assume `gts_rpc_owner`. After reviewing the target Auth user ID, run
the operation in one transaction:

```sql
begin;
set local role gts_rpc_owner;
select private.bootstrap_initial_gts_admin('AUTH-USER-UUID'::uuid);
commit;
```

Replace the placeholder with the existing Auth user's UUID. If the operation
raises an error, roll back the transaction; do not retry by changing roles or
granting client privileges. This relies on the existing local `postgres` to
`gts_rpc_owner` membership; if `SET LOCAL ROLE` is denied, stop and inspect the
local role setup rather than adding memberships. A successful call
permanently closes the normal bootstrap path while its Admin profile remains,
even if that profile is later disabled. Subsequent profile changes must use
the existing Admin MFA-protected management operation.

The bootstrap database test requires an isolated, unbootstrapped test database:
it verifies first-use behavior and must not be run against a database that
already contains an Admin profile or real local user data. The workflow test
also checks that its fixed synthetic Auth fixture IDs and emails are unused
before inserting them.

The SQL tests use `BEGIN`/`ROLLBACK`, so their generated Auth, profile, audit,
trigger and workflow fixtures do not persist. The bootstrap test intentionally
fails before fixture creation if any Admin profile already exists; run it only
in a separate, unbootstrapped disposable database.

For an actual two-session check, the optional
`tests/database/admin_bootstrap_concurrency.test.ps1` script requires Windows
PowerShell, `psql`, Docker Desktop, the workspace's running Supabase database
container, and a disposable local database with no Admin profiles or prior
`initial_admin_bootstrap` audit events. It connects only to
`127.0.0.1:54322` (or the configured local `[db].port`) and database `postgres`,
and requires the operator to provide the exact confirmation phrase shown below.
Before writing fixtures it verifies the workspace `project_id`, the matching
running `supabase_db_<project_id>` container, its container and image IDs, the
Supabase PostgreSQL image reference, the configured local port binding, and
the container's network addresses. It also requires Docker's active context
to use a local Windows named-pipe endpoint and rejects remote Docker contexts
and any `DOCKER_HOST` override that points elsewhere. It rechecks the context
and container identity before each short-lived test or cleanup connection;
each database connection also checks `inet_server_addr()`. It pins both
`PGHOST` and `PGHOSTADDR` to loopback and clears libpq service/options
overrides. These checks reject a direct hosted URL and ordinary forwarded
connection, but are not cryptographic attestation; a modified or proxying
local container that presents matching Docker identity and network details
could evade them. Keep the database URL in the process environment and do not
print it.

The test uses two bootstrap `psql` sessions plus a controller session. The
controller first holds a separate two-key advisory lock. The first bootstrap
session creates its uncommitted profile and audit event, holds the bootstrap
transaction lock, and then blocks on the controller's gate. The harness
confirms both locks, starts the second bootstrap session, and joins its
ungranted `pg_locks` request to the first session's granted row for the exact
bootstrap lock key. Only then does it release the controller gate, allowing
the first transaction to commit and the second to be denied. There is no
fixed-duration sleep used to coordinate the sessions; bounded polling
deadlines fail the test if a synchronization state is not observed. It then
verifies the global Admin and bootstrap-audit counts, as well as which
synthetic user won.

Run it only against a throwaway local database:

```powershell
$env:GTS_BOOTSTRAP_TEST_DATABASE_URL = '<local disposable PostgreSQL URL>'
.\supabase\tests\database\admin_bootstrap_concurrency.test.ps1 `
  -ConfirmDisposableDatabase 'I CONFIRM THIS IS A DISPOSABLE LOCAL DATABASE'
```

Each synthetic Auth user is inserted inside its own bootstrap session
transaction. The losing session's expected denial aborts its transaction, so
its Auth row rolls back. On success, the script intentionally retains the
first synthetic Auth user, active Admin profile and audit event.

If a handled failure occurs, the `finally` path stops both psql sessions and
waits until their database backends have disappeared, so open transactions
roll back before the controller is closed. It then closes the controller and
verifies that the advisory gate lock is released. Fixture cleanup runs only
after rollback and controller/lock closure are confirmed. If rollback or
controller closure cannot be confirmed, it skips fixture cleanup and reports
manual disposable-database inspection is required. Successful test cleanup
retains the normal winning fixture, removes generated losing or unprofiled
fixtures, and preserves unexpected profiles and their audit records for
operator inspection.

Abrupt termination of PowerShell or the machine can bypass `finally`; the
controller and database state are not guaranteed in that case. Inspect and
discard the disposable database after any interruption. Never point the script
at a data-bearing or hosted database.

This is a local development foundation only. It has been applied and tested
against the local Supabase stack, but has not been applied to the hosted project
and is not production-ready. Do not apply it to hosted Supabase or use it for
production account provisioning without a separate security review and
explicit approval.

Apply it only through the Supabase migration runner. The migration fails closed
if migration-owned relations, functions, policies, triggers, constraints or
indexes already exist; if that guard fires, inspect the local migration history
and database state instead of manually re-running or removing objects. The
enquiry backfill itself uses the existing source IDs to avoid duplicate work
items and initial activity events.

There is no automatic down migration. Before applying the migration to an
existing database, take a database snapshot or backup and verify that it can be
restored to a disposable database. Do not attempt rollback by manually dropping
tables or constraints; recover from the verified pre-migration backup or use a
reviewed forward migration. A local `migration up` preserves rows but changes
the schema and backfills work items, so it still requires a recoverable backup.

## Local configuration

Do not put privileged credentials in the repository or browser configuration.
The ignored `supabase/functions/.env` file is for local Edge Function secrets.
The ignored root `backend-config.js` file contains only public browser settings:
the Supabase project URL, publishable/anon key and Turnstile site key. Use
`backend-config.example.js` as its starting point. Never put the service-role
key, Resend key, Turnstile secret, HMAC keys or worker secret in that file.
When using `supabase functions serve`, the CLI supplies the reserved
`SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` values from
the local stack.
Do not add them to `supabase/functions/.env`; the CLI skips variables beginning
with `SUPABASE_`.

Local Edge Function variables:

| Variable | Use |
| --- | --- |
| `SUPABASE_URL` | Local Supabase project URL |
| `SUPABASE_ANON_KEY` | Runtime-provided public key for authenticated, user-scoped RPC checks |
| `SUPABASE_SERVICE_ROLE_KEY` | Server-only access to the approved RPCs |
| `GTS_ALLOWED_ORIGINS` | Exact comma-separated browser origins |
| `GTS_STAFF_INVITE_REDIRECT_URL` | Exact allowed `auth-callback.html` URL for Staff invitation emails |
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

3. Apply pending migrations to the running **local** database, then run the
   database tests:

   ```powershell
   npx supabase migration up
   npx supabase test db
   ```

   `migration up` applies pending migrations without resetting the local
   database. Review the pending migration files before running it. Do not add
   `--linked` or use `db push` for this local workflow; never reset the local
   database when preserving its existing data.

   The database tests verify RLS and permissions, atomic duplicate/conflict
   outcomes, rate-limit accounting, outbox creation and expired-lease reclaim.
   The staff workflow tests additionally cover assigned-only access, Admin MFA,
   work-item creation, workflow history, optimistic locking, document
   constraints and delivery-event idempotency.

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
   node --test supabase/functions/_shared/validation.test.mjs supabase/functions/_shared/crypto.test.mjs supabase/functions/_shared/notifications.test.mjs supabase/functions/_shared/turnstile.test.mjs supabase/functions/_shared/submit.test.mjs supabase/functions/_shared/staff-invitations.test.mjs staff-dashboard-logic.test.mjs
   node --check script.js
   node --check staff-auth.js
   node --check staff-dashboard.js
   npx deno check supabase/functions/contact-enquiry/index.ts supabase/functions/tender-enquiry/index.ts supabase/functions/dispatch-enquiry-notifications/index.ts supabase/functions/invite-staff/index.ts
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

The current local database suite passes 194 assertions against the local
Supabase/PostgreSQL service. No migration has been applied to any remote
project.
