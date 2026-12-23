begin;

select plan(18);

select is(
  (select outcome from public.submit_contact_enquiry(
    '11111111-1111-4111-8111-111111111111'::uuid,
    '{"1:1":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'::jsonb,
    1::smallint, 1::smallint,
    '{"company":"Example Ltd","contactName":"Alex Example","email":"duplicate@example.test","requirement":"Source materials.","privacyAcknowledged":true}'::jsonb,
    '{"1":"1212121212121212121212121212121212121212121212121212121212121212"}'::jsonb,
    1::smallint, 'test-privacy-v1'::text
  )),
  'created',
  'first valid contact request is created'
);

select is(
  (select outcome from public.submit_contact_enquiry(
    '11111111-1111-4111-8111-111111111111'::uuid,
    '{"1:1":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'::jsonb,
    1::smallint, 1::smallint,
    '{"company":"Example Ltd","contactName":"Alex Example","email":"duplicate@example.test","requirement":"Source materials.","privacyAcknowledged":true}'::jsonb,
    '{"1":"1212121212121212121212121212121212121212121212121212121212121212"}'::jsonb,
    1::smallint, 'test-privacy-v1'::text
  )),
  'duplicate',
  'identical retry returns the original enquiry'
);

select is(
  (select outcome from public.submit_contact_enquiry(
    '11111111-1111-4111-8111-111111111111'::uuid,
    '{"1:1":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}'::jsonb,
    1::smallint, 1::smallint,
    '{"company":"Example Ltd","contactName":"Alex Example","email":"duplicate@example.test","requirement":"Different scope.","privacyAcknowledged":true}'::jsonb,
    '{"1":"1212121212121212121212121212121212121212121212121212121212121212"}'::jsonb,
    1::smallint, 'test-privacy-v1'::text
  )),
  'conflict',
  'changed payload with the same key is rejected'
);

select is(
  (select outcome from public.submit_contact_enquiry(
    '22222222-2222-4222-8222-222222222222'::uuid,
    '{"1:1":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"}'::jsonb,
    1::smallint, 1::smallint,
    '{"company":"Example Ltd","contactName":"Alex Example","email":"duplicate@example.test","requirement":"Second scope.","privacyAcknowledged":true}'::jsonb,
    '{"1":"1212121212121212121212121212121212121212121212121212121212121212"}'::jsonb,
    1::smallint, 'test-privacy-v1'::text
  )),
  'created',
  'second distinct request is admitted'
);

select is(
  (select outcome from public.submit_contact_enquiry(
    '33333333-3333-4333-8333-333333333333'::uuid,
    '{"1:1":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"}'::jsonb,
    1::smallint, 1::smallint,
    '{"company":"Example Ltd","contactName":"Alex Example","email":"duplicate@example.test","requirement":"Third scope.","privacyAcknowledged":true}'::jsonb,
    '{"1":"1212121212121212121212121212121212121212121212121212121212121212"}'::jsonb,
    1::smallint, 'test-privacy-v1'::text
  )),
  'created',
  'third distinct request is admitted'
);

select is(
  (select outcome from public.submit_contact_enquiry(
    '44444444-4444-4444-8444-444444444444'::uuid,
    '{"1:1":"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"}'::jsonb,
    1::smallint, 1::smallint,
    '{"company":"Example Ltd","contactName":"Alex Example","email":"duplicate@example.test","requirement":"Fourth scope.","privacyAcknowledged":true}'::jsonb,
    '{"1":"1212121212121212121212121212121212121212121212121212121212121212"}'::jsonb,
    1::smallint, 'test-privacy-v1'::text
  )),
  'rate_limited',
  'fourth distinct request exceeds the 15-minute email limit'
);

select is(
  (select count(*)::integer from public.contact_enquiries
    where email = 'duplicate@example.test'),
  3,
  'duplicate, conflict and rate-limited calls do not insert extra enquiries'
);

select is(
  (select count(*)::integer
    from private.email_notification_outbox as o
    join public.contact_enquiries as e on e.id = o.contact_enquiry_id
    where e.email = 'duplicate@example.test'),
  3,
  'each admitted enquiry has exactly one outbox row'
);

select is(
  (select sum(request_count)::integer from private.rate_limit_windows
    where workflow = 'contact'
      and subject_type = 'email_hmac'
      and subject_hmac = decode(
        '1212121212121212121212121212121212121212121212121212121212121212',
        'hex'
      )),
  6,
  'duplicate and rejected requests do not consume rate-limit allowance'
);

update private.email_notification_outbox as o
  set next_attempt_at = clock_timestamp() + interval '1 day'
  where o.status = 'pending'
    and not exists (
      select 1
      from public.contact_enquiries as e
      where e.id = o.contact_enquiry_id
        and e.idempotency_key in (
          '11111111-1111-4111-8111-111111111111'::uuid,
          '22222222-2222-4222-8222-222222222222'::uuid,
          '33333333-3333-4333-8333-333333333333'::uuid
        )
    );

update private.email_notification_outbox as o
  set lease_expires_at = clock_timestamp() + interval '1 day'
  where o.status = 'processing'
    and not exists (
      select 1
      from public.contact_enquiries as e
      where e.id = o.contact_enquiry_id
        and e.idempotency_key in (
          '11111111-1111-4111-8111-111111111111'::uuid,
          '22222222-2222-4222-8222-222222222222'::uuid,
          '33333333-3333-4333-8333-333333333333'::uuid
        )
    );

select is(
  (select count(*)::integer from public.claim_email_notifications(10)),
  3,
  'worker claims due pending rows'
);

create temporary table previous_notification_lease as
select id, lease_token, attempt_count, resend_idempotency_key
  from private.email_notification_outbox
  where contact_enquiry_id in (
    select e.id
    from public.contact_enquiries as e
    where e.idempotency_key in (
      '11111111-1111-4111-8111-111111111111'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '33333333-3333-4333-8333-333333333333'::uuid
    )
  )
  order by created_at, id
  limit 1;

update private.email_notification_outbox
  set lease_expires_at = clock_timestamp() - interval '1 minute'
  where id = (select id from previous_notification_lease);

select is(
  (select count(*)::integer from public.claim_email_notifications(10)),
  1,
  'worker reclaims a processing row whose lease expired'
);

select is(
  (select attempt_count from private.email_notification_outbox
    where id = (select id from previous_notification_lease)),
  (select attempt_count + 1 from previous_notification_lease),
  'reclaim increments the attempt counter'
);

select ok(
  (select lease_token <> (select lease_token from previous_notification_lease)
    from private.email_notification_outbox
    where id = (select id from previous_notification_lease)),
  'reclaim replaces the expired lease token'
);

select is(
  (select resend_idempotency_key from private.email_notification_outbox
    where id = (select id from previous_notification_lease)),
  (select resend_idempotency_key from previous_notification_lease),
  'reclaim preserves the stable Resend idempotency key'
);

create temporary table retention_target as
select e.id as enquiry_id, o.id as outbox_id
  from public.contact_enquiries as e
  join private.email_notification_outbox as o on o.contact_enquiry_id = e.id
  where e.idempotency_key = '11111111-1111-4111-8111-111111111111';

update public.contact_enquiries
  set created_at = clock_timestamp() - interval '366 days'
  where id = (select enquiry_id from retention_target);

update public.enquiry_activity_events as a
  set created_at = clock_timestamp() - make_interval(days => (
    select p.retention_days + 1
    from private.platform_retention_policies as p
    where p.data_class = 'activity_events'
  ))
  where a.work_item_id in (
    select w.id
    from public.enquiry_work_items as w
    join retention_target as r on r.enquiry_id = w.contact_enquiry_id
  );

update private.email_notification_outbox
  set status = 'failed',
      lease_token = null,
      lease_expires_at = null
  where id = (select outbox_id from retention_target);

update private.rate_limit_windows
  set expires_at = clock_timestamp() - interval '1 minute'
  where workflow = 'contact'
    and subject_type = 'email_hmac'
    and subject_hmac = decode(
      '1212121212121212121212121212121212121212121212121212121212121212',
      'hex'
    );

select lives_ok(
  'select private.purge_expired_enquiries()',
  'scheduled cleanup can purge expired records'
);

select is(
  (select count(*)::integer from public.contact_enquiries
    where idempotency_key = '11111111-1111-4111-8111-111111111111'),
  0,
  'cleanup deletes enquiries older than the configured retention period'
);

select is(
  (select count(*)::integer
    from private.email_notification_outbox
    where id = (select outbox_id from retention_target)),
  0,
  'enquiry deletion cascades to its outbox record'
);

select is(
  (select count(*)::integer from private.rate_limit_windows
    where workflow = 'contact'
      and subject_type = 'email_hmac'
      and subject_hmac = decode(
        '1212121212121212121212121212121212121212121212121212121212121212',
        'hex'
      )),
  0,
  'cleanup deletes expired rate-limit windows'
);

select * from finish();
rollback;
