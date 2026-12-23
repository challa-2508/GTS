# GTS Project Status Report

**Report date:** 23 December 2026
**Prepared for:** GTS team

## 1. Executive summary

GTS now has a working public enquiry flow, a protected staff workflow foundation, and a Staff/Admin dashboard with a user-friendly Staff directory available for local testing.

The main backend and dashboard work has been validated against the **local Supabase stack**. No hosted Supabase migration or hosted Auth configuration has been changed. Temporary test accounts and enquiry fixtures used during integration testing have been removed.

The project is currently in the **local validation/staging preparation** stage, not the hosted production rollout stage.

## 2. Work completed

### Public website and enquiry backend

- GTS public website pages are established.
- Contact and tender enquiry forms use Supabase Edge Functions.
- Submission endpoints are protected by:
  - Cloudflare Turnstile
  - Database rate limiting
  - Idempotency checks
- Resend notification handling uses a notification outbox and worker.
- Public submission logic and validation have local test coverage.

### Staff workflow foundation

The staff workflow migration provides:

- Staff profiles and role information
- Staff/Admin role separation
- Enquiry work items
- Internal notes
- Follow-ups
- Activity history
- Document metadata
- Admin audit events
- Email delivery events
- Database retention rules
- RLS-based enquiry access
- Protected workflow RPC operations

The workflow migration was applied and validated in the local Supabase database. Its database test suite passed.

### Staff and Admin dashboard

Created:

- `staff-login.html`
- `staff-dashboard.html`
- `staff-dashboard.js`
- `staff-dashboard.css`
- `staff-dashboard-logic.mjs`
- `staff-dashboard-logic.test.mjs`

Dashboard capabilities:

- Email/password Staff sign-in
- Password recovery entry point
- TOTP enrollment and verification
- Enquiry search and filtering
- Enquiry pagination
- Staff view of assigned enquiries
- Admin view and assignment controls
- Admin assignment using a directory of active Staff names and email addresses
- Staff invitations, role changes, and account activation controls for Admins
- Admin priority controls
- Permitted status transitions
- Internal notes
- Follow-ups
- Activity history
- Role-aware UI controls
- Admin MFA/AAL2 enforcement for protected Admin operations

The Staff login page links into the dashboard after successful authentication.

### Admin bootstrap

Added a local, operator-only initial Admin bootstrap migration. It:

- Requires an existing Supabase Auth user
- Requires the trusted `gts_rpc_owner` database role
- Prevents bootstrap when any Admin profile already exists
- Uses an advisory transaction lock to serialize simultaneous attempts
- Creates the Admin profile and bootstrap audit event atomically
- Does not create Auth accounts or passwords
- Does not expose an Auth signup or browser-callable bootstrap endpoint

The migration is intentionally local-development-only until separately reviewed for production use.

## 3. Validation completed

### Database validation

- The staff workflow, initial Admin bootstrap, and Staff directory migrations were applied to the local database.
- All eight migrations recorded locally were confirmed.
- Four database test files passed with 197 assertions.
- Staff/Admin RLS and workflow permissions were validated.
- The SQL test fixtures use transactions or controlled cleanup, so they do not remain in the database.

### Dashboard and Node validation

- All 26 Node tests passed, including Staff invitation authorization and cleanup cases.
- JavaScript syntax checks passed.
- HTML element/ID checks passed.
- `git diff --check` passed.
- Status-transition logic was tested for permitted transitions and Admin reopen rules.

### Local Auth/API integration

Local Staff and Admin integration was validated, including:

- Staff and Admin sign-in
- Admin TOTP/AAL2 behavior
- Staff access only to assigned enquiries
- Admin visibility of assignable enquiries
- Enquiry assignment
- Status changes
- Internal notes
- Follow-ups
- Priority changes
- Staff denial of an Admin-only operation

An apparent initial false positive for an unassigned enquiry was traced to PowerShell response handling; the rerun correctly confirmed that the API returned no unassigned data to Staff.

Temporary Staff/Admin accounts and synthetic enquiry fixtures were removed after testing. Cleanup was verified.

## 4. Security and data boundaries

- Dashboard reads use Row Level Security.
- Workflow writes use protected database RPC functions.
- Browser code uses only the public publishable key.
- No service-role key is stored in browser code.
- Database RLS and MFA/role checks remain the authorization boundary.
- Admin operations require `aal2`.
- Uploads are not enabled.

### Upload status

Document metadata support exists, but:

- There is no Storage bucket workflow
- There is no upload endpoint
- There is no malware scanning workflow
- Signed URLs are not currently issued

Uploads must remain disabled until private storage, authorization and malware scanning are implemented and validated.

## 5. Not yet completed

The following items remain before production rollout:

- Signed-in browser testing with approved real Staff/Admin accounts
- Optional initial-Admin concurrency test execution
- Hosted Staff invitation Edge Function deployment and Auth email configuration
- Hosted Supabase migration review and deployment
- Hosted Auth production configuration
- Hosted email recovery/provider configuration
- Production security review
- Staging deployment and smoke testing
- Private Storage and malware-scanning implementation, if uploads are required

The optional Admin-bootstrap concurrency test has **not been run** yet.

## 6. Recommended next steps

1. Run the Admin-bootstrap concurrency test only against a separate disposable local database.
2. Create approved staging Staff/Admin accounts.
3. Perform a signed-in browser smoke test covering the main dashboard workflows.
4. Complete a production migration and rollback review.
5. Configure hosted Auth redirect URLs and a trusted hosted email provider.
6. Apply reviewed migrations to staging, perform final validation, and then consider production deployment.

Do not enable hosted migration, production account provisioning or uploads before the above review and approval steps are complete.

## 7. Important restrictions

- No hosted Supabase migrations have been applied.
- No hosted Auth settings have been changed.
- No production Staff or Admin accounts were created.
- A GitHub Pages Actions workflow is configured to publish a curated website artifact on pushes to `main`; the staff backend is still local/staging foundation work.
- Temporary test data has been removed.
- The staff workflow and Admin bootstrap should be treated as **local/staging foundation work**, not production-ready until reviewed and deployed.

## 8. Main implementation files

- `staff-login.html`
- `staff-dashboard.html`
- `staff-dashboard.js`
- `staff-dashboard.css`
- `staff-dashboard-logic.mjs`
- `staff-dashboard-logic.test.mjs`
- `supabase/migrations/20261223100000_add_staff_directory.sql`
- `supabase/migrations/20261223101000_fix_staff_directory_rpc.sql`
- `supabase/functions/invite-staff/index.ts`
- `.github/workflows/deploy-pages.yml`
- `supabase/migrations/20261216174500_add_staff_workflow_foundation.sql`
- `supabase/migrations/20261216204100_grant_auth_helper_permissions_to_gts_rpc_owner.sql`
- `supabase/migrations/20261216204940_grant_auth_schema_usage_to_gts_rpc_owner.sql`
- `supabase/migrations/20261216215700_add_initial_admin_bootstrap.sql`
- `supabase/tests/database/admin_bootstrap_concurrency.test.ps1`
- `supabase/README.md`
