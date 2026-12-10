create schema if not exists private;

do $$
begin
  if not exists (select 1 from pg_catalog.pg_roles where rolname = 'gts_rpc_owner') then
    create role gts_rpc_owner nologin bypassrls;
  end if;
end
$$;

grant gts_rpc_owner to postgres;

grant usage on schema public, private to gts_rpc_owner;
revoke all on schema private from public, anon, authenticated, service_role;

create table public.contact_enquiries (
  id uuid primary key default gen_random_uuid(),
  idempotency_key uuid not null unique,
  request_fingerprint bytea not null check (octet_length(request_fingerprint) = 32),
  fingerprint_key_version smallint not null check (fingerprint_key_version > 0),
  fingerprint_format_version smallint not null check (fingerprint_format_version > 0),
  created_at timestamptz not null default now(),
  privacy_notice_version text not null
    check (char_length(privacy_notice_version) between 1 and 50),
  privacy_acknowledged_at timestamptz not null,
  company text not null check (char_length(btrim(company)) between 1 and 200),
  project text check (project is null or char_length(project) <= 200),
  contact_name text not null check (char_length(btrim(contact_name)) between 1 and 200),
  email text not null check (char_length(email) between 3 and 254),
  requirement text not null check (char_length(btrim(requirement)) between 1 and 5000),
  quantity_scope text check (quantity_scope is null or char_length(quantity_scope) <= 500),
  delivery_location text check (
    delivery_location is null or char_length(delivery_location) <= 300
  ),
  required_date date
);

create table public.tender_enquiries (
  id uuid primary key default gen_random_uuid(),
  idempotency_key uuid not null unique,
  request_fingerprint bytea not null check (octet_length(request_fingerprint) = 32),
  fingerprint_key_version smallint not null check (fingerprint_key_version > 0),
  fingerprint_format_version smallint not null check (fingerprint_format_version > 0),
  created_at timestamptz not null default now(),
  privacy_notice_version text not null
    check (char_length(privacy_notice_version) between 1 and 50),
  privacy_acknowledged_at timestamptz not null,
  company text not null check (char_length(btrim(company)) between 1 and 200),
  project text not null check (char_length(btrim(project)) between 1 and 200),
  reference text check (reference is null or char_length(reference) <= 100),
  contact_name text not null check (char_length(btrim(contact_name)) between 1 and 200),
  email text not null check (char_length(email) between 3 and 254),
  telephone text check (telephone is null or char_length(telephone) <= 40),
  requirement_title text not null
    check (char_length(btrim(requirement_title)) between 1 and 250),
  requirement text not null check (char_length(btrim(requirement)) between 1 and 10000),
  category text check (
    category is null or category in (
      'Timber & Sheet Materials',
      'Thermal & Acoustic Insulation',
      'Sanitaryware & Washrooms',
      'Commercial Furniture & FF&E',
      'Electrical & MEP',
      'Bespoke & Manufactured',
      'High-Volume Sourcing',
      'Specialist Assets & Transport',
      'Other sourcing requirement'
    )
  ),
  estimated_quantity integer not null check (estimated_quantity > 0),
  unit text check (
    unit is null or unit in (
      'Pieces', 'Tonnes', 'Metres', 'Square metres', 'Cubic metres', 'Other'
    )
  ),
  delivery_location text not null
    check (char_length(btrim(delivery_location)) between 1 and 500),
  required_delivery_date date not null,
  tender_closing_date date not null
);

create index contact_enquiries_created_at_idx
  on public.contact_enquiries (created_at);
create index tender_enquiries_created_at_idx
  on public.tender_enquiries (created_at);

create table private.rate_limit_windows (
  workflow text not null check (workflow in ('contact', 'tender')),
  subject_type text not null check (subject_type in ('email_hmac', 'global')),
  key_version smallint not null check (key_version >= 0),
  subject_hmac bytea not null check (octet_length(subject_hmac) = 32),
  window_seconds integer not null check (window_seconds in (60, 900, 86400)),
  window_start timestamptz not null,
  request_count integer not null check (request_count > 0),
  expires_at timestamptz not null,
  primary key (
    workflow, subject_type, key_version, subject_hmac, window_seconds, window_start
  )
);

create index rate_limit_windows_expiry_idx
  on private.rate_limit_windows (expires_at);

create table private.email_notification_outbox (
  id uuid primary key default gen_random_uuid(),
  enquiry_type text not null check (enquiry_type in ('contact', 'tender')),
  contact_enquiry_id uuid
    references public.contact_enquiries(id) on delete cascade,
  tender_enquiry_id uuid
    references public.tender_enquiries(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'sent', 'failed')),
  attempt_count integer not null default 0 check (attempt_count >= 0),
  next_attempt_at timestamptz not null default now(),
  lease_expires_at timestamptz,
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  resend_idempotency_key text not null unique
    check (char_length(resend_idempotency_key) <= 256),
  resend_email_id text,
  last_error_code text
    check (last_error_code is null or char_length(last_error_code) <= 100),
  check (
    (enquiry_type = 'contact'
      and contact_enquiry_id is not null and tender_enquiry_id is null)
    or
    (enquiry_type = 'tender'
      and tender_enquiry_id is not null and contact_enquiry_id is null)
  )
);

create unique index email_outbox_contact_once_idx
  on private.email_notification_outbox (contact_enquiry_id)
  where contact_enquiry_id is not null;
create unique index email_outbox_tender_once_idx
  on private.email_notification_outbox (tender_enquiry_id)
  where tender_enquiry_id is not null;
create index email_outbox_due_idx
  on private.email_notification_outbox (next_attempt_at, created_at)
  where status = 'pending';
create index email_outbox_expired_lease_idx
  on private.email_notification_outbox (lease_expires_at)
  where status = 'processing';

create table private.retention_policies (
  workflow text primary key check (workflow in ('contact', 'tender')),
  retention_days integer not null default 365
    check (retention_days between 30 and 2555)
);

insert into private.retention_policies (workflow, retention_days)
values ('contact', 365), ('tender', 365)
on conflict (workflow) do nothing;

alter table public.contact_enquiries enable row level security;
alter table public.contact_enquiries force row level security;
alter table public.tender_enquiries enable row level security;
alter table public.tender_enquiries force row level security;
alter table private.rate_limit_windows enable row level security;
alter table private.rate_limit_windows force row level security;
alter table private.email_notification_outbox enable row level security;
alter table private.email_notification_outbox force row level security;
alter table private.retention_policies enable row level security;
alter table private.retention_policies force row level security;

revoke all on table public.contact_enquiries from public, anon, authenticated, service_role;
revoke all on table public.tender_enquiries from public, anon, authenticated, service_role;
revoke all on table private.rate_limit_windows from public, anon, authenticated, service_role;
revoke all on table private.email_notification_outbox from public, anon, authenticated, service_role;
revoke all on table private.retention_policies from public, anon, authenticated, service_role;

grant select, insert, delete on table public.contact_enquiries to gts_rpc_owner;
grant select, insert, delete on table public.tender_enquiries to gts_rpc_owner;
grant select, insert, update, delete on table private.rate_limit_windows to gts_rpc_owner;
grant select, insert, update, delete on table private.email_notification_outbox to gts_rpc_owner;
grant select, update on table private.retention_policies to gts_rpc_owner;

create or replace function private.admit_enquiry(
  p_workflow text,
  p_idempotency_key uuid,
  p_fingerprints jsonb,
  p_fingerprint_key_version smallint,
  p_fingerprint_format_version smallint,
  p_payload jsonb,
  p_rate_hashes jsonb,
  p_rate_key_version smallint,
  p_privacy_notice_version text
)
returns table (outcome text, enquiry_id uuid)
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_now timestamptz;
  v_id uuid;
  v_existing_fingerprint bytea;
  v_existing_key_version smallint;
  v_existing_format_version smallint;
  v_candidate text;
  v_window_start timestamptz;
  v_subject record;
  v_email_hash bytea;
  v_global_hash bytea := decode(repeat('00', 32), 'hex');
  v_window_seconds integer;
begin
  if p_workflow not in ('contact', 'tender') then
    raise exception using errcode = '22023', message = 'invalid workflow';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gts:admission:' || p_workflow, 0)
  );
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'gts:idempotency:' || p_workflow || ':' || p_idempotency_key::text, 0
    )
  );
  v_now := clock_timestamp();

  if p_workflow = 'contact' then
    select e.id, e.request_fingerprint, e.fingerprint_key_version,
           e.fingerprint_format_version
      into v_id, v_existing_fingerprint, v_existing_key_version,
           v_existing_format_version
      from public.contact_enquiries as e
      where e.idempotency_key = p_idempotency_key;
  else
    select e.id, e.request_fingerprint, e.fingerprint_key_version,
           e.fingerprint_format_version
      into v_id, v_existing_fingerprint, v_existing_key_version,
           v_existing_format_version
      from public.tender_enquiries as e
      where e.idempotency_key = p_idempotency_key;
  end if;

  if found then
    v_candidate := p_fingerprints ->> (
      v_existing_format_version::text || ':' || v_existing_key_version::text
    );
    if v_candidate is null then
      return query select 'fingerprint_key_unavailable'::text, v_id;
      return;
    end if;
    if decode(v_candidate, 'hex') is distinct from v_existing_fingerprint then
      return query select 'conflict'::text, v_id;
      return;
    end if;
    return query select 'duplicate'::text, v_id;
    return;
  end if;

  if not (p_fingerprints ? (p_fingerprint_format_version::text || ':' || p_fingerprint_key_version::text))
     or not (p_rate_hashes ? p_rate_key_version::text) then
    raise exception using errcode = '22023', message = 'missing active HMAC version';
  end if;
  if p_payload ->> 'privacyAcknowledged' is distinct from 'true'
     or p_privacy_notice_version is null
     or char_length(p_privacy_notice_version) not between 1 and 50 then
    raise exception using errcode = '22023', message = 'privacy acknowledgement required';
  end if;

  for v_subject in
    select item.key::smallint as key_version, item.value as hash_hex
      from pg_catalog.jsonb_each_text(p_rate_hashes) as item
      order by item.key::smallint
  loop
    v_email_hash := decode(v_subject.hash_hex, 'hex');
    if octet_length(v_email_hash) <> 32 then
      raise exception using errcode = '22023', message = 'invalid rate hash';
    end if;

    foreach v_window_seconds in array array[900, 86400]
    loop
      v_window_start := to_timestamp(
        floor(extract(epoch from v_now) / v_window_seconds) * v_window_seconds
      );
      if exists (
        select 1
          from private.rate_limit_windows as r
          where r.workflow = p_workflow
            and r.subject_type = 'email_hmac'
            and r.key_version = v_subject.key_version
            and r.subject_hmac = v_email_hash
            and r.window_seconds = v_window_seconds
            and r.window_start = v_window_start
            and r.request_count >= case when v_window_seconds = 900 then 3 else 10 end
      ) then
        return query select 'rate_limited'::text, null::uuid;
        return;
      end if;
    end loop;
  end loop;

  v_window_start := to_timestamp(floor(extract(epoch from v_now) / 60) * 60);
  if exists (
    select 1
      from private.rate_limit_windows as r
      where r.workflow = p_workflow
        and r.subject_type = 'global'
        and r.key_version = 0
        and r.subject_hmac = v_global_hash
        and r.window_seconds = 60
        and r.window_start = v_window_start
        and r.request_count >= 60
  ) then
    return query select 'rate_limited'::text, null::uuid;
    return;
  end if;

  for v_subject in
    select item.key::smallint as key_version, item.value as hash_hex
      from pg_catalog.jsonb_each_text(p_rate_hashes) as item
      order by item.key::smallint
  loop
    v_email_hash := decode(v_subject.hash_hex, 'hex');
    foreach v_window_seconds in array array[900, 86400]
    loop
      v_window_start := to_timestamp(
        floor(extract(epoch from v_now) / v_window_seconds) * v_window_seconds
      );
      insert into private.rate_limit_windows (
        workflow, subject_type, key_version, subject_hmac,
        window_seconds, window_start, request_count, expires_at
      ) values (
        p_workflow, 'email_hmac', v_subject.key_version, v_email_hash,
        v_window_seconds, v_window_start, 1,
        v_window_start + (v_window_seconds * interval '1 second') + interval '1 day'
      )
      on conflict (workflow, subject_type, key_version, subject_hmac, window_seconds, window_start)
      do update set request_count = private.rate_limit_windows.request_count + 1;
    end loop;
  end loop;

  v_window_start := to_timestamp(floor(extract(epoch from v_now) / 60) * 60);
  insert into private.rate_limit_windows (
    workflow, subject_type, key_version, subject_hmac,
    window_seconds, window_start, request_count, expires_at
  ) values (
    p_workflow, 'global', 0, v_global_hash,
    60, v_window_start, 1, v_window_start + interval '1 day'
  )
  on conflict (workflow, subject_type, key_version, subject_hmac, window_seconds, window_start)
  do update set request_count = private.rate_limit_windows.request_count + 1;

  if p_workflow = 'contact' then
    v_candidate := p_fingerprints ->> (
      p_fingerprint_format_version::text || ':' || p_fingerprint_key_version::text
    );
    insert into public.contact_enquiries (
      idempotency_key, request_fingerprint, fingerprint_key_version,
      fingerprint_format_version, privacy_notice_version, privacy_acknowledged_at,
      company, project, contact_name, email, requirement, quantity_scope,
      delivery_location, required_date
    ) values (
      p_idempotency_key, decode(v_candidate, 'hex'), p_fingerprint_key_version,
      p_fingerprint_format_version, p_privacy_notice_version, v_now,
      p_payload ->> 'company', nullif(p_payload ->> 'project', ''),
      p_payload ->> 'contactName', lower(btrim(p_payload ->> 'email')),
      p_payload ->> 'requirement', nullif(p_payload ->> 'quantityScope', ''),
      nullif(p_payload ->> 'deliveryLocation', ''),
      nullif(p_payload ->> 'requiredDate', '')::date
    ) returning id into v_id;

    insert into private.email_notification_outbox (
      enquiry_type, contact_enquiry_id, resend_idempotency_key
    ) values ('contact', v_id, 'gts/contact/' || v_id::text);
  else
    v_candidate := p_fingerprints ->> (
      p_fingerprint_format_version::text || ':' || p_fingerprint_key_version::text
    );
    insert into public.tender_enquiries (
      idempotency_key, request_fingerprint, fingerprint_key_version,
      fingerprint_format_version, privacy_notice_version, privacy_acknowledged_at,
      company, project, reference, contact_name, email, telephone,
      requirement_title, requirement, category, estimated_quantity, unit,
      delivery_location, required_delivery_date, tender_closing_date
    ) values (
      p_idempotency_key, decode(v_candidate, 'hex'), p_fingerprint_key_version,
      p_fingerprint_format_version, p_privacy_notice_version, v_now,
      p_payload ->> 'company', p_payload ->> 'project',
      nullif(p_payload ->> 'reference', ''), p_payload ->> 'contactName',
      lower(btrim(p_payload ->> 'email')), nullif(p_payload ->> 'telephone', ''),
      p_payload ->> 'requirementTitle', p_payload ->> 'requirement',
      nullif(p_payload ->> 'category', ''),
      (p_payload ->> 'estimatedQuantity')::integer,
      nullif(p_payload ->> 'unit', ''), p_payload ->> 'deliveryLocation',
      (p_payload ->> 'requiredDeliveryDate')::date,
      (p_payload ->> 'tenderClosingDate')::date
    ) returning id into v_id;

    insert into private.email_notification_outbox (
      enquiry_type, tender_enquiry_id, resend_idempotency_key
    ) values ('tender', v_id, 'gts/tender/' || v_id::text);
  end if;

  return query select 'created'::text, v_id;
end
$function$;

create or replace function public.submit_contact_enquiry(
  p_idempotency_key uuid,
  p_fingerprints jsonb,
  p_fingerprint_key_version smallint,
  p_fingerprint_format_version smallint,
  p_payload jsonb,
  p_rate_hashes jsonb,
  p_rate_key_version smallint,
  p_privacy_notice_version text
)
returns table (outcome text, enquiry_id uuid)
language sql
security definer
set search_path = pg_catalog
as $function$
  select *
    from private.admit_enquiry(
      'contact', p_idempotency_key, p_fingerprints, p_fingerprint_key_version,
      p_fingerprint_format_version, p_payload, p_rate_hashes,
      p_rate_key_version, p_privacy_notice_version
    );
$function$;

create or replace function public.submit_tender_enquiry(
  p_idempotency_key uuid,
  p_fingerprints jsonb,
  p_fingerprint_key_version smallint,
  p_fingerprint_format_version smallint,
  p_payload jsonb,
  p_rate_hashes jsonb,
  p_rate_key_version smallint,
  p_privacy_notice_version text
)
returns table (outcome text, enquiry_id uuid)
language sql
security definer
set search_path = pg_catalog
as $function$
  select *
    from private.admit_enquiry(
      'tender', p_idempotency_key, p_fingerprints, p_fingerprint_key_version,
      p_fingerprint_format_version, p_payload, p_rate_hashes,
      p_rate_key_version, p_privacy_notice_version
    );
$function$;

grant create on schema public, private to gts_rpc_owner;

alter function private.admit_enquiry(
  text, uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) owner to gts_rpc_owner;
alter function public.submit_contact_enquiry(
  uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) owner to gts_rpc_owner;
alter function public.submit_tender_enquiry(
  uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) owner to gts_rpc_owner;

revoke create on schema public, private from gts_rpc_owner;

revoke all on function private.admit_enquiry(
  text, uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) from public, anon, authenticated, service_role;
grant execute on function private.admit_enquiry(
  text, uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) to gts_rpc_owner;

revoke all on function public.submit_contact_enquiry(
  uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) from public, anon, authenticated, service_role;
revoke all on function public.submit_tender_enquiry(
  uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) from public, anon, authenticated, service_role;
grant execute on function public.submit_contact_enquiry(
  uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) to service_role;
grant execute on function public.submit_tender_enquiry(
  uuid, jsonb, smallint, smallint, jsonb, jsonb, smallint, text
) to service_role;

alter default privileges for role postgres in schema public
  revoke execute on functions from public, anon, authenticated, service_role;
