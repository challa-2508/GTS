begin;

select plan(46);

select ok(
  (select relrowsecurity from pg_catalog.pg_class where oid = 'public.contact_enquiries'::regclass),
  'contact enquiries has RLS enabled'
);
select ok(
  (select relforcerowsecurity from pg_catalog.pg_class where oid = 'public.contact_enquiries'::regclass),
  'contact enquiries forces RLS'
);
select ok(
  (select relrowsecurity from pg_catalog.pg_class where oid = 'public.tender_enquiries'::regclass),
  'tender enquiries has RLS enabled'
);
select ok(
  (select relforcerowsecurity from pg_catalog.pg_class where oid = 'public.tender_enquiries'::regclass),
  'tender enquiries forces RLS'
);

select ok(not has_table_privilege('anon', 'public.contact_enquiries', 'select'), 'anon cannot read contact enquiries');
select ok(not has_table_privilege('anon', 'public.contact_enquiries', 'insert'), 'anon cannot insert contact enquiries');
select ok(has_table_privilege('authenticated', 'public.contact_enquiries', 'select'), 'authenticated reads contact enquiries only through RLS');
select ok(not has_table_privilege('authenticated', 'public.contact_enquiries', 'insert'), 'authenticated cannot insert contact enquiries');
select ok(not has_table_privilege('service_role', 'public.contact_enquiries', 'select'), 'service_role cannot directly read contact enquiries');
select ok(not has_table_privilege('service_role', 'public.contact_enquiries', 'insert'), 'service_role cannot directly insert contact enquiries');
select ok(not has_table_privilege('anon', 'public.tender_enquiries', 'select'), 'anon cannot read tender enquiries');
select ok(not has_table_privilege('anon', 'public.tender_enquiries', 'insert'), 'anon cannot insert tender enquiries');
select ok(has_table_privilege('authenticated', 'public.tender_enquiries', 'select'), 'authenticated reads tender enquiries only through RLS');
select ok(not has_table_privilege('authenticated', 'public.tender_enquiries', 'insert'), 'authenticated cannot insert tender enquiries');
select ok(not has_table_privilege('service_role', 'public.tender_enquiries', 'select'), 'service_role cannot directly read tender enquiries');
select ok(not has_table_privilege('service_role', 'public.tender_enquiries', 'insert'), 'service_role cannot directly insert tender enquiries');

select ok(not has_schema_privilege('anon', 'private', 'usage'), 'private schema is not available to anon');
select ok(not has_schema_privilege('authenticated', 'private', 'usage'), 'private schema is not available to authenticated');
select ok(not has_schema_privilege('service_role', 'private', 'usage'), 'private schema is not available to service_role');

select ok(
  not has_function_privilege(
    'anon',
    'public.submit_contact_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)',
    'execute'
  ),
  'anon cannot execute contact submission RPC'
);
select ok(
  not exists (
    select 1
      from pg_catalog.aclexplode(
        coalesce(
          (select proacl from pg_catalog.pg_proc
            where oid = 'public.submit_contact_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)'::regprocedure),
          pg_catalog.acldefault('f', (
            select proowner from pg_catalog.pg_proc
              where oid = 'public.submit_contact_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)'::regprocedure
          ))
        )
      ) as acl
      where acl.grantee = 0 and acl.privilege_type = 'EXECUTE'
  ),
  'PUBLIC cannot execute contact submission RPC'
);
select ok(
  not has_function_privilege(
    'authenticated',
    'public.submit_tender_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)',
    'execute'
  ),
  'authenticated cannot execute tender submission RPC'
);
select ok(
  not exists (
    select 1
      from pg_catalog.aclexplode(
        coalesce(
          (select proacl from pg_catalog.pg_proc
            where oid = 'public.submit_tender_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)'::regprocedure),
          pg_catalog.acldefault('f', (
            select proowner from pg_catalog.pg_proc
              where oid = 'public.submit_tender_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)'::regprocedure
          ))
        )
      ) as acl
      where acl.grantee = 0 and acl.privilege_type = 'EXECUTE'
  ),
  'PUBLIC cannot execute tender submission RPC'
);
select ok(
  has_function_privilege(
    'service_role',
    'public.submit_contact_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)',
    'execute'
  ),
  'service_role can execute approved contact RPC'
);
select ok(
  has_function_privilege(
    'service_role',
    'public.submit_tender_enquiry(uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)',
    'execute'
  ),
  'service_role can execute approved tender RPC'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.claim_email_notifications(integer)',
    'execute'
  ),
  'anon cannot claim notifications'
);
select ok(
  not has_function_privilege(
    'authenticated',
    'public.complete_email_notification(uuid,uuid,text,text,text,timestamp with time zone)',
    'execute'
  ),
  'authenticated cannot complete notifications'
);
select ok(
  has_function_privilege(
    'service_role',
    'public.claim_email_notifications(integer)',
    'execute'
  ),
  'service_role can execute approved notification claim RPC'
);
select ok(
  has_function_privilege(
    'service_role',
    'public.complete_email_notification(uuid,uuid,text,text,text,timestamp with time zone)',
    'execute'
  ),
  'service_role can execute approved notification completion RPC'
);
select ok(
  not exists (
    select 1
      from pg_catalog.aclexplode(
        coalesce(
          (select proacl from pg_catalog.pg_proc
            where oid = 'public.claim_email_notifications(integer)'::regprocedure),
          pg_catalog.acldefault('f', (
            select proowner from pg_catalog.pg_proc
              where oid = 'public.claim_email_notifications(integer)'::regprocedure
          ))
        )
      ) as acl
      where acl.grantee = 0 and acl.privilege_type = 'EXECUTE'
  ),
  'PUBLIC cannot execute notification claim RPC'
);
select ok(
  not exists (
    select 1
      from pg_catalog.aclexplode(
        coalesce(
          (select proacl from pg_catalog.pg_proc
            where oid = 'public.complete_email_notification(uuid,uuid,text,text,text,timestamp with time zone)'::regprocedure),
          pg_catalog.acldefault('f', (
            select proowner from pg_catalog.pg_proc
              where oid = 'public.complete_email_notification(uuid,uuid,text,text,text,timestamp with time zone)'::regprocedure
          ))
        )
      ) as acl
      where acl.grantee = 0 and acl.privilege_type = 'EXECUTE'
  ),
  'PUBLIC cannot execute notification completion RPC'
);
select ok(
  not has_function_privilege(
    'service_role',
    'private.admit_enquiry(text,uuid,jsonb,smallint,smallint,jsonb,jsonb,smallint,text)',
    'execute'
  ),
  'service_role cannot execute the private admission implementation'
);
select ok(
  not has_function_privilege(
    'service_role',
    'private.claim_email_notifications(integer)',
    'execute'
  ),
  'service_role cannot execute the private notification claim implementation'
);
select ok(
  not has_function_privilege(
    'service_role',
    'private.complete_email_notification(uuid,uuid,text,text,text,timestamp with time zone)',
    'execute'
  ),
  'service_role cannot execute the private notification completion implementation'
);
select ok(
  not has_function_privilege(
    'service_role',
    'private.purge_expired_enquiries()',
    'execute'
  ),
  'service_role cannot execute the private retention implementation'
);
select ok(
  has_table_privilege('gts_rpc_owner', 'public.contact_enquiries', 'select')
    and has_table_privilege('gts_rpc_owner', 'public.contact_enquiries', 'insert')
    and has_table_privilege('gts_rpc_owner', 'public.contact_enquiries', 'delete'),
  'RPC owner has contact enquiry read, insert and retention-delete privileges'
);
select ok(
  has_table_privilege('gts_rpc_owner', 'public.tender_enquiries', 'select')
    and has_table_privilege('gts_rpc_owner', 'public.tender_enquiries', 'insert')
    and has_table_privilege('gts_rpc_owner', 'public.tender_enquiries', 'delete'),
  'RPC owner has tender enquiry read, insert and retention-delete privileges'
);
select ok(
  has_table_privilege('gts_rpc_owner', 'private.rate_limit_windows', 'select')
    and has_table_privilege('gts_rpc_owner', 'private.rate_limit_windows', 'insert')
    and has_table_privilege('gts_rpc_owner', 'private.rate_limit_windows', 'update')
    and has_table_privilege('gts_rpc_owner', 'private.rate_limit_windows', 'delete'),
  'RPC owner has rate-limit table permissions'
);
select ok(
  has_table_privilege('gts_rpc_owner', 'private.email_notification_outbox', 'select')
    and has_table_privilege('gts_rpc_owner', 'private.email_notification_outbox', 'insert')
    and has_table_privilege('gts_rpc_owner', 'private.email_notification_outbox', 'update')
    and has_table_privilege('gts_rpc_owner', 'private.email_notification_outbox', 'delete'),
  'RPC owner has outbox table permissions'
);
select ok(
  has_table_privilege('gts_rpc_owner', 'private.retention_policies', 'select')
    and has_table_privilege('gts_rpc_owner', 'private.retention_policies', 'update'),
  'RPC owner can read and update retention policy'
);
select ok(
  not has_table_privilege('service_role', 'private.email_notification_outbox', 'select'),
  'service_role cannot directly read notification outbox'
);
select ok(
  not has_table_privilege('service_role', 'private.rate_limit_windows', 'select'),
  'service_role cannot directly read rate-limit windows'
);
select ok(
  exists (
    select 1 from pg_catalog.pg_indexes
    where schemaname = 'private' and indexname = 'email_outbox_due_idx'
  ),
  'pending notifications have a due index'
);
select ok(
  exists (
    select 1 from pg_catalog.pg_indexes
    where schemaname = 'private' and indexname = 'email_outbox_expired_lease_idx'
  ),
  'expired processing leases have an index'
);
select ok(
  exists (
    select 1 from pg_catalog.pg_indexes
    where schemaname = 'private' and indexname = 'rate_limit_windows_expiry_idx'
  ),
  'expired rate-limit windows have an index'
);
select ok(
  (select rolbypassrls and not rolcanlogin
    from pg_catalog.pg_roles where rolname = 'gts_rpc_owner'),
  'RPC owner is non-login and bypasses forced RLS'
);

select * from finish();
rollback;
