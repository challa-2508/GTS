alter table private.email_notification_outbox
  add column lease_token uuid;

alter table private.email_notification_outbox
  add constraint email_outbox_lease_state_check
  check (
    (status = 'processing'
      and lease_token is not null
      and lease_expires_at is not null)
    or
    (status <> 'processing'
      and lease_token is null
      and lease_expires_at is null)
  );

create or replace function private.claim_email_notifications(p_batch_size integer default 10)
returns table (
  outbox_id uuid,
  lease_token uuid,
  enquiry_type text,
  resend_idempotency_key text,
  attempt_count integer,
  created_at timestamptz,
  enquiry_data jsonb
)
language sql
security definer
set search_path = pg_catalog
as $function$
  with candidates as (
    select o.id
      from private.email_notification_outbox as o
      where (
        o.status = 'pending'
        and o.next_attempt_at <= clock_timestamp()
      ) or (
        o.status = 'processing'
        and o.lease_expires_at <= clock_timestamp()
      )
      order by
        case
          when o.status = 'pending' then o.next_attempt_at
          else o.lease_expires_at
        end,
        o.created_at
      limit least(greatest(coalesce(p_batch_size, 10), 1), 20)
      for update skip locked
  ),
  claimed as (
    update private.email_notification_outbox as o
      set status = 'processing',
          attempt_count = o.attempt_count + 1,
          lease_expires_at = clock_timestamp() + interval '5 minutes',
          lease_token = gen_random_uuid()
      from candidates as c
      where o.id = c.id
      returning o.id, o.lease_token, o.enquiry_type,
                o.resend_idempotency_key, o.attempt_count, o.created_at,
                o.contact_enquiry_id, o.tender_enquiry_id
  )
  select c.id,
         c.lease_token,
         c.enquiry_type,
         c.resend_idempotency_key,
         c.attempt_count,
         c.created_at,
         case c.enquiry_type
           when 'contact' then (
             select jsonb_build_object(
               'company', e.company,
               'project', e.project,
               'contactName', e.contact_name,
               'email', e.email,
               'requirement', e.requirement,
               'quantityScope', e.quantity_scope,
               'deliveryLocation', e.delivery_location,
               'requiredDate', e.required_date
             )
             from public.contact_enquiries as e
             where e.id = c.contact_enquiry_id
           )
           else (
             select jsonb_build_object(
               'company', e.company,
               'project', e.project,
               'reference', e.reference,
               'contactName', e.contact_name,
               'email', e.email,
               'telephone', e.telephone,
               'requirementTitle', e.requirement_title,
               'requirement', e.requirement,
               'category', e.category,
               'estimatedQuantity', e.estimated_quantity,
               'unit', e.unit,
               'deliveryLocation', e.delivery_location,
               'requiredDeliveryDate', e.required_delivery_date,
               'tenderClosingDate', e.tender_closing_date
             )
             from public.tender_enquiries as e
             where e.id = c.tender_enquiry_id
           )
         end
    from claimed as c;
$function$;

create or replace function private.complete_email_notification(
  p_outbox_id uuid,
  p_lease_token uuid,
  p_outcome text,
  p_resend_email_id text default null,
  p_error_code text default null,
  p_next_attempt_at timestamptz default null
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_rows integer;
begin
  if p_outcome not in ('sent', 'retry', 'failed') then
    raise exception using errcode = '22023', message = 'invalid notification outcome';
  end if;
  if p_outcome = 'retry' and p_next_attempt_at is null then
    raise exception using errcode = '22023', message = 'retry time required';
  end if;
  if p_error_code is not null and p_error_code !~ '^[A-Z0-9_]{1,100}$' then
    raise exception using errcode = '22023', message = 'invalid notification error code';
  end if;

  update private.email_notification_outbox as o
    set status = case when p_outcome = 'retry' then 'pending' else p_outcome end,
        sent_at = case when p_outcome = 'sent' then clock_timestamp() else null end,
        resend_email_id = case when p_outcome = 'sent' then p_resend_email_id else null end,
        next_attempt_at = case when p_outcome = 'retry' then p_next_attempt_at else o.next_attempt_at end,
        last_error_code = case when p_outcome = 'sent' then null else p_error_code end,
        lease_expires_at = null,
        lease_token = null
    where o.id = p_outbox_id
      and o.status = 'processing'
      and o.lease_token = p_lease_token;
  get diagnostics v_rows = row_count;
  return v_rows = 1;
end
$function$;

create or replace function private.purge_expired_enquiries()
returns void
language plpgsql
security definer
set search_path = pg_catalog
as $function$
begin
  delete from public.contact_enquiries as e
    using private.retention_policies as p
    where p.workflow = 'contact'
      and e.created_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from public.tender_enquiries as e
    using private.retention_policies as p
    where p.workflow = 'tender'
      and e.created_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from private.rate_limit_windows
    where expires_at <= clock_timestamp();
end
$function$;

grant create on schema public, private to gts_rpc_owner;

alter function private.claim_email_notifications(integer) owner to gts_rpc_owner;
alter function private.complete_email_notification(uuid, uuid, text, text, text, timestamptz)
  owner to gts_rpc_owner;
alter function private.purge_expired_enquiries() owner to gts_rpc_owner;

create or replace function public.claim_email_notifications(p_batch_size integer default 10)
returns table (
  outbox_id uuid,
  lease_token uuid,
  enquiry_type text,
  resend_idempotency_key text,
  attempt_count integer,
  created_at timestamptz,
  enquiry_data jsonb
)
language sql
security definer
set search_path = pg_catalog
as $function$
  select *
    from private.claim_email_notifications(p_batch_size);
$function$;

create or replace function public.complete_email_notification(
  p_outbox_id uuid,
  p_lease_token uuid,
  p_outcome text,
  p_resend_email_id text default null,
  p_error_code text default null,
  p_next_attempt_at timestamptz default null
)
returns table (completed boolean)
language sql
security definer
set search_path = pg_catalog
as $function$
  select private.complete_email_notification(
    p_outbox_id, p_lease_token, p_outcome, p_resend_email_id,
    p_error_code, p_next_attempt_at
  );
$function$;

alter function public.claim_email_notifications(integer) owner to gts_rpc_owner;
alter function public.complete_email_notification(uuid, uuid, text, text, text, timestamptz)
  owner to gts_rpc_owner;

revoke create on schema public, private from gts_rpc_owner;

revoke all on function private.claim_email_notifications(integer)
  from public, anon, authenticated, service_role;
revoke all on function private.complete_email_notification(uuid, uuid, text, text, text, timestamptz)
  from public, anon, authenticated, service_role;
revoke all on function private.purge_expired_enquiries()
  from public, anon, authenticated, service_role;
grant execute on function private.claim_email_notifications(integer) to gts_rpc_owner;
grant execute on function private.complete_email_notification(uuid, uuid, text, text, text, timestamptz)
  to gts_rpc_owner;
grant execute on function private.purge_expired_enquiries() to gts_rpc_owner;

revoke all on function public.claim_email_notifications(integer)
  from public, anon, authenticated, service_role;
revoke all on function public.complete_email_notification(uuid, uuid, text, text, text, timestamptz)
  from public, anon, authenticated, service_role;
grant execute on function public.claim_email_notifications(integer) to service_role;
grant execute on function public.complete_email_notification(uuid, uuid, text, text, text, timestamptz)
  to service_role;

create extension if not exists pg_cron;

select cron.schedule(
  'gts-enquiry-retention-cleanup',
  '15 2 * * *',
  'select private.purge_expired_enquiries();'
);
