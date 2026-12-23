begin;

select no_plan();

select ok(
  (select relrowsecurity and relforcerowsecurity
    from pg_catalog.pg_class
    where oid = 'public.enquiry_work_items'::regclass),
  'work items force row-level security'
);
select ok(
  not has_table_privilege('anon', 'public.enquiry_work_items', 'select')
    and not has_table_privilege('authenticated', 'public.staff_profiles', 'update')
    and not has_table_privilege('authenticated', 'public.enquiry_activity_events', 'insert'),
  'anonymous and authenticated roles have no direct write access'
);
select ok(
  not has_table_privilege('service_role', 'public.enquiry_documents', 'insert')
    and not has_table_privilege('service_role', 'private.email_delivery_events', 'select'),
  'service role cannot directly write documents or read delivery records'
);
select ok(
  not has_table_privilege('anon', 'public.enquiry_documents', 'select')
    and not has_table_privilege('authenticated', 'public.enquiry_documents', 'insert'),
  'anonymous users cannot read documents and authenticated users cannot upload directly'
);
select ok(
  has_function_privilege(
    'authenticated',
    'public.list_gts_staff_directory()',
    'execute'
  )
  and not has_function_privilege(
    'anon',
    'public.list_gts_staff_directory()',
    'execute'
  ),
  'only authenticated users can execute the Staff directory RPC'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.manage_gts_staff_profile(uuid,text,boolean)',
    'execute'
  ),
  'anonymous users cannot manage staff profiles'
);
select ok(
  exists (
    select 1 from pg_catalog.pg_policies
    where schemaname = 'storage'
      and tablename = 'objects'
      and policyname = 'gts_staff_read_clean_storage_objects'
      and cmd = 'SELECT'
  )
  and not exists (
    select 1 from pg_catalog.pg_policies
    where schemaname = 'storage'
      and tablename = 'objects'
      and cmd in ('ALL', 'INSERT')
      and coalesce(qual, '') || coalesce(with_check, '') like '%gts-private%'
  ),
  'storage permits clean-file reads only and does not enable uploads'
);
select ok(
  (select relrowsecurity
    from pg_catalog.pg_class
    where oid = 'storage.objects'::regclass),
  'Storage object rows enforce row-level security'
);

do $fixture_identity_guard$
begin
  if exists (
    select 1
    from auth.users as u
    where u.id in (
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid
    )
      or u.email in (
        'gts-admin@example.test',
        'gts-staff-a@example.test',
        'gts-staff-b@example.test'
      )
  ) then
    raise exception
      'staff workflow test fixture identities already exist; use an isolated test database';
  end if;
end
$fixture_identity_guard$;

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'authenticated', 'authenticated',
    'gts-admin@example.test', '', now(), '{}'::jsonb, '{}'::jsonb, now(), now()),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'authenticated', 'authenticated',
    'gts-staff-a@example.test', '', now(), '{}'::jsonb, '{}'::jsonb, now(), now()),
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'authenticated', 'authenticated',
    'gts-staff-b@example.test', '', now(), '{}'::jsonb, '{}'::jsonb, now(), now());

insert into public.staff_profiles (user_id, role)
values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'admin'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'staff'),
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'staff');

create temporary table gts_test_contact_submission_args as
select gen_random_uuid() as idempotency_key,
       repeat(replace(gen_random_uuid()::text, '-', ''), 2) as fingerprint_hex,
       repeat(replace(gen_random_uuid()::text, '-', ''), 2) as rate_hash_hex;

select pg_catalog.pg_advisory_xact_lock(
  pg_catalog.hashtextextended('gts:admission:contact', 0)
);

do $fixture$
declare
  v_window_start timestamptz :=
    to_timestamp(floor(extract(epoch from clock_timestamp()) / 60) * 60);
  v_global_count integer;
begin
  select coalesce(sum(r.request_count), 0)::integer
    into v_global_count
  from private.rate_limit_windows as r
  where r.workflow = 'contact'
    and r.subject_type = 'global'
    and r.key_version = 0
    and r.subject_hmac = decode(repeat('00', 32), 'hex')
    and r.window_seconds = 60
    and r.window_start = v_window_start;

  if v_global_count > 58 then
    raise exception
      'staff workflow fixture needs two contact admissions; current global-window count is %',
      v_global_count;
  end if;
end
$fixture$;

do $fixture$
declare
  v_outcome text;
  v_enquiry_id uuid;
  v_work_item_id uuid;
begin
  select s.outcome, s.enquiry_id
    into v_outcome, v_enquiry_id
  from pg_temp.gts_test_contact_submission_args as f
  cross join lateral public.submit_contact_enquiry(
    f.idempotency_key,
    jsonb_build_object('1:1', f.fingerprint_hex),
    1::smallint,
    1::smallint,
    '{"company":"GTS Test Ltd","contactName":"Test User","email":"gts-test@example.test","requirement":"Test sourcing request.","privacyAcknowledged":true}'::jsonb,
    jsonb_build_object('1', f.rate_hash_hex),
    1::smallint,
    'test-privacy-v1'
  ) as s;

  if v_outcome is distinct from 'created' then
    raise exception
      'initial contact fixture expected outcome created; got outcome %, enquiry_id %',
      v_outcome, v_enquiry_id;
  end if;

  select w.id into v_work_item_id
  from public.enquiry_work_items as w
  where w.contact_enquiry_id = v_enquiry_id;

  if v_work_item_id is null then
    raise exception 'created contact enquiry % has no work item', v_enquiry_id;
  end if;

  perform set_config('gts.test_work_item_id', v_work_item_id::text, true);
end
$fixture$;

select is(
  (
    select s.outcome
    from pg_temp.gts_test_contact_submission_args as f
    cross join lateral public.submit_contact_enquiry(
      f.idempotency_key,
      jsonb_build_object('1:1', f.fingerprint_hex),
      1::smallint,
      1::smallint,
      '{"company":"GTS Test Ltd","contactName":"Test User","email":"gts-test@example.test","requirement":"Test sourcing request.","privacyAcknowledged":true}'::jsonb,
      jsonb_build_object('1', f.rate_hash_hex),
      1::smallint,
      'test-privacy-v1'
    ) as s
  ),
  'duplicate',
  'duplicate public submission does not create another enquiry'
);
select set_config(
  'gts.test_enquiry_id',
  (
    select w.contact_enquiry_id::text
    from public.enquiry_work_items as w
    where w.id = current_setting('gts.test_work_item_id')::uuid
  ),
  true
);
select set_config(
  'gts.test_outbox_id',
  (
    select o.id::text
    from private.email_notification_outbox as o
    where o.work_item_id = current_setting('gts.test_work_item_id')::uuid
  ),
  true
);
do $fixture$
declare
  v_outcome text;
  v_enquiry_id uuid;
  v_work_item_id uuid;
  v_work_item_tender_enquiry_id uuid;
begin
  select s.outcome, s.enquiry_id
    into v_outcome, v_enquiry_id
  from public.submit_tender_enquiry(
    'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'::uuid,
    '{"1:1":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}'::jsonb,
    1::smallint,
    1::smallint,
    '{"company":"GTS Test Ltd","project":"Tender test","contactName":"Test User","email":"gts-tender-test@example.test","requirementTitle":"Test tender","requirement":"Test tender scope.","category":"Timber & Sheet Materials","estimatedQuantity":2147483647,"unit":"Pieces","deliveryLocation":"Leeds","requiredDeliveryDate":"2030-02-01","tenderClosingDate":"2030-01-01","privacyAcknowledged":true}'::jsonb,
    '{"1":"1313131313131313131313131313131313131313131313131313131313131313"}'::jsonb,
    1::smallint,
    'test-privacy-v1'
  ) as s;

  if v_outcome is distinct from 'created' then
    raise exception
      'initial tender fixture expected outcome created; got outcome %, enquiry_id %',
      v_outcome, v_enquiry_id;
  end if;

  select w.id, w.tender_enquiry_id
    into v_work_item_id, v_work_item_tender_enquiry_id
  from public.enquiry_work_items as w
  where w.tender_enquiry_id = v_enquiry_id;

  if v_work_item_id is null
     or v_work_item_tender_enquiry_id is null
     or v_work_item_tender_enquiry_id is distinct from v_enquiry_id then
    raise exception
      'created tender enquiry % has no matching work item (work_item_id %, tender_enquiry_id %)',
      v_enquiry_id, v_work_item_id, v_work_item_tender_enquiry_id;
  end if;

  perform set_config(
    'gts.test_tender_work_item_id',
    v_work_item_id::text,
    true
  );
end
$fixture$;
select set_config(
  'gts.test_tender_id',
  (
    select w.tender_enquiry_id::text
    from public.enquiry_work_items as w
    where w.id = current_setting('gts.test_tender_work_item_id')::uuid
  ),
  true
);

select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where contact_enquiry_id = current_setting('gts.test_enquiry_id')::uuid),
  1,
  'accepted enquiry receives exactly one work item'
);
select is(
  (select count(*)::integer
    from public.enquiry_activity_events
    where work_item_id = current_setting('gts.test_work_item_id')::uuid
      and event_type = 'received'),
  1,
  'accepted enquiry receives one initial activity event'
);
select is(
  (select count(*)::integer
    from private.email_notification_outbox
    where work_item_id = current_setting('gts.test_work_item_id')::uuid),
  1,
  'existing notification outbox row links to the work item'
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where tender_enquiry_id = current_setting('gts.test_tender_id')::uuid),
  1,
  'accepted tender receives exactly one work item'
);
select is(
  (select estimated_quantity
    from public.tender_enquiries
    where id = current_setting('gts.test_tender_id')::uuid),
  2147483647,
  'PostgreSQL integer maximum tender quantity is accepted'
);
select is(
  (select count(*)::integer
    from private.email_notification_outbox
    where work_item_id = current_setting('gts.test_tender_work_item_id')::uuid),
  1,
  'existing tender notification outbox row links to its work item'
);
select throws_ok(
  $$insert into private.email_notification_outbox (
      enquiry_type, contact_enquiry_id, resend_idempotency_key, work_item_id
    ) values (
      'contact',
      current_setting('gts.test_enquiry_id')::uuid,
      gen_random_uuid()::text,
      current_setting('gts.test_tender_work_item_id')::uuid
    )$$,
  '23503',
  'notification outbox work item does not match its enquiry',
  'outbox rejects a work item belonging to a different source enquiry'
);

-- Hold the same transaction locks as admission so concurrent requests cannot
-- change the shared global rate counters during these before/after assertions.
select pg_catalog.pg_advisory_xact_lock(
  pg_catalog.hashtextextended('gts:admission:contact', 0)
);
select pg_catalog.pg_advisory_xact_lock(
  pg_catalog.hashtextextended('gts:admission:tender', 0)
);

select set_config(
  'gts.test_contact_email_rate_before',
  (
    select coalesce(sum(request_count), 0)::text
    from private.rate_limit_windows
    where workflow = 'contact'
      and subject_type = 'email_hmac'
      and key_version = 1
      and subject_hmac = decode(
        '1515151515151515151515151515151515151515151515151515151515151515',
        'hex'
      )
  ),
  true
);
select set_config(
  'gts.test_tender_email_rate_before',
  (
    select coalesce(sum(request_count), 0)::text
    from private.rate_limit_windows
    where workflow = 'tender'
      and subject_type = 'email_hmac'
      and key_version = 1
      and subject_hmac = decode(
        '1616161616161616161616161616161616161616161616161616161616161616',
        'hex'
      )
  ),
  true
);
select set_config(
  'gts.test_contact_global_rate_before',
  (
    select coalesce(sum(request_count), 0)::text
    from private.rate_limit_windows
    where workflow = 'contact'
      and subject_type = 'global'
      and key_version = 0
      and subject_hmac = decode(repeat('00', 32), 'hex')
      and window_seconds = 60
  ),
  true
);
select set_config(
  'gts.test_tender_global_rate_before',
  (
    select coalesce(sum(request_count), 0)::text
    from private.rate_limit_windows
    where workflow = 'tender'
      and subject_type = 'global'
      and key_version = 0
      and subject_hmac = decode(repeat('00', 32), 'hex')
      and window_seconds = 60
  ),
  true
);

create function public.gts_test_fail_outbox_after_insert()
returns trigger
language plpgsql
set search_path = pg_catalog
as $test_function$
begin
  if current_setting('gts.test_fail_outbox', true) = 'on' then
    raise exception using
      errcode = 'P0001',
      message = 'forced test outbox failure';
  end if;
  return new;
end
$test_function$;

grant execute on function public.gts_test_fail_outbox_after_insert()
  to gts_rpc_owner;

create trigger gts_test_fail_outbox_after_insert
  after insert on private.email_notification_outbox
  for each row execute function public.gts_test_fail_outbox_after_insert();

select set_config('gts.test_fail_outbox', 'on', true);
select throws_ok(
  $$select * from public.submit_contact_enquiry(
      'f1111111-1111-4111-8111-111111111111'::uuid,
      '{"1:1":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"}'::jsonb,
      1::smallint,
      1::smallint,
      '{"company":"Rollback Test Ltd","contactName":"Test User","email":"rollback-contact@example.test","requirement":"Rollback test request.","privacyAcknowledged":true}'::jsonb,
      '{"1":"1515151515151515151515151515151515151515151515151515151515151515"}'::jsonb,
      1::smallint,
      'test-privacy-v1')$$,
  'P0001',
  'forced test outbox failure',
  'contact submission fails after the outbox insert is attempted'
);
select throws_ok(
  $$select * from public.submit_tender_enquiry(
      'f2222222-2222-4222-8222-222222222222'::uuid,
      '{"1:1":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"}'::jsonb,
      1::smallint,
      1::smallint,
      '{"company":"Rollback Test Ltd","project":"Rollback test","contactName":"Test User","email":"rollback-tender@example.test","requirementTitle":"Rollback tender","requirement":"Rollback test scope.","category":"Timber & Sheet Materials","estimatedQuantity":10,"unit":"Pieces","deliveryLocation":"Leeds","requiredDeliveryDate":"2030-02-01","tenderClosingDate":"2030-01-01","privacyAcknowledged":true}'::jsonb,
      '{"1":"1616161616161616161616161616161616161616161616161616161616161616"}'::jsonb,
      1::smallint,
      'test-privacy-v1')$$,
  'P0001',
  'forced test outbox failure',
  'tender submission fails after the outbox insert is attempted'
);
select set_config('gts.test_fail_outbox', 'off', true);
drop trigger gts_test_fail_outbox_after_insert
  on private.email_notification_outbox;
drop function public.gts_test_fail_outbox_after_insert();

select is(
  (select count(*)::integer
    from public.contact_enquiries
    where idempotency_key = 'f1111111-1111-4111-8111-111111111111'::uuid),
  0,
  'failed contact submission leaves no enquiry'
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items as w
    join public.contact_enquiries as e on e.id = w.contact_enquiry_id
    where e.idempotency_key = 'f1111111-1111-4111-8111-111111111111'::uuid),
  0,
  'failed contact submission leaves no work item'
);
select is(
  (select count(*)::integer
    from public.enquiry_activity_events as a
    join public.enquiry_work_items as w on w.id = a.work_item_id
    join public.contact_enquiries as e on e.id = w.contact_enquiry_id
    where e.idempotency_key = 'f1111111-1111-4111-8111-111111111111'::uuid),
  0,
  'failed contact submission leaves no activity event'
);
select is(
  (select count(*)::integer
    from private.email_notification_outbox as o
    join public.contact_enquiries as e on e.id = o.contact_enquiry_id
    where e.idempotency_key = 'f1111111-1111-4111-8111-111111111111'::uuid),
  0,
  'failed contact submission leaves no outbox record'
);
select is(
  (select count(*)::integer
    from public.tender_enquiries
    where idempotency_key = 'f2222222-2222-4222-8222-222222222222'::uuid),
  0,
  'failed tender submission leaves no enquiry'
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items as w
    join public.tender_enquiries as e on e.id = w.tender_enquiry_id
    where e.idempotency_key = 'f2222222-2222-4222-8222-222222222222'::uuid),
  0,
  'failed tender submission leaves no work item'
);
select is(
  (select count(*)::integer
    from public.enquiry_activity_events as a
    join public.enquiry_work_items as w on w.id = a.work_item_id
    join public.tender_enquiries as e on e.id = w.tender_enquiry_id
    where e.idempotency_key = 'f2222222-2222-4222-8222-222222222222'::uuid),
  0,
  'failed tender submission leaves no activity event'
);
select is(
  (select count(*)::integer
    from private.email_notification_outbox as o
    join public.tender_enquiries as e on e.id = o.tender_enquiry_id
    where e.idempotency_key = 'f2222222-2222-4222-8222-222222222222'::uuid),
  0,
  'failed tender submission leaves no outbox record'
);
select is(
  (select coalesce(sum(request_count), 0)::bigint
    from private.rate_limit_windows
    where workflow = 'contact'
      and subject_type = 'email_hmac'
      and key_version = 1
      and subject_hmac = decode(
        '1515151515151515151515151515151515151515151515151515151515151515',
        'hex'
      )),
  current_setting('gts.test_contact_email_rate_before')::bigint,
  'failed contact submission does not consume email rate limits'
);
select is(
  (select coalesce(sum(request_count), 0)::bigint
    from private.rate_limit_windows
    where workflow = 'contact'
      and subject_type = 'global'
      and key_version = 0
      and subject_hmac = decode(repeat('00', 32), 'hex')
      and window_seconds = 60),
  current_setting('gts.test_contact_global_rate_before')::bigint,
  'failed contact submission does not consume global rate limits'
);
select is(
  (select coalesce(sum(request_count), 0)::bigint
    from private.rate_limit_windows
    where workflow = 'tender'
      and subject_type = 'email_hmac'
      and key_version = 1
      and subject_hmac = decode(
        '1616161616161616161616161616161616161616161616161616161616161616',
        'hex'
      )),
  current_setting('gts.test_tender_email_rate_before')::bigint,
  'failed tender submission does not consume email rate limits'
);
select is(
  (select coalesce(sum(request_count), 0)::bigint
    from private.rate_limit_windows
    where workflow = 'tender'
      and subject_type = 'global'
      and key_version = 0
      and subject_hmac = decode(repeat('00', 32), 'hex')
      and window_seconds = 60),
  current_setting('gts.test_tender_global_rate_before')::bigint,
  'failed tender submission does not consume global rate limits'
);

set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal1"}',
  true
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where id = current_setting('gts.test_work_item_id')::uuid),
  0,
  'Admin without aal2 cannot see work items'
);
select throws_ok(
  $$select public.manage_gts_staff_profile(
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid, 'admin', true)$$,
  '42501',
  'admin MFA required',
  'Admin without aal2 cannot promote a Staff account'
);
select throws_ok(
  $$select public.assign_gts_enquiry(
      current_setting('gts.test_work_item_id')::uuid,
      1,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid)$$,
  '42501',
  'admin MFA required',
  'Admin without aal2 cannot assign an enquiry'
);
select throws_ok(
  $$select public.set_gts_enquiry_priority(
      current_setting('gts.test_work_item_id')::uuid,
      1,
      3::smallint)$$,
  '42501',
  'admin MFA required',
  'Admin without aal2 cannot change enquiry priority'
);
select throws_ok(
  $$select public.transition_gts_enquiry(
      current_setting('gts.test_work_item_id')::uuid,
      1,
      'under_review')$$,
  '42501',
  'work item access denied',
  'Admin without aal2 cannot transition an enquiry'
);
select throws_ok(
  $$select * from public.list_gts_staff_directory()$$,
  '42501',
  'admin MFA required',
  'Admin without aal2 cannot list active Staff'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select is(
  (select count(*)::integer
    from public.list_gts_staff_directory()
    where role = 'staff' and is_active),
  2,
  'Admin with aal2 can list active Staff directory entries'
);
select is(
  public.assign_gts_enquiry(
    current_setting('gts.test_work_item_id')::uuid,
    1,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid
  ),
  2::bigint,
  'Admin can assign an enquiry using the expected version'
);
select is(
  public.assign_gts_enquiry(
    current_setting('gts.test_tender_work_item_id')::uuid,
    1,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid
  ),
  2::bigint,
  'Admin can assign a tender using the expected version'
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where id = current_setting('gts.test_work_item_id')::uuid),
  1,
  'Admin with aal2 can see the work item'
);
select is(
  (select count(*)::integer
    from public.contact_enquiries
    where id = current_setting('gts.test_enquiry_id')::uuid),
  1,
  'Admin with aal2 can read the source enquiry'
);
select is(
  (select count(*)::integer
    from public.tender_enquiries
    where id = current_setting('gts.test_tender_id')::uuid),
  1,
  'Admin with aal2 can read the source tender'
);
select set_config(
  'gts.test_admin_follow_up_id',
  public.create_gts_follow_up(
    current_setting('gts.test_work_item_id')::uuid,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
    'Admin MFA follow-up test',
    null,
    now() + interval '3 days',
    null
  )::text,
  true
);
select is(
  (select count(*)::integer
    from public.follow_up_tasks
    where id = current_setting('gts.test_admin_follow_up_id')::uuid),
  1,
  'Admin with aal2 can create an authorized follow-up'
);
select is(
  public.transition_gts_enquiry(
    current_setting('gts.test_tender_work_item_id')::uuid,
    2,
    'closed'
  ),
  3::bigint,
  'Admin with aal2 can close a tender before the MFA reopen check'
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal1"}',
  true
);
select throws_ok(
  $$select public.create_gts_follow_up(
      current_setting('gts.test_work_item_id')::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
      'Admin AAL1 follow-up create denial',
      null,
      now() + interval '3 days',
      null)$$,
  '42501',
  'work item access denied',
  'Admin without aal2 cannot create a follow-up'
);
select throws_ok(
  $$select public.complete_gts_follow_up(
      current_setting('gts.test_admin_follow_up_id')::uuid, 1)$$,
  '42501',
  'follow-up access denied',
  'Admin without aal2 cannot complete a follow-up'
);
select throws_ok(
  $$select public.transition_gts_enquiry(
      current_setting('gts.test_tender_work_item_id')::uuid,
      3,
      'qualification',
      'Reopen test')$$,
  '42501',
  'work item access denied',
  'Admin without aal2 cannot reopen a closed tender'
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select is(
  public.transition_gts_enquiry(
    current_setting('gts.test_tender_work_item_id')::uuid,
    3,
    'qualification',
    'Approved test reopen'
  ),
  4::bigint,
  'Admin with aal2 can reopen a closed tender with a reason'
);
select is(
  public.complete_gts_follow_up(
    current_setting('gts.test_admin_follow_up_id')::uuid,
    1
  ),
  2::bigint,
  'Admin with aal2 can complete an authorized follow-up'
);
select is(
  (select role
    from public.staff_profiles
    where user_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid),
  'staff',
  'Admin without aal2 cannot promote a Staff account'
);
select throws_ok(
  $$select public.manage_gts_staff_profile(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid, 'staff', true)$$,
  '42501',
  'admins cannot change their own role or access',
  'Admin cannot modify their own role or access'
);
select throws_ok(
  $$select public.create_gts_follow_up(
      current_setting('gts.test_work_item_id')::uuid,
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid,
      'Task on another staff member''s enquiry',
      null,
      now() + interval '3 days',
      null)$$,
  '42501',
  'follow-up assignee must own the work item',
  'Admin cannot assign a follow-up outside the work item assignment'
);

reset role;
set local role gts_rpc_owner;
update public.staff_profiles
  set is_active = false
  where user_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid;
reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select ok(
  not public.gts_is_admin_mfa(),
  'inactive Admin profile does not satisfy the Admin MFA check'
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where id = current_setting('gts.test_work_item_id')::uuid),
  0,
  'inactive Admin cannot read work items even with aal2'
);
select throws_ok(
  $$select public.manage_gts_staff_profile(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid, 'staff', true)$$,
  '42501',
  'admin MFA required',
  'inactive Admin cannot manage staff even with aal2'
);
reset role;
set local role gts_rpc_owner;
update public.staff_profiles
  set is_active = true
  where user_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid;
reset role;

select set_config(
  'gts.test_cross_assigned_task_id',
  gen_random_uuid()::text,
  true
);
insert into public.follow_up_tasks (
  id, work_item_id, assigned_staff_id, created_by_user_id, title, due_at
)
values (
  current_setting('gts.test_cross_assigned_task_id')::uuid,
  current_setting('gts.test_work_item_id')::uuid,
  'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid,
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid,
  'Legacy cross-assigned test fixture',
  now() + interval '3 days'
);
create function public.gts_test_fail_follow_up_activity()
returns trigger
language plpgsql
as $test_function$
begin
  if current_setting('gts.test_fail_follow_up_activity', true) = new.event_type then
    raise exception using errcode = 'P0001',
      message = 'forced follow-up activity failure';
  end if;
  return new;
end
$test_function$;

create trigger gts_test_fail_follow_up_activity
  before insert on public.enquiry_activity_events
  for each row execute function public.gts_test_fail_follow_up_activity();

set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","role":"authenticated","aal":"aal1"}',
  true
);
select throws_ok(
  $$select public.manage_gts_staff_profile(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid, 'admin', true)$$,
  '42501',
  'admin MFA required',
  'ordinary Staff cannot promote themselves to Admin'
);
select is(
  (select count(*)::integer
    from public.contact_enquiries
    where id = current_setting('gts.test_enquiry_id')::uuid),
  1,
  'assigned Staff can read the source enquiry'
);
select is(
  (select count(*)::integer
    from public.tender_enquiries
    where id = current_setting('gts.test_tender_id')::uuid),
  1,
  'assigned Staff can read the source tender'
);
select is(
  public.transition_gts_enquiry(
    current_setting('gts.test_work_item_id')::uuid,
    2,
    'under_review'
  ),
  3::bigint,
  'assigned Staff can make a valid status transition'
);
select is(
  (select count(*)::integer
    from public.enquiry_activity_events
    where work_item_id = current_setting('gts.test_work_item_id')::uuid
      and event_type = 'status_changed'
      and from_status = 'new'
      and to_status = 'under_review'),
  1,
  'status change and activity event are committed together'
);
select set_config(
  'gts.test_note_id',
  public.add_gts_enquiry_note(
    current_setting('gts.test_work_item_id')::uuid,
    'Internal test note'
  )::text,
  true
);
select is(
  (select count(*)::integer from public.enquiry_notes
    where id = current_setting('gts.test_note_id')::uuid),
  1,
  'assigned Staff can add an internal note'
);
select set_config('gts.test_fail_follow_up_activity', 'follow_up_created', true);
select throws_ok(
  $$select public.create_gts_follow_up(
      current_setting('gts.test_work_item_id')::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
      'Atomicity failure-injection task',
      null,
      now() + interval '2 days',
      null)$$,
  'P0001',
  'forced follow-up activity failure',
  'follow-up creation fails when its activity event cannot be inserted'
);
select set_config('gts.test_fail_follow_up_activity', '', true);
select is(
  (select count(*)::integer
    from public.follow_up_tasks
    where work_item_id = current_setting('gts.test_work_item_id')::uuid
      and title = 'Atomicity failure-injection task'),
  0,
  'failed follow-up creation leaves no task'
);
select set_config(
  'gts.test_task_id',
  public.create_gts_follow_up(
    current_setting('gts.test_work_item_id')::uuid,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
    'Contact supplier',
    null,
    now() + interval '2 days',
    now() + interval '1 day'
  )::text,
  true
);
select set_config('gts.test_fail_follow_up_activity', 'follow_up_completed', true);
select throws_ok(
  $$select public.complete_gts_follow_up(
      current_setting('gts.test_task_id')::uuid, 1)$$,
  'P0001',
  'forced follow-up activity failure',
  'follow-up completion fails when its activity event cannot be inserted'
);
select set_config('gts.test_fail_follow_up_activity', '', true);
select is(
  (select status || ':' || coalesce(completed_at::text, '') || ':' || version::text
    from public.follow_up_tasks
    where id = current_setting('gts.test_task_id')::uuid),
  'pending::1',
  'failed follow-up completion preserves the pending task and version'
);
select is(
  public.complete_gts_follow_up(
    current_setting('gts.test_task_id')::uuid,
    1
  ),
  2::bigint,
  'assigned Staff can complete a follow-up with optimistic locking'
);
select throws_ok(
  $$select public.transition_gts_enquiry(
      current_setting('gts.test_work_item_id')::uuid, 2, 'closed')$$,
  '40001',
  'work item was updated by another user',
  'stale workflow update is rejected'
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where id = current_setting('gts.test_work_item_id')::uuid),
  1,
  'assigned Staff can see the assigned work item'
);

-- These metadata-only fixtures exercise Storage RLS; no file upload occurs.
set local role service_role;
insert into storage.buckets (
  id, name, "public", file_size_limit, allowed_mime_types
)
values (
  'gts-private',
  'gts-private test bucket',
  false,
  20971520,
  array[
    'application/pdf',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'image/jpeg',
    'image/png'
  ]::text[]
)
on conflict (id) do nothing;
reset role;
select is(
  (select "public" from storage.buckets where id = 'gts-private'),
  false,
  'the test Storage bucket is private'
);
select is(
  (select file_size_limit from storage.buckets where id = 'gts-private'),
  20971520::bigint,
  'the test Storage bucket enforces the 20 MiB limit'
);
select ok(
  (select allowed_mime_types @> array[
    'application/pdf',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'image/jpeg',
    'image/png'
  ]::text[]
  from storage.buckets
  where id = 'gts-private'),
  'the test Storage bucket allows only the configured document types'
);

select set_config('gts.test_clean_document_id', gen_random_uuid()::text, true);
select set_config('gts.test_pending_document_id', gen_random_uuid()::text, true);
select set_config(
  'gts.test_quarantined_document_id',
  gen_random_uuid()::text,
  true
);
insert into public.enquiry_documents (
  id, work_item_id, uploaded_by_user_id, bucket_id, object_path,
  original_filename, content_type, size_bytes, scan_status
)
values
  (
    current_setting('gts.test_pending_document_id')::uuid,
    current_setting('gts.test_work_item_id')::uuid,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
    'gts-private',
    'test/document.pdf',
    'document.pdf',
    'application/pdf',
    1024,
    'pending'
  ),
  (
    current_setting('gts.test_clean_document_id')::uuid,
    current_setting('gts.test_work_item_id')::uuid,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
    'gts-private',
    'test/clean-document.pdf',
    'clean-document.pdf',
    'application/pdf',
    1024,
    'clean'
  ),
  (
    current_setting('gts.test_quarantined_document_id')::uuid,
    current_setting('gts.test_work_item_id')::uuid,
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
    'gts-private',
    'test/quarantined-document.pdf',
    'quarantined-document.pdf',
    'application/pdf',
    1024,
    'quarantined'
  );
select is(
  (select scan_status
    from public.enquiry_documents
    where id = current_setting('gts.test_pending_document_id')::uuid),
  'pending',
  'pending-scan Storage fixture has matching document metadata'
);
set local role service_role;
insert into storage.objects (bucket_id, name, metadata)
values
  (
    'gts-private',
    'test/document.pdf',
    jsonb_build_object('mimetype', 'application/pdf', 'size', 1024)
  ),
  (
    'gts-private',
    'test/clean-document.pdf',
    jsonb_build_object('mimetype', 'application/pdf', 'size', 1024)
  ),
  (
    'gts-private',
    'test/quarantined-document.pdf',
    jsonb_build_object('mimetype', 'application/pdf', 'size', 1024)
  );

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select is(
  (select count(*)::integer
    from public.enquiry_notes
    where id = current_setting('gts.test_note_id')::uuid),
  1,
  'Admin with aal2 can read an authorized enquiry note'
);
select ok(
  exists (
    select 1
    from public.enquiry_activity_events
    where work_item_id = current_setting('gts.test_work_item_id')::uuid
      and event_type = 'note_added'
  ),
  'Admin with aal2 can read authorized enquiry activity events'
);
select is(
  (select count(*)::integer
    from public.enquiry_documents
    where id = current_setting('gts.test_clean_document_id')::uuid),
  1,
  'Admin with aal2 can read authorized enquiry document metadata'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","role":"authenticated","aal":"aal1"}',
  true
);
select is(
  (select count(*)::integer
    from public.contact_enquiries
    where id = current_setting('gts.test_enquiry_id')::uuid),
  0,
  'Staff cannot read another Staff member''s enquiry'
);
select is(
  (select count(*)::integer
    from public.tender_enquiries
    where id = current_setting('gts.test_tender_id')::uuid),
  0,
  'Staff cannot read another Staff member''s tender'
);
select is(
  (select count(*)::integer
    from storage.objects
    where bucket_id = 'gts-private'
      and name = 'test/clean-document.pdf'),
  0,
  'unassigned Staff cannot read the clean Storage object'
);
select lives_ok(
  $test_do$
  do $block$
  declare
    v_changed integer;
  begin
    begin
      insert into storage.objects (bucket_id, name, metadata)
      values (
        'gts-private',
        'test/unassigned-staff-upload.pdf',
        jsonb_build_object('mimetype', 'application/pdf', 'size', 1024)
      );
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'unassigned Staff unexpectedly uploaded a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;

    begin
      update storage.objects
      set metadata = coalesce(metadata, '{}'::jsonb)
        || '{"overwrite_test":true}'::jsonb
      where bucket_id = 'gts-private'
        and name = 'test/clean-document.pdf';
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'unassigned Staff unexpectedly overwrote a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;

    begin
      delete from storage.objects
      where bucket_id = 'gts-private'
        and name = 'test/clean-document.pdf';
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'unassigned Staff unexpectedly deleted a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;
  end
  $block$
  $test_do$,
  'unassigned Staff cannot upload, overwrite or delete known-path Storage objects'
);

reset role;
set local role anon;
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select lives_ok(
  $test_do$
  do $block$
  begin
    begin
      if exists (
        select 1
        from storage.objects
        where bucket_id = 'gts-private'
          and name = 'test/clean-document.pdf'
      ) then
        raise exception 'anonymous user unexpectedly read a private Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;
  end;
  $block$
  $test_do$,
  'anonymous users cannot read private Storage objects'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select is(
  (select count(*)::integer
    from storage.objects
    where bucket_id = 'gts-private'
      and name = 'test/clean-document.pdf'),
  1,
  'Admin with aal2 can read an authorized clean Storage object'
);
select is(
  (select count(*)::integer
    from storage.objects
    where bucket_id = 'gts-private'
      and name in (
        'test/document.pdf',
        'test/quarantined-document.pdf'
      )),
  0,
  'Admin cannot read pending or quarantined Storage objects'
);
select lives_ok(
  $test_do$
  do $block$
  declare
    v_changed integer;
  begin
    begin
      insert into storage.objects (bucket_id, name, metadata)
      values (
        'gts-private',
        'test/admin-unauthorized-upload.pdf',
        jsonb_build_object('mimetype', 'application/pdf', 'size', 1024)
      );
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'Admin unexpectedly uploaded a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;

    begin
      update storage.objects
      set metadata = coalesce(metadata, '{}'::jsonb)
        || '{"overwrite_test":true}'::jsonb
      where bucket_id = 'gts-private'
        and name = 'test/clean-document.pdf';
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'Admin unexpectedly overwrote a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;

    begin
      delete from storage.objects
      where bucket_id = 'gts-private'
        and name = 'test/clean-document.pdf';
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'Admin unexpectedly deleted a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;
  end;
  $block$
  $test_do$,
  'Admin cannot upload, overwrite or delete private Storage objects'
);

reset role;
select set_config(
  'gts.test_document_id',
  gen_random_uuid()::text,
  true
);
select lives_ok(
  format(
    'insert into public.enquiry_documents ' ||
    '(id, work_item_id, uploaded_by_user_id, object_path, original_filename, content_type, size_bytes) ' ||
    'values (%L::uuid, %L::uuid, %L::uuid, %L, %L, %L, 20971520)',
    current_setting('gts.test_document_id'),
    current_setting('gts.test_work_item_id'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'test/size-limit.pdf',
    'size-limit.pdf',
    'application/pdf'
  ),
  'the configured 20 MiB file limit is inclusive'
);
select throws_ok(
  format(
    'insert into public.enquiry_documents ' ||
    '(work_item_id, uploaded_by_user_id, object_path, original_filename, content_type, size_bytes) ' ||
    'values (%L::uuid, %L::uuid, %L, %L, %L, 20971521)',
    current_setting('gts.test_work_item_id'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'test/too-large.pdf',
    'too-large.pdf',
    'application/pdf'
  ),
  '23514',
  null,
  'files over 20 MiB are rejected'
);
select throws_ok(
  format(
    'insert into public.enquiry_documents ' ||
    '(work_item_id, uploaded_by_user_id, object_path, original_filename, content_type, size_bytes) ' ||
    'values (%L::uuid, %L::uuid, %L, %L, %L, 1)',
    current_setting('gts.test_work_item_id'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'test/script.exe',
    'script.exe',
    'application/x-msdownload'
  ),
  '23514',
  null,
  'unapproved document types are rejected'
);

select throws_ok(
  format(
    'insert into public.enquiry_documents ' ||
    '(work_item_id, uploaded_by_user_id, object_path, original_filename, content_type, size_bytes, scan_status) ' ||
    'values (%L::uuid, %L::uuid, %L, %L, %L, 1024, %L)',
    current_setting('gts.test_work_item_id'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'test/rejected-document.pdf',
    'rejected-document.pdf',
    'application/pdf',
    'rejected'
  ),
  '23514',
  null,
  'the current schema does not represent a separate rejected scan state'
);

set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","role":"authenticated","aal":"aal1"}',
  true
);
select is(
  (select count(*)::integer
    from public.enquiry_documents
    where id = current_setting('gts.test_document_id')::uuid),
  1,
  'assigned Staff can read document metadata'
);
select is(
  (select count(*)::integer
    from storage.objects
    where bucket_id = 'gts-private'
      and name = 'test/clean-document.pdf'),
  1,
  'assigned Staff can read a clean Storage object for their enquiry'
);
select is(
  (select count(*)::integer
    from storage.objects
    where bucket_id = 'gts-private'
      and name in (
        'test/document.pdf',
        'test/quarantined-document.pdf'
      )),
  0,
  'assigned Staff cannot read pending or quarantined Storage objects'
);
select throws_ok(
  format(
    'insert into public.enquiry_documents ' ||
    '(work_item_id, uploaded_by_user_id, object_path, original_filename, content_type, size_bytes) ' ||
    'values (%L::uuid, %L::uuid, %L, %L, %L, 1)',
    current_setting('gts.test_work_item_id'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'test/direct-upload.pdf',
    'direct-upload.pdf',
    'application/pdf'
  ),
  '42501',
  null,
  'authenticated Staff cannot directly create document metadata'
);
select lives_ok(
  $test_do$
  do $block$
  declare
    v_changed integer;
  begin
    begin
      insert into storage.objects (bucket_id, name, metadata)
      values (
        'gts-private',
        'test/unauthorized-upload.pdf',
        jsonb_build_object('mimetype', 'application/pdf', 'size', 1024)
      );
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'Staff unexpectedly uploaded a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;

    begin
      update storage.objects
      set metadata = coalesce(metadata, '{}'::jsonb)
        || '{"overwrite_test":true}'::jsonb
      where bucket_id = 'gts-private'
        and name = 'test/clean-document.pdf';
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'Staff unexpectedly overwrote a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;

    begin
      delete from storage.objects
      where bucket_id = 'gts-private'
        and name = 'test/clean-document.pdf';
      get diagnostics v_changed = row_count;
      if v_changed > 0 then
        raise exception 'Staff unexpectedly deleted a Storage object';
      end if;
    exception when insufficient_privilege then
      null;
    end;
  end;
  $block$
  $test_do$,
  'Staff cannot upload, overwrite or delete private Storage objects'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","role":"authenticated","aal":"aal1"}',
  true
);
select is(
  (select count(*)::integer
    from public.enquiry_documents
    where id = current_setting('gts.test_document_id')::uuid),
  0,
  'unassigned Staff cannot read document metadata'
);
select is(
  (select count(*)::integer
    from public.follow_up_tasks
    where id = current_setting('gts.test_cross_assigned_task_id')::uuid),
  0,
  'Staff assigned only to a follow-up cannot read another Staff member''s work item task'
);
select throws_ok(
  $$select public.complete_gts_follow_up(
      current_setting('gts.test_cross_assigned_task_id')::uuid, 1)$$,
  '42501',
  'follow-up access denied',
  'Staff assigned only to a follow-up cannot complete another Staff member''s work item task'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select is(
  public.assign_gts_enquiry(
    current_setting('gts.test_work_item_id')::uuid,
    3,
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid
  ),
  4::bigint,
  'Admin can assign an enquiry to active Staff'
);
select lives_ok(
  $$select public.manage_gts_staff_profile(
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid, 'staff', false)$$,
  'Admin with aal2 can disable a Staff profile'
);
select is(
  (select is_active
    from public.staff_profiles
    where user_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid),
  false,
  'Admin disable operation updates the Staff profile'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","role":"authenticated","aal":"aal1"}',
  true
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where id = current_setting('gts.test_work_item_id')::uuid),
  0,
  'disabled Staff cannot read an assigned work item'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","role":"authenticated","aal":"aal2"}',
  true
);
select lives_ok(
  $$select public.manage_gts_staff_profile(
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid, 'staff', true)$$,
  'Admin with aal2 can re-enable a Staff profile'
);
select is(
  (select is_active
    from public.staff_profiles
    where user_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid),
  true,
  'Admin enable operation updates the Staff profile'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true
);
select set_config(
  'request.jwt.claims',
  '{"sub":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","role":"authenticated","aal":"aal1"}',
  true
);
select is(
  (select count(*)::integer
    from public.enquiry_work_items
    where id = current_setting('gts.test_work_item_id')::uuid),
  1,
  're-enabled Staff can read the assigned work item'
);

reset role;
drop trigger gts_test_fail_follow_up_activity
  on public.enquiry_activity_events;
drop function public.gts_test_fail_follow_up_activity();
set local role service_role;
select is(
  public.record_gts_email_delivery_event(
    current_setting('gts.test_outbox_id')::uuid,
    'gts-test-resend-event-1',
    'delivered',
    now(),
    '{}'::jsonb
  ),
  true,
  'delivery event is recorded by the server-side RPC'
);
select is(
  public.record_gts_email_delivery_event(
    current_setting('gts.test_outbox_id')::uuid,
    'gts-test-resend-event-1',
    'delivered',
    now(),
    '{}'::jsonb
  ),
  false,
  'duplicate provider events are idempotently ignored'
);

reset role;
select is(
  (select count(*)::integer
    from private.email_delivery_events
    where provider_event_id = 'gts-test-resend-event-1'),
  1,
  'one delivery event is stored per provider event ID'
);
select is(
  (select retention_days
    from private.platform_retention_policies
    where data_class = 'admin_audit_events'),
  2555,
  'Admin audit metadata has a separate seven-year retention period'
);

update public.tender_enquiries
  set created_at = clock_timestamp() - interval '366 days'
  where id = current_setting('gts.test_tender_id')::uuid;
delete from private.email_notification_outbox
  where tender_enquiry_id = current_setting('gts.test_tender_id')::uuid;
select lives_ok(
  'select private.purge_expired_enquiries()',
  'retention cleanup preserves enquiries while child records remain retained'
);
select is(
  (select count(*)::integer
    from public.tender_enquiries
    where id = current_setting('gts.test_tender_id')::uuid),
  1,
  'tender is not deleted while its activity event is within retention'
);
select is(
  (select count(*)::integer
    from public.enquiry_activity_events
    where work_item_id = current_setting('gts.test_tender_work_item_id')::uuid
      and event_type = 'received'),
  1,
  'retained tender activity is not cascade-deleted'
);

update public.enquiry_notes
  set created_at = clock_timestamp() - interval '366 days'
  where id = current_setting('gts.test_note_id')::uuid;
update public.follow_up_tasks
  set created_at = clock_timestamp() - interval '366 days'
  where id = current_setting('gts.test_task_id')::uuid;
update public.enquiry_activity_events
  set created_at = clock_timestamp() - interval '366 days'
  where work_item_id = current_setting('gts.test_work_item_id')::uuid;
update private.email_delivery_events
  set received_at = clock_timestamp() - interval '366 days'
  where provider_event_id = 'gts-test-resend-event-1';
select lives_ok(
  'select private.purge_expired_enquiries()',
  'scheduled retention cleanup handles internal records'
);
select is(
  (select count(*)::integer from public.enquiry_notes
    where id = current_setting('gts.test_note_id')::uuid)
  + (select count(*)::integer from public.follow_up_tasks
    where id = current_setting('gts.test_task_id')::uuid)
  + (select count(*)::integer from public.enquiry_activity_events
    where work_item_id = current_setting('gts.test_work_item_id')::uuid)
  + (select count(*)::integer from private.email_delivery_events
    where provider_event_id = 'gts-test-resend-event-1'),
  0,
  'expired notes, tasks, activity and delivery events are purged'
);

select * from finish();
rollback;
