begin;

grant usage on schema extensions to gts_rpc_owner;

do $bootstrap_test_precondition$
begin
  if exists (
    select 1
    from public.staff_profiles
    where role = 'admin'
  ) then
    raise exception using errcode = '55000',
      message = 'admin_bootstrap.test.sql requires an isolated database with no Admin profiles';
  end if;
end
$bootstrap_test_precondition$;

select no_plan();

select ok(
  not has_schema_privilege('anon', 'private', 'usage')
    and not has_schema_privilege('authenticated', 'private', 'usage')
    and not has_schema_privilege('service_role', 'private', 'usage'),
  'private schema is unavailable to application roles'
);
select ok(
  has_function_privilege(
    'gts_rpc_owner',
    'private.bootstrap_initial_gts_admin(uuid)',
    'execute'
  )
    and not has_function_privilege(
      'anon',
      'private.bootstrap_initial_gts_admin(uuid)',
      'execute'
    )
    and not has_function_privilege(
      'authenticated',
      'private.bootstrap_initial_gts_admin(uuid)',
      'execute'
    )
    and not has_function_privilege(
      'service_role',
      'private.bootstrap_initial_gts_admin(uuid)',
      'execute'
    ),
  'only gts_rpc_owner has bootstrap function execution privileges'
);
select ok(
  not exists (
    select 1
    from pg_catalog.aclexplode(
      coalesce(
        (select p.proacl
          from pg_catalog.pg_proc as p
          where p.oid =
            'private.bootstrap_initial_gts_admin(uuid)'::regprocedure),
        pg_catalog.acldefault(
          'f',
          (select p.proowner
            from pg_catalog.pg_proc as p
            where p.oid =
              'private.bootstrap_initial_gts_admin(uuid)'::regprocedure)
        )
      )
    ) as acl
    where acl.grantee = 0
      and acl.privilege_type = 'EXECUTE'
  ),
  'PUBLIC cannot execute the bootstrap function'
);
select set_config('gts.test_bootstrap_admin_id', gen_random_uuid()::text, true);
select set_config('gts.test_bootstrap_staff_id', gen_random_uuid()::text, true);
select set_config('gts.test_bootstrap_missing_id', gen_random_uuid()::text, true);
select set_config('gts.test_bootstrap_audit_fail_id', gen_random_uuid()::text, true);

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
values
  (
    current_setting('gts.test_bootstrap_admin_id')::uuid,
    'authenticated', 'authenticated',
    'bootstrap-admin@example.test', '', now(), '{}'::jsonb, '{}'::jsonb,
    now(), now()
  ),
  (
    current_setting('gts.test_bootstrap_staff_id')::uuid,
    'authenticated', 'authenticated',
    'bootstrap-staff@example.test', '', now(), '{}'::jsonb, '{}'::jsonb,
    now(), now()
  ),
  (
    current_setting('gts.test_bootstrap_audit_fail_id')::uuid,
    'authenticated', 'authenticated',
    'bootstrap-audit-fail@example.test', '', now(), '{}'::jsonb, '{}'::jsonb,
    now(), now()
  );

insert into public.staff_profiles (user_id, role)
values (
  current_setting('gts.test_bootstrap_staff_id')::uuid,
  'staff'
);

select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_admin_id')
  ),
  '42501',
  'assume gts_rpc_owner before bootstrapping the initial Admin',
  'a database session must explicitly assume gts_rpc_owner'
);

set local role anon;
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_admin_id')
  ),
  '42501',
  null,
  'anonymous role cannot execute initial Admin bootstrap'
);
reset role;

set local role authenticated;
select set_config(
  'request.jwt.claim.sub',
  current_setting('gts.test_bootstrap_staff_id'),
  true
);
select set_config(
  'request.jwt.claims',
  jsonb_build_object(
    'sub', current_setting('gts.test_bootstrap_staff_id'),
    'role', 'authenticated',
    'aal', 'aal1'
  )::text,
  true
);
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_admin_id')
  ),
  '42501',
  null,
  'authenticated Staff cannot execute initial Admin bootstrap'
);
select throws_ok(
  format(
    'select public.manage_gts_staff_profile(%L::uuid, %L, true)',
    current_setting('gts.test_bootstrap_staff_id'),
    'admin'
  ),
  '42501',
  'admin MFA required',
  'authenticated Staff cannot promote a profile to Admin'
);
reset role;

set local role service_role;
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_admin_id')
  ),
  '42501',
  null,
  'service_role cannot execute initial Admin bootstrap'
);
reset role;

set local role gts_rpc_owner;
select throws_ok(
  'select private.bootstrap_initial_gts_admin(null::uuid)',
  '22023'::character(5),
  'Auth user ID is required',
  'bootstrap rejects a null Auth user ID'
);
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_staff_id')
  ),
  '55000',
  'Auth user already has a staff profile',
  'bootstrap refuses to overwrite an existing Staff profile'
);
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_missing_id')
  ),
  '22023',
  'Auth user does not exist',
  'bootstrap rejects an Auth user UUID that does not exist'
);
select is(
  (select count(*)::integer
    from public.staff_profiles
    where role = 'admin'),
  0,
  'missing Auth user does not create an Admin profile'
);

reset role;
create function public.gts_test_fail_initial_admin_audit()
returns trigger
language plpgsql
set search_path = pg_catalog
as $test_function$
begin
  raise exception using
    errcode = 'P0001',
    message = 'forced initial Admin audit failure';
end
$test_function$;

create trigger gts_test_fail_initial_admin_audit
  before insert on private.admin_audit_events
  for each row execute function public.gts_test_fail_initial_admin_audit();

set local role gts_rpc_owner;
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_audit_fail_id')
  ),
  'P0001',
  'forced initial Admin audit failure',
  'audit insertion failure aborts bootstrap'
);
select is(
  (select count(*)::integer
    from public.staff_profiles
    where user_id =
      current_setting('gts.test_bootstrap_audit_fail_id')::uuid),
  0,
  'audit insertion failure rolls back the Admin profile insert'
);
select is(
  (select count(*)::integer
    from private.admin_audit_events
    where target_id =
      current_setting('gts.test_bootstrap_audit_fail_id')::uuid
      and metadata ->> 'bootstrap_source' = 'initial_admin_bootstrap'),
  0,
  'failed bootstrap leaves no audit event'
);

reset role;
drop trigger gts_test_fail_initial_admin_audit
  on private.admin_audit_events;
drop function public.gts_test_fail_initial_admin_audit();
set local role gts_rpc_owner;

select lives_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_admin_id')
  ),
  'trusted database owner can create the first Admin profile'
);

reset role;
select is(
  (select count(*)::integer
    from public.staff_profiles
    where user_id = current_setting('gts.test_bootstrap_admin_id')::uuid
      and role = 'admin'
      and is_active),
  1,
  'bootstrap creates exactly one active Admin profile for the Auth user'
);
select is(
  (select count(*)::integer
    from private.admin_audit_events
    where actor_user_id is null
      and action = 'staff_profile_created'
      and target_type = 'staff_profile'
      and target_id = current_setting('gts.test_bootstrap_admin_id')::uuid
      and metadata ->> 'bootstrap_source' = 'initial_admin_bootstrap'),
  1,
  'bootstrap records its audit event in the same transaction'
);
select ok(
  exists (
    with expected_lock as (
      select pg_catalog.hashtextextended(
        'gts:initial-admin-bootstrap', 0
      ) as lock_key
    )
    select 1
    from pg_catalog.pg_locks as l
    cross join expected_lock as e
    where l.pid = pg_catalog.pg_backend_pid()
      and l.locktype = 'advisory'
      and l.mode = 'ExclusiveLock'
      and l.granted
      and l.objsubid = 1
      and l.classid = (
        (e.lock_key >> 32) & 4294967295
      )::oid
      and l.objid = (e.lock_key & 4294967295)::oid
  ),
  'bootstrap holds its transaction-level advisory lock until transaction end'
);

set local role gts_rpc_owner;
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_staff_id')
  ),
  '55000',
  'initial Admin bootstrap has already been completed',
  'repeat bootstrap is denied when an Admin profile already exists'
);
update public.staff_profiles
  set is_active = false
  where user_id = current_setting('gts.test_bootstrap_admin_id')::uuid;
select throws_ok(
  format(
    'select private.bootstrap_initial_gts_admin(%L::uuid)',
    current_setting('gts.test_bootstrap_staff_id')
  ),
  '55000',
  'initial Admin bootstrap has already been completed',
  'bootstrap remains denied when the existing Admin profile is inactive'
);
select is(
  (select count(*)::integer
    from public.staff_profiles
    where role = 'admin'),
  1,
  'denied repeated and inactive-Admin attempts create no additional Admin'
);

reset role;
select * from finish();
rollback;
