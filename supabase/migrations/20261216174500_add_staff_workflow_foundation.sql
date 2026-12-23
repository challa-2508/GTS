do $migration_prerequisite_guard$
begin
  if pg_catalog.to_regclass('public.contact_enquiries') is null
    or pg_catalog.to_regclass('public.tender_enquiries') is null
    or pg_catalog.to_regclass('private.email_notification_outbox') is null
    or pg_catalog.to_regclass('private.retention_policies') is null
    or pg_catalog.to_regprocedure('private.purge_expired_enquiries()') is null
    or pg_catalog.to_regprocedure(
      'private.claim_email_notifications(integer)'
    ) is null
    or pg_catalog.to_regprocedure(
      'private.complete_email_notification(uuid,uuid,text,text,text,timestamp with time zone)'
    ) is null
    or not exists (
      select 1
      from pg_catalog.pg_roles
      where rolname = 'gts_rpc_owner'
    ) then
    raise exception using errcode = '55000',
      message = 'staff workflow migration prerequisites are missing; apply the existing enquiry backend and notification migrations first';
  end if;
end
$migration_prerequisite_guard$;

do $rpc_owner_security_guard$
declare
  v_rpc_owner_oid oid;
  v_postgres_oid oid;
begin
  select r.oid into v_rpc_owner_oid
  from pg_catalog.pg_roles as r
  where r.rolname = 'gts_rpc_owner';

  if v_rpc_owner_oid is null then
    raise exception using errcode = '55000',
      message = 'gts_rpc_owner role is missing; inspect the prerequisite migrations';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_roles as r
    where r.oid = v_rpc_owner_oid
      and (r.rolcanlogin or r.rolsuper or not r.rolbypassrls)
  ) then
    raise exception using errcode = '55000',
      message = 'gts_rpc_owner must be NOLOGIN, NOSUPERUSER, and BYPASSRLS; review the role manually';
  end if;

  select r.oid into v_postgres_oid
  from pg_catalog.pg_roles as r
  where r.rolname = 'postgres';

  if v_postgres_oid is null then
    raise exception using errcode = '55000',
      message = 'postgres role is missing; inspect the database role configuration';
  end if;

  if not exists (
    select 1
    from pg_catalog.pg_auth_members as m
    where m.roleid = v_rpc_owner_oid
      and m.member = v_postgres_oid
  ) then
    raise exception using errcode = '55000',
      message = 'expected gts_rpc_owner membership for postgres is missing; inspect role memberships';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_auth_members as m
    where (m.roleid = v_rpc_owner_oid and m.member <> v_postgres_oid)
      or m.member = v_rpc_owner_oid
  ) then
    raise exception using errcode = '55000',
      message = 'unexpected gts_rpc_owner membership found; inspect role memberships without automatic changes';
  end if;
end
$rpc_owner_security_guard$;

do $migration_guard$
declare
  v_outbox_oid oid;
begin
  v_outbox_oid := pg_catalog.to_regclass('private.email_notification_outbox');
  if v_outbox_oid is null then
    raise exception using errcode = '55000',
      message = 'staff workflow migration prerequisites are missing; apply the existing enquiry backend and notification migrations first';
  end if;

  if exists (
    select 1
    from pg_catalog.unnest(array[
      'public.staff_profiles',
      'public.enquiry_work_items',
      'public.enquiry_activity_events',
      'public.enquiry_notes',
      'public.follow_up_tasks',
      'public.enquiry_documents',
      'private.admin_audit_events',
      'private.email_delivery_events',
      'private.platform_retention_policies'
    ]) as migration_relation(name)
    where pg_catalog.to_regclass(migration_relation.name) is not null
  )
  or pg_catalog.to_regprocedure('private.create_enquiry_work_item()') is not null
  or pg_catalog.to_regprocedure('private.apply_gts_document_retention_policy()') is not null
  or pg_catalog.to_regprocedure('private.set_outbox_work_item()') is not null
  or pg_catalog.to_regprocedure('public.gts_is_admin_mfa()') is not null
  or pg_catalog.to_regprocedure('public.gts_is_active_staff()') is not null
  or pg_catalog.to_regprocedure('public.gts_can_access_work_item(uuid)') is not null
  or pg_catalog.to_regprocedure(
    'public.manage_gts_staff_profile(uuid,text,boolean)'
  ) is not null then
    raise exception using errcode = '55000',
      message = 'staff workflow migration appears partially or fully applied; inspect Supabase migration history';
  end if;
  if pg_catalog.to_regprocedure(
      'public.transition_gts_enquiry(uuid,bigint,text,text)'
    ) is not null
    or pg_catalog.to_regprocedure(
      'public.assign_gts_enquiry(uuid,bigint,uuid)'
    ) is not null
    or pg_catalog.to_regprocedure(
      'public.set_gts_enquiry_priority(uuid,bigint,smallint)'
    ) is not null
    or pg_catalog.to_regprocedure('public.add_gts_enquiry_note(uuid,text)') is not null
    or pg_catalog.to_regprocedure(
      'public.create_gts_follow_up(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone)'
    ) is not null
    or pg_catalog.to_regprocedure(
      'public.complete_gts_follow_up(uuid,bigint)'
    ) is not null
    or pg_catalog.to_regprocedure(
      'public.record_gts_email_delivery_event(uuid,text,text,timestamp with time zone,jsonb)'
    ) is not null
    or pg_catalog.to_regprocedure(
      'public.claim_expired_gts_documents(integer)'
    ) is not null
    or pg_catalog.to_regprocedure(
      'public.complete_gts_document_deletion(uuid,uuid,boolean,text)'
    ) is not null
    or pg_catalog.to_regclass('private.email_outbox_work_item_idx') is not null
    or pg_catalog.to_regclass('public.contact_enquiries_required_date_idx') is not null
    or pg_catalog.to_regclass('public.tender_enquiries_closing_date_idx') is not null
    or pg_catalog.to_regclass('public.tender_enquiries_required_delivery_date_idx') is not null
    or exists (
      select 1
      from pg_catalog.pg_attribute as a
      where a.attrelid = v_outbox_oid
        and a.attname = 'work_item_id'
        and not a.attisdropped
    )
    or exists (
      select 1
      from pg_catalog.pg_constraint as c
      where c.conrelid = v_outbox_oid
        and c.conname = 'email_outbox_work_item_fk'
    )
    or exists (
      select 1
      from pg_catalog.pg_trigger as t
      where t.tgrelid = v_outbox_oid
        and t.tgname = 'email_outbox_set_work_item'
        and not t.tgisinternal
    )
    or exists (
      select 1
      from pg_catalog.pg_policy as p
      where p.polname in (
        'gts_staff_read_clean_storage_objects',
        'contact_enquiries_staff_read',
        'tender_enquiries_staff_read'
      )
    ) then
    raise exception using errcode = '55000',
      message = 'staff workflow migration appears partially or fully applied; inspect Supabase migration history';
  end if;
end
$migration_guard$;

create table public.staff_profiles (
  user_id uuid primary key references auth.users(id) on delete restrict,
  role text not null check (role in ('admin', 'staff')),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid references public.staff_profiles(user_id) on delete set null
);

create table public.enquiry_work_items (
  id uuid primary key default gen_random_uuid(),
  source_type text not null check (source_type in ('contact', 'tender')),
  contact_enquiry_id uuid unique
    references public.contact_enquiries(id) on delete cascade,
  tender_enquiry_id uuid unique
    references public.tender_enquiries(id) on delete cascade,
  status text not null default 'new',
  priority smallint not null default 2 check (priority between 1 and 4),
  assigned_staff_id uuid references public.staff_profiles(user_id) on delete set null,
  created_by_staff_id uuid references public.staff_profiles(user_id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version bigint not null default 1 check (version > 0),
  check (
    (source_type = 'contact'
      and contact_enquiry_id is not null
      and tender_enquiry_id is null
      and status in (
        'new', 'under_review', 'in_progress', 'awaiting_information',
        'quoted', 'won', 'lost', 'closed'
      ))
    or
    (source_type = 'tender'
      and tender_enquiry_id is not null
      and contact_enquiry_id is null
      and status in (
        'new', 'qualification', 'bid_decision', 'preparing', 'submitted',
        'awaiting_clarification', 'awarded', 'not_awarded', 'withdrawn', 'closed'
      ))
  )
);

create table public.enquiry_activity_events (
  id uuid primary key default gen_random_uuid(),
  work_item_id uuid not null
    references public.enquiry_work_items(id) on delete cascade,
  actor_user_id uuid references public.staff_profiles(user_id) on delete set null,
  event_type text not null check (event_type in (
    'received', 'status_changed', 'assigned', 'priority_changed',
    'note_added', 'follow_up_created', 'follow_up_completed',
    'document_uploaded', 'document_quarantined', 'document_deleted'
  )),
  from_status text,
  to_status text,
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object'
      and octet_length(metadata::text) <= 4096),
  created_at timestamptz not null default now()
);

create table public.enquiry_notes (
  id uuid primary key default gen_random_uuid(),
  work_item_id uuid not null
    references public.enquiry_work_items(id) on delete cascade,
  author_user_id uuid not null
    references public.staff_profiles(user_id) on delete restrict,
  body text not null
    check (char_length(btrim(body)) between 1 and 10000),
  created_at timestamptz not null default now()
);

create table public.follow_up_tasks (
  id uuid primary key default gen_random_uuid(),
  work_item_id uuid not null
    references public.enquiry_work_items(id) on delete cascade,
  assigned_staff_id uuid not null
    references public.staff_profiles(user_id) on delete restrict,
  created_by_user_id uuid not null
    references public.staff_profiles(user_id) on delete restrict,
  title text not null check (char_length(btrim(title)) between 1 and 200),
  description text check (description is null or char_length(description) <= 2000),
  due_at timestamptz not null,
  remind_at timestamptz,
  status text not null default 'pending'
    check (status in ('pending', 'completed', 'cancelled')),
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version bigint not null default 1 check (version > 0),
  check (
    (status = 'completed' and completed_at is not null)
    or (status <> 'completed' and completed_at is null)
  ),
  check (remind_at is null or remind_at <= due_at)
);

create table public.enquiry_documents (
  id uuid primary key default gen_random_uuid(),
  work_item_id uuid not null
    references public.enquiry_work_items(id) on delete cascade,
  uploaded_by_user_id uuid not null
    references public.staff_profiles(user_id) on delete restrict,
  bucket_id text not null default 'gts-private'
    check (bucket_id = 'gts-private'),
  object_path text not null unique
    check (char_length(object_path) between 1 and 500),
  original_filename text not null
    check (char_length(btrim(original_filename)) between 1 and 255),
  content_type text not null check (content_type in (
    'application/pdf',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'image/jpeg',
    'image/png'
  )),
  size_bytes bigint not null
    check (size_bytes between 1 and 20971520),
  sha256 bytea check (sha256 is null or octet_length(sha256) = 32),
  scan_status text not null default 'pending'
    check (scan_status in ('pending', 'clean', 'quarantined')),
  created_at timestamptz not null default now(),
  retention_due_at timestamptz not null default (now() + interval '365 days'),
  storage_deleted_at timestamptz,
  delete_attempts integer not null default 0 check (delete_attempts >= 0),
  next_delete_attempt_at timestamptz not null default now(),
  delete_lease_token uuid,
  delete_lease_expires_at timestamptz,
  last_delete_error_code text
    check (last_delete_error_code is null
      or last_delete_error_code ~ '^[A-Z0-9_]{1,100}$'),
  check (
    (delete_lease_token is null and delete_lease_expires_at is null)
    or (delete_lease_token is not null and delete_lease_expires_at is not null)
  )
);

create table private.admin_audit_events (
  id uuid primary key default gen_random_uuid(),
  actor_user_id uuid references public.staff_profiles(user_id) on delete set null,
  action text not null check (action in (
    'staff_profile_created', 'staff_role_changed', 'staff_disabled',
    'staff_enabled', 'data_exported', 'retention_policy_changed'
  )),
  target_type text not null
    check (target_type in ('staff_profile', 'enquiry', 'retention_policy')),
  target_id uuid,
  request_id text check (request_id is null or char_length(request_id) <= 200),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object'
      and octet_length(metadata::text) <= 4096),
  created_at timestamptz not null default now()
);

create table private.email_delivery_events (
  id uuid primary key default gen_random_uuid(),
  outbox_id uuid not null
    references private.email_notification_outbox(id) on delete cascade,
  provider text not null check (provider = 'resend'),
  provider_event_id text not null
    check (char_length(provider_event_id) between 1 and 200),
  event_type text not null check (event_type in (
    'accepted', 'delivered', 'delivery_delayed', 'bounced',
    'complained', 'failed'
  )),
  occurred_at timestamptz not null,
  received_at timestamptz not null default now(),
  event_data jsonb not null default '{}'::jsonb
    check (jsonb_typeof(event_data) = 'object'
      and octet_length(event_data::text) <= 4096
      and event_data - 'reason_code' = '{}'::jsonb
      and (
        not (event_data ? 'reason_code')
        or (
          jsonb_typeof(event_data -> 'reason_code') = 'string'
          and event_data ->> 'reason_code' ~ '^[A-Z0-9_]{1,100}$'
        )
      )),
  unique (provider, provider_event_id)
);

create table private.platform_retention_policies (
  data_class text primary key check (data_class in (
    'notes', 'follow_up_tasks', 'activity_events',
    'documents', 'email_delivery_events', 'admin_audit_events'
  )),
  retention_days integer not null check (retention_days between 30 and 2555),
  updated_at timestamptz not null default now()
);

insert into private.platform_retention_policies (data_class, retention_days)
values
  ('notes', 365),
  ('follow_up_tasks', 365),
  ('activity_events', 365),
  ('documents', 365),
  ('email_delivery_events', 365),
  ('admin_audit_events', 2555);

create index staff_profiles_active_role_idx
  on public.staff_profiles (role, user_id)
  where is_active;
create index enquiry_work_items_assignment_status_idx
  on public.enquiry_work_items (assigned_staff_id, status, updated_at desc);
create index enquiry_work_items_status_priority_idx
  on public.enquiry_work_items (status, priority, updated_at desc);
create index enquiry_activity_work_item_created_idx
  on public.enquiry_activity_events (work_item_id, created_at desc);
create index enquiry_notes_work_item_created_idx
  on public.enquiry_notes (work_item_id, created_at desc);
create index follow_up_tasks_pending_due_idx
  on public.follow_up_tasks (due_at, assigned_staff_id)
  where status = 'pending';
create index follow_up_tasks_pending_reminder_idx
  on public.follow_up_tasks (remind_at, assigned_staff_id)
  where status = 'pending' and remind_at is not null;
create index follow_up_tasks_work_item_created_idx
  on public.follow_up_tasks (work_item_id, created_at desc);
create index enquiry_documents_work_item_created_idx
  on public.enquiry_documents (work_item_id, created_at desc);
create index enquiry_documents_pending_scan_idx
  on public.enquiry_documents (created_at, id)
  where scan_status = 'pending';
create index enquiry_documents_retention_due_idx
  on public.enquiry_documents (retention_due_at, next_delete_attempt_at)
  where storage_deleted_at is null;
create index enquiry_documents_expired_lease_idx
  on public.enquiry_documents (delete_lease_expires_at)
  where delete_lease_token is not null;
create index contact_enquiries_required_date_idx
  on public.contact_enquiries (required_date)
  where required_date is not null;
create index tender_enquiries_closing_date_idx
  on public.tender_enquiries (tender_closing_date);
create index tender_enquiries_required_delivery_date_idx
  on public.tender_enquiries (required_delivery_date);
create index admin_audit_events_created_idx
  on private.admin_audit_events (created_at desc);
create index admin_audit_events_actor_created_idx
  on private.admin_audit_events (actor_user_id, created_at desc);
create index admin_audit_events_action_created_idx
  on private.admin_audit_events (action, created_at desc);
create index email_delivery_events_outbox_occurred_idx
  on private.email_delivery_events (outbox_id, occurred_at desc);
create index email_delivery_events_type_occurred_idx
  on private.email_delivery_events (event_type, occurred_at desc);
create index email_delivery_events_retention_idx
  on private.email_delivery_events (received_at);

alter table public.enquiry_work_items enable row level security;
alter table public.enquiry_work_items force row level security;
alter table public.staff_profiles enable row level security;
alter table public.staff_profiles force row level security;
alter table public.enquiry_notes enable row level security;
alter table public.enquiry_notes force row level security;
alter table public.follow_up_tasks enable row level security;
alter table public.follow_up_tasks force row level security;
alter table public.enquiry_activity_events enable row level security;
alter table public.enquiry_activity_events force row level security;
alter table public.enquiry_documents enable row level security;
alter table public.enquiry_documents force row level security;
alter table private.admin_audit_events enable row level security;
alter table private.admin_audit_events force row level security;
alter table private.email_delivery_events enable row level security;
alter table private.email_delivery_events force row level security;
alter table private.platform_retention_policies enable row level security;
alter table private.platform_retention_policies force row level security;

revoke all on table public.staff_profiles, public.enquiry_work_items,
  public.enquiry_notes, public.follow_up_tasks, public.enquiry_activity_events,
  public.enquiry_documents from public, anon, authenticated, service_role;
revoke all on table private.admin_audit_events, private.email_delivery_events,
  private.platform_retention_policies
  from public, anon, authenticated, service_role;
revoke all on table public.contact_enquiries, public.tender_enquiries
  from anon, authenticated;

grant select on table public.staff_profiles, public.enquiry_work_items,
  public.enquiry_notes, public.follow_up_tasks,
  public.enquiry_activity_events, public.enquiry_documents
  to authenticated;
grant select on table public.contact_enquiries, public.tender_enquiries
  to authenticated;

grant select on table public.staff_profiles,
  public.enquiry_work_items, public.enquiry_notes, public.follow_up_tasks,
  public.enquiry_activity_events, public.enquiry_documents
  to gts_rpc_owner;
grant insert, update on table public.staff_profiles to gts_rpc_owner;
grant insert, update on table public.enquiry_work_items to gts_rpc_owner;
grant insert, delete on table public.enquiry_activity_events to gts_rpc_owner;
grant insert, delete on table public.enquiry_notes to gts_rpc_owner;
grant insert, update, delete on table public.follow_up_tasks to gts_rpc_owner;
grant select, insert, update, delete on table public.enquiry_documents
  to gts_rpc_owner;
grant select, insert, delete on table private.admin_audit_events
  to gts_rpc_owner;
grant select, insert, delete on table private.email_delivery_events
  to gts_rpc_owner;
grant select, update on table private.platform_retention_policies
  to gts_rpc_owner;
grant select on table private.retention_policies to gts_rpc_owner;

grant create on schema public, private to gts_rpc_owner;

create function private.apply_gts_document_retention_policy()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_retention_days integer;
begin
  select p.retention_days into v_retention_days
  from private.platform_retention_policies as p
  where p.data_class = 'documents';
  if v_retention_days is null then
    raise exception using errcode = '55000',
      message = 'document retention policy is not configured';
  end if;

  new.retention_due_at := coalesce(new.created_at, clock_timestamp())
    + make_interval(days => v_retention_days);
  return new;
end
$function$;

alter function private.apply_gts_document_retention_policy()
  owner to gts_rpc_owner;
revoke all on function private.apply_gts_document_retention_policy()
  from public, anon, authenticated, service_role;
grant execute on function private.apply_gts_document_retention_policy()
  to gts_rpc_owner;

create trigger enquiry_documents_set_retention_due_at
  before insert on public.enquiry_documents
  for each row execute function private.apply_gts_document_retention_policy();

alter table private.email_notification_outbox
  add column work_item_id uuid;

create function private.create_enquiry_work_item()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_work_item_id uuid;
  v_source_type text;
begin
  v_source_type := case when tg_table_name = 'contact_enquiries'
    then 'contact' else 'tender' end;

  if v_source_type = 'contact' then
    insert into public.enquiry_work_items (
      source_type, contact_enquiry_id, status, created_at, updated_at
    ) values ('contact', new.id, 'new', new.created_at, new.created_at)
    on conflict (contact_enquiry_id) do nothing
    returning id into v_work_item_id;
  else
    insert into public.enquiry_work_items (
      source_type, tender_enquiry_id, status, created_at, updated_at
    ) values ('tender', new.id, 'new', new.created_at, new.created_at)
    on conflict (tender_enquiry_id) do nothing
    returning id into v_work_item_id;
  end if;

  if v_work_item_id is not null then
    insert into public.enquiry_activity_events (
      work_item_id, event_type, metadata, created_at
    ) values (
      v_work_item_id,
      'received',
      jsonb_build_object('source_type', v_source_type),
      new.created_at
    );
  end if;

  return new;
end
$function$;

alter function private.create_enquiry_work_item() owner to gts_rpc_owner;
revoke all on function private.create_enquiry_work_item()
  from public, anon, authenticated, service_role;
grant execute on function private.create_enquiry_work_item() to gts_rpc_owner;

create trigger contact_enquiries_create_work_item
  after insert on public.contact_enquiries
  for each row execute function private.create_enquiry_work_item();
create trigger tender_enquiries_create_work_item
  after insert on public.tender_enquiries
  for each row execute function private.create_enquiry_work_item();

insert into public.enquiry_work_items (
  source_type, contact_enquiry_id, status, created_at, updated_at
)
select 'contact', e.id, 'new', e.created_at, e.created_at
from public.contact_enquiries as e
on conflict (contact_enquiry_id) do nothing;

insert into public.enquiry_work_items (
  source_type, tender_enquiry_id, status, created_at, updated_at
)
select 'tender', e.id, 'new', e.created_at, e.created_at
from public.tender_enquiries as e
on conflict (tender_enquiry_id) do nothing;

insert into public.enquiry_activity_events (
  work_item_id, event_type, metadata, created_at
)
select w.id, 'received', jsonb_build_object('source_type', w.source_type), w.created_at
from public.enquiry_work_items as w
where not exists (
  select 1 from public.enquiry_activity_events as a
  where a.work_item_id = w.id and a.event_type = 'received'
);

create function private.set_outbox_work_item()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_expected_work_item_id uuid;
begin
  if new.contact_enquiry_id is not null then
    select w.id into v_expected_work_item_id
    from public.enquiry_work_items as w
    where w.contact_enquiry_id = new.contact_enquiry_id;
  elsif new.tender_enquiry_id is not null then
    select w.id into v_expected_work_item_id
    from public.enquiry_work_items as w
    where w.tender_enquiry_id = new.tender_enquiry_id;
  end if;

  if v_expected_work_item_id is null then
    raise exception using errcode = '23503',
      message = 'notification outbox row has no enquiry work item';
  end if;

  if new.work_item_id is null then
    new.work_item_id := v_expected_work_item_id;
  elsif new.work_item_id is distinct from v_expected_work_item_id then
    raise exception using errcode = '23503',
      message = 'notification outbox work item does not match its enquiry';
  end if;

  return new;
end
$function$;

alter function private.set_outbox_work_item() owner to gts_rpc_owner;
revoke all on function private.set_outbox_work_item()
  from public, anon, authenticated, service_role;
grant execute on function private.set_outbox_work_item() to gts_rpc_owner;

create trigger email_outbox_set_work_item
  before insert or update of contact_enquiry_id, tender_enquiry_id, work_item_id
  on private.email_notification_outbox
  for each row execute function private.set_outbox_work_item();

update private.email_notification_outbox as o
set work_item_id = w.id
from public.enquiry_work_items as w
where o.work_item_id is null
  and (
    (o.contact_enquiry_id is not null and w.contact_enquiry_id = o.contact_enquiry_id)
    or
    (o.tender_enquiry_id is not null and w.tender_enquiry_id = o.tender_enquiry_id)
  );

alter table private.email_notification_outbox
  alter column work_item_id set not null;
alter table private.email_notification_outbox
  add constraint email_outbox_work_item_fk
  foreign key (work_item_id) references public.enquiry_work_items(id) on delete cascade;
create index email_outbox_work_item_idx
  on private.email_notification_outbox (work_item_id, created_at desc);

create function public.gts_is_admin_mfa()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog
as $function$
  select exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = auth.uid()
      and p.is_active
      and p.role = 'admin'
      and auth.jwt() ->> 'aal' = 'aal2'
  );
$function$;

create function public.gts_is_active_staff()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog
as $function$
  select exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = auth.uid()
      and p.is_active
      and p.role = 'staff'
  ) or public.gts_is_admin_mfa();
$function$;

create function public.gts_can_access_work_item(p_work_item_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog
as $function$
  select exists (
    select 1
    from public.enquiry_work_items as w
    join public.staff_profiles as p on p.user_id = auth.uid()
    where w.id = p_work_item_id
      and p.is_active
      and (
        (p.role = 'admin' and auth.jwt() ->> 'aal' = 'aal2')
        or
        (p.role = 'staff' and w.assigned_staff_id = p.user_id)
      )
  );
$function$;

create function public.manage_gts_staff_profile(
  p_user_id uuid,
  p_role text,
  p_is_active boolean
)
returns void
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_old_role text;
  v_old_active boolean;
  v_action text;
begin
  if auth.uid() is null or not public.gts_is_admin_mfa() then
    raise exception using errcode = '42501', message = 'admin MFA required';
  end if;
  if p_user_id is null then
    raise exception using errcode = '22023', message = 'invalid staff profile';
  end if;
  if p_user_id = auth.uid() then
    raise exception using errcode = '42501', message = 'admins cannot change their own role or access';
  end if;
  if p_role is null or p_role not in ('admin', 'staff') or p_is_active is null then
    raise exception using errcode = '22023', message = 'invalid staff profile';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gts:staff-profile:' || p_user_id::text, 0)
  );
  select p.role, p.is_active into v_old_role, v_old_active
  from public.staff_profiles as p
  where p.user_id = p_user_id
  for update;

  insert into public.staff_profiles (user_id, role, is_active, created_by)
  values (p_user_id, p_role, p_is_active, auth.uid())
  on conflict (user_id) do update
    set role = excluded.role,
        is_active = excluded.is_active,
        updated_at = clock_timestamp();

  v_action := case
    when v_old_role is null then 'staff_profile_created'
    when v_old_role <> p_role then 'staff_role_changed'
    when v_old_active is distinct from p_is_active and not p_is_active then 'staff_disabled'
    when v_old_active is distinct from p_is_active and p_is_active then 'staff_enabled'
    else 'staff_role_changed'
  end;

  insert into private.admin_audit_events (
    actor_user_id, action, target_type, target_id, metadata
  ) values (
    auth.uid(),
    v_action,
    'staff_profile',
    p_user_id,
    jsonb_build_object(
      'previous_role', v_old_role,
      'role', p_role,
      'previous_is_active', v_old_active,
      'is_active', p_is_active
    )
  );
end
$function$;

create function public.transition_gts_enquiry(
  p_work_item_id uuid,
  p_expected_version bigint,
  p_to_status text,
  p_reason text default null
)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_item public.enquiry_work_items%rowtype;
  v_allowed boolean := false;
  v_new_version bigint;
begin
  if auth.uid() is null or not public.gts_can_access_work_item(p_work_item_id) then
    raise exception using errcode = '42501', message = 'work item access denied';
  end if;
  if p_to_status is null then
    raise exception using errcode = '22023', message = 'status transition is not allowed';
  end if;

  select * into v_item
  from public.enquiry_work_items
  where id = p_work_item_id
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'work item not found';
  end if;
  if v_item.version is distinct from p_expected_version then
    raise exception using errcode = '40001', message = 'work item was updated by another user';
  end if;

  if v_item.source_type = 'contact' then
    v_allowed := (v_item.status, p_to_status) in (
      ('new', 'under_review'), ('new', 'closed'),
      ('under_review', 'in_progress'), ('under_review', 'awaiting_information'),
      ('under_review', 'closed'), ('in_progress', 'awaiting_information'),
      ('in_progress', 'quoted'), ('in_progress', 'won'), ('in_progress', 'lost'),
      ('in_progress', 'closed'), ('awaiting_information', 'under_review'),
      ('awaiting_information', 'in_progress'), ('awaiting_information', 'closed'),
      ('quoted', 'in_progress'), ('quoted', 'won'), ('quoted', 'lost'),
      ('quoted', 'closed')
    );
  else
    v_allowed := (v_item.status, p_to_status) in (
      ('new', 'qualification'), ('new', 'withdrawn'), ('new', 'closed'),
      ('qualification', 'bid_decision'), ('qualification', 'withdrawn'),
      ('qualification', 'closed'), ('bid_decision', 'preparing'),
      ('bid_decision', 'not_awarded'), ('bid_decision', 'withdrawn'),
      ('preparing', 'submitted'), ('preparing', 'awaiting_clarification'),
      ('preparing', 'withdrawn'), ('preparing', 'closed'),
      ('submitted', 'awaiting_clarification'), ('submitted', 'awarded'),
      ('submitted', 'not_awarded'), ('submitted', 'withdrawn'),
      ('awaiting_clarification', 'submitted'),
      ('awaiting_clarification', 'awarded'),
      ('awaiting_clarification', 'not_awarded'),
      ('awaiting_clarification', 'withdrawn'),
      ('awarded', 'closed'), ('not_awarded', 'closed'), ('withdrawn', 'closed')
    );
  end if;

  if not v_allowed then
    if not public.gts_is_admin_mfa()
      or p_to_status <> (case
        when v_item.source_type = 'contact' then 'under_review'
        else 'qualification'
      end)
      or v_item.status not in ('closed', 'won', 'lost', 'awarded', 'not_awarded', 'withdrawn')
      or nullif(btrim(p_reason), '') is null
      or char_length(p_reason) > 1000 then
      raise exception using errcode = '22023', message = 'status transition is not allowed';
    end if;
  end if;

  update public.enquiry_work_items
  set status = p_to_status,
      updated_at = clock_timestamp(),
      version = version + 1
  where id = p_work_item_id
  returning version into v_new_version;

  insert into public.enquiry_activity_events (
    work_item_id, actor_user_id, event_type, from_status, to_status, metadata
  ) values (
    p_work_item_id, auth.uid(), 'status_changed', v_item.status, p_to_status,
    jsonb_build_object('reason', nullif(btrim(p_reason), ''))
  );

  return v_new_version;
end
$function$;

create function public.assign_gts_enquiry(
  p_work_item_id uuid,
  p_expected_version bigint,
  p_staff_user_id uuid
)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_item public.enquiry_work_items%rowtype;
  v_role text;
  v_active boolean;
  v_new_version bigint;
begin
  if auth.uid() is null or not public.gts_is_admin_mfa() then
    raise exception using errcode = '42501', message = 'admin MFA required';
  end if;
  select p.role, p.is_active into v_role, v_active
  from public.staff_profiles as p
  where p.user_id = p_staff_user_id;
  if v_role is distinct from 'staff' or v_active is distinct from true then
    raise exception using errcode = '22023', message = 'assignee must be active staff';
  end if;

  select * into v_item
  from public.enquiry_work_items
  where id = p_work_item_id
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'work item not found';
  end if;
  if v_item.version is distinct from p_expected_version then
    raise exception using errcode = '40001', message = 'work item was updated by another user';
  end if;

  update public.enquiry_work_items
  set assigned_staff_id = p_staff_user_id,
      updated_at = clock_timestamp(),
      version = version + 1
  where id = p_work_item_id
  returning version into v_new_version;

  insert into public.enquiry_activity_events (
    work_item_id, actor_user_id, event_type, metadata
  ) values (
    p_work_item_id, auth.uid(), 'assigned',
    jsonb_build_object(
      'previous_assigned_staff_id', v_item.assigned_staff_id,
      'assigned_staff_id', p_staff_user_id
    )
  );

  return v_new_version;
end
$function$;

create function public.set_gts_enquiry_priority(
  p_work_item_id uuid,
  p_expected_version bigint,
  p_priority smallint
)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_item public.enquiry_work_items%rowtype;
  v_new_version bigint;
begin
  if auth.uid() is null or not public.gts_is_admin_mfa() then
    raise exception using errcode = '42501', message = 'admin MFA required';
  end if;
  if p_priority is null or p_priority not between 1 and 4 then
    raise exception using errcode = '22023', message = 'invalid enquiry priority';
  end if;

  select * into v_item
  from public.enquiry_work_items
  where id = p_work_item_id
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'work item not found';
  end if;
  if v_item.version is distinct from p_expected_version then
    raise exception using errcode = '40001', message = 'work item was updated by another user';
  end if;

  update public.enquiry_work_items
  set priority = p_priority,
      updated_at = clock_timestamp(),
      version = version + 1
  where id = p_work_item_id
  returning version into v_new_version;

  insert into public.enquiry_activity_events (
    work_item_id, actor_user_id, event_type, metadata
  ) values (
    p_work_item_id, auth.uid(), 'priority_changed',
    jsonb_build_object('previous_priority', v_item.priority, 'priority', p_priority)
  );
  return v_new_version;
end
$function$;

create function public.add_gts_enquiry_note(
  p_work_item_id uuid,
  p_body text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_note_id uuid;
begin
  if auth.uid() is null or not public.gts_can_access_work_item(p_work_item_id) then
    raise exception using errcode = '42501', message = 'work item access denied';
  end if;
  if p_body is null or char_length(btrim(p_body)) not between 1 and 10000 then
    raise exception using errcode = '22023', message = 'invalid note';
  end if;

  insert into public.enquiry_notes (work_item_id, author_user_id, body)
  values (p_work_item_id, auth.uid(), btrim(p_body))
  returning id into v_note_id;

  insert into public.enquiry_activity_events (
    work_item_id, actor_user_id, event_type, metadata
  ) values (
    p_work_item_id, auth.uid(), 'note_added',
    jsonb_build_object('note_id', v_note_id)
  );
  return v_note_id;
end
$function$;

create function public.create_gts_follow_up(
  p_work_item_id uuid,
  p_assigned_staff_id uuid,
  p_title text,
  p_description text,
  p_due_at timestamptz,
  p_remind_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_task_id uuid;
  v_role text;
  v_active boolean;
begin
  if auth.uid() is null or not public.gts_can_access_work_item(p_work_item_id) then
    raise exception using errcode = '42501', message = 'work item access denied';
  end if;
  if p_title is null
    or char_length(btrim(p_title)) not between 1 and 200
    or (p_description is not null and char_length(p_description) > 2000)
    or p_due_at is null
    or (p_remind_at is not null and p_remind_at > p_due_at) then
    raise exception using errcode = '22023', message = 'invalid follow-up task';
  end if;
  if public.gts_is_admin_mfa() then
    select p.role, p.is_active into v_role, v_active
    from public.staff_profiles as p
    where p.user_id = p_assigned_staff_id;
    if v_role is distinct from 'staff' or v_active is distinct from true then
      raise exception using errcode = '22023', message = 'assignee must be active staff';
    end if;
    if not exists (
      select 1
      from public.enquiry_work_items as w
      where w.id = p_work_item_id
        and w.assigned_staff_id = p_assigned_staff_id
    ) then
      raise exception using errcode = '42501',
        message = 'follow-up assignee must own the work item';
    end if;
  elsif p_assigned_staff_id is distinct from auth.uid() then
    raise exception using errcode = '42501', message = 'staff can assign follow-ups only to themselves';
  end if;

  insert into public.follow_up_tasks (
    work_item_id, assigned_staff_id, created_by_user_id,
    title, description, due_at, remind_at
  ) values (
    p_work_item_id, p_assigned_staff_id, auth.uid(),
    btrim(p_title), nullif(btrim(p_description), ''), p_due_at, p_remind_at
  ) returning id into v_task_id;

  insert into public.enquiry_activity_events (
    work_item_id, actor_user_id, event_type, metadata
  ) values (
    p_work_item_id, auth.uid(), 'follow_up_created',
    jsonb_build_object('task_id', v_task_id, 'due_at', p_due_at)
  );
  return v_task_id;
end
$function$;

create function public.complete_gts_follow_up(
  p_task_id uuid,
  p_expected_version bigint
)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_task public.follow_up_tasks%rowtype;
  v_new_version bigint;
begin
  select t.* into v_task
  from public.follow_up_tasks as t
  where t.id = p_task_id
  for update;
  if not found or not public.gts_can_access_work_item(v_task.work_item_id) then
    raise exception using errcode = '42501', message = 'follow-up access denied';
  end if;
  if not public.gts_is_admin_mfa()
    and v_task.assigned_staff_id <> auth.uid() then
    raise exception using errcode = '42501', message = 'follow-up is assigned to another staff member';
  end if;
  if v_task.version is distinct from p_expected_version then
    raise exception using errcode = '40001', message = 'follow-up was updated by another user';
  end if;
  if v_task.status <> 'pending' then
    raise exception using errcode = '22023', message = 'follow-up is not pending';
  end if;

  update public.follow_up_tasks
  set status = 'completed',
      completed_at = clock_timestamp(),
      updated_at = clock_timestamp(),
      version = version + 1
  where id = p_task_id
  returning version into v_new_version;

  insert into public.enquiry_activity_events (
    work_item_id, actor_user_id, event_type, metadata
  ) values (
    v_task.work_item_id, auth.uid(), 'follow_up_completed',
    jsonb_build_object('task_id', p_task_id)
  );
  return v_new_version;
end
$function$;

create function public.record_gts_email_delivery_event(
  p_outbox_id uuid,
  p_provider_event_id text,
  p_event_type text,
  p_occurred_at timestamptz,
  p_event_data jsonb default '{}'::jsonb
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog
as $function$
begin
  if p_outbox_id is null
    or p_provider_event_id is null
    or char_length(p_provider_event_id) not between 1 and 200
    or p_event_type is null
    or p_event_type not in (
      'accepted', 'delivered', 'delivery_delayed', 'bounced', 'complained', 'failed'
    )
    or p_occurred_at is null
    or p_event_data is null
    or jsonb_typeof(p_event_data) <> 'object'
    or octet_length(p_event_data::text) > 4096
    or p_event_data - 'reason_code' <> '{}'::jsonb
    or (
      p_event_data ? 'reason_code'
      and (
        jsonb_typeof(p_event_data -> 'reason_code') <> 'string'
        or coalesce(p_event_data ->> 'reason_code', '') !~ '^[A-Z0-9_]{1,100}$'
      )
    ) then
    raise exception using errcode = '22023', message = 'invalid delivery event';
  end if;

  insert into private.email_delivery_events (
    outbox_id, provider, provider_event_id, event_type, occurred_at, event_data
  ) values (
    p_outbox_id, 'resend', p_provider_event_id, p_event_type, p_occurred_at, p_event_data
  ) on conflict (provider, provider_event_id) do nothing;
  return found;
end
$function$;

create function public.claim_expired_gts_documents(p_batch_size integer default 20)
returns table (
  document_id uuid,
  bucket_id text,
  object_path text,
  lease_token uuid
)
language sql
security definer
set search_path = pg_catalog
as $function$
  with candidates as (
    select d.id
    from public.enquiry_documents as d
    where d.storage_deleted_at is null
      and d.retention_due_at <= clock_timestamp()
      and d.next_delete_attempt_at <= clock_timestamp()
      and (d.delete_lease_expires_at is null
        or d.delete_lease_expires_at <= clock_timestamp())
    order by d.retention_due_at, d.created_at
    limit least(greatest(coalesce(p_batch_size, 20), 1), 50)
    for update skip locked
  ),
  claimed as (
    update public.enquiry_documents as d
    set delete_lease_token = gen_random_uuid(),
        delete_lease_expires_at = clock_timestamp() + interval '5 minutes',
        delete_attempts = d.delete_attempts + 1
    from candidates as c
    where d.id = c.id
    returning d.id, d.bucket_id, d.object_path, d.delete_lease_token
  )
  select c.id, c.bucket_id, c.object_path, c.delete_lease_token
  from claimed as c;
$function$;

create function public.complete_gts_document_deletion(
  p_document_id uuid,
  p_lease_token uuid,
  p_deleted boolean,
  p_error_code text default null
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_rows integer;
begin
  if p_deleted is null
    or (not p_deleted and p_error_code is null)
    or (p_error_code is not null and p_error_code !~ '^[A-Z0-9_]{1,100}$') then
    raise exception using errcode = '22023', message = 'invalid document deletion result';
  end if;

  update public.enquiry_documents as d
  set storage_deleted_at = case when p_deleted then clock_timestamp() else null end,
      delete_lease_token = null,
      delete_lease_expires_at = null,
      next_delete_attempt_at = case
        when p_deleted then d.next_delete_attempt_at
        else clock_timestamp() + interval '15 minutes'
      end,
      last_delete_error_code = case when p_deleted then null else p_error_code end
  where d.id = p_document_id
    and d.storage_deleted_at is null
    and d.delete_lease_token = p_lease_token;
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
  delete from public.enquiry_notes as n
    using private.platform_retention_policies as p
    where p.data_class = 'notes'
      and n.created_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from public.follow_up_tasks as t
    using private.platform_retention_policies as p
    where p.data_class = 'follow_up_tasks'
      and t.created_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from public.enquiry_activity_events as a
    using private.platform_retention_policies as p
    where p.data_class = 'activity_events'
      and a.created_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from private.email_delivery_events as e
    using private.platform_retention_policies as p
    where p.data_class = 'email_delivery_events'
      and e.received_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from private.admin_audit_events as a
    using private.platform_retention_policies as p
    where p.data_class = 'admin_audit_events'
      and a.created_at < clock_timestamp() - make_interval(days => p.retention_days);

  delete from public.enquiry_documents as d
    using private.platform_retention_policies as p
    where p.data_class = 'documents'
      and d.storage_deleted_at is not null
      and d.retention_due_at <= clock_timestamp();

  delete from public.contact_enquiries as e
    using private.retention_policies as p
    where p.workflow = 'contact'
      and e.created_at < clock_timestamp() - make_interval(days => p.retention_days)
      and not exists (
        select 1
        from public.enquiry_work_items as w
        where w.contact_enquiry_id = e.id
          and (
            exists (
              select 1 from public.enquiry_notes as n
              where n.work_item_id = w.id
            )
            or exists (
              select 1 from public.follow_up_tasks as t
              where t.work_item_id = w.id
            )
            or exists (
              select 1 from public.enquiry_activity_events as a
              where a.work_item_id = w.id
            )
            or exists (
              select 1 from public.enquiry_documents as d
              where d.work_item_id = w.id
            )
          )
      )
      and not exists (
        select 1
        from private.email_notification_outbox as o
        join private.email_delivery_events as d on d.outbox_id = o.id
        where o.contact_enquiry_id = e.id
      )
      and not exists (
        select 1
        from private.email_notification_outbox as o
        where o.contact_enquiry_id = e.id
          and o.status in ('pending', 'processing')
      );

  delete from public.tender_enquiries as e
    using private.retention_policies as p
    where p.workflow = 'tender'
      and e.created_at < clock_timestamp() - make_interval(days => p.retention_days)
      and not exists (
        select 1
        from public.enquiry_work_items as w
        where w.tender_enquiry_id = e.id
          and (
            exists (
              select 1 from public.enquiry_notes as n
              where n.work_item_id = w.id
            )
            or exists (
              select 1 from public.follow_up_tasks as t
              where t.work_item_id = w.id
            )
            or exists (
              select 1 from public.enquiry_activity_events as a
              where a.work_item_id = w.id
            )
            or exists (
              select 1 from public.enquiry_documents as d
              where d.work_item_id = w.id
            )
          )
      )
      and not exists (
        select 1
        from private.email_notification_outbox as o
        join private.email_delivery_events as d on d.outbox_id = o.id
        where o.tender_enquiry_id = e.id
      )
      and not exists (
        select 1
        from private.email_notification_outbox as o
        where o.tender_enquiry_id = e.id
          and o.status in ('pending', 'processing')
      );

  delete from private.rate_limit_windows
    where expires_at <= clock_timestamp();
end
$function$;

create policy staff_profiles_self_read
  on public.staff_profiles for select to authenticated
  using (user_id = auth.uid() and is_active);
create policy staff_profiles_admin_read
  on public.staff_profiles for select to authenticated
  using (public.gts_is_admin_mfa());
create policy enquiry_work_items_assigned_read
  on public.enquiry_work_items for select to authenticated
  using (public.gts_can_access_work_item(id));
create policy enquiry_notes_assigned_read
  on public.enquiry_notes for select to authenticated
  using (public.gts_can_access_work_item(work_item_id));
create policy follow_up_tasks_assigned_read
  on public.follow_up_tasks for select to authenticated
  using (public.gts_can_access_work_item(work_item_id));
create policy enquiry_activity_assigned_read
  on public.enquiry_activity_events for select to authenticated
  using (public.gts_can_access_work_item(work_item_id));
create policy enquiry_documents_assigned_read
  on public.enquiry_documents for select to authenticated
  using (public.gts_can_access_work_item(work_item_id));
create policy gts_staff_read_clean_storage_objects
  on storage.objects for select to authenticated
  using (
    bucket_id = 'gts-private'
    and exists (
      select 1
      from public.enquiry_documents as d
      where d.bucket_id = storage.objects.bucket_id
        and d.object_path = storage.objects.name
        and d.scan_status = 'clean'
        and public.gts_can_access_work_item(d.work_item_id)
    )
  );

create policy contact_enquiries_staff_read
  on public.contact_enquiries for select to authenticated
  using (exists (
    select 1 from public.enquiry_work_items as w
    where w.contact_enquiry_id = contact_enquiries.id
      and public.gts_can_access_work_item(w.id)
  ));
create policy tender_enquiries_staff_read
  on public.tender_enquiries for select to authenticated
  using (exists (
    select 1 from public.enquiry_work_items as w
    where w.tender_enquiry_id = tender_enquiries.id
      and public.gts_can_access_work_item(w.id)
  ));

grant select on table public.contact_enquiries, public.tender_enquiries
  to gts_rpc_owner;

alter function public.gts_is_admin_mfa() owner to gts_rpc_owner;
alter function public.gts_is_active_staff() owner to gts_rpc_owner;
alter function public.gts_can_access_work_item(uuid) owner to gts_rpc_owner;
alter function public.manage_gts_staff_profile(uuid, text, boolean)
  owner to gts_rpc_owner;
alter function public.transition_gts_enquiry(uuid, bigint, text, text)
  owner to gts_rpc_owner;
alter function public.assign_gts_enquiry(uuid, bigint, uuid)
  owner to gts_rpc_owner;
alter function public.set_gts_enquiry_priority(uuid, bigint, smallint)
  owner to gts_rpc_owner;
alter function public.add_gts_enquiry_note(uuid, text) owner to gts_rpc_owner;
alter function public.create_gts_follow_up(uuid, uuid, text, text, timestamptz, timestamptz)
  owner to gts_rpc_owner;
alter function public.complete_gts_follow_up(uuid, bigint) owner to gts_rpc_owner;
alter function public.record_gts_email_delivery_event(uuid, text, text, timestamptz, jsonb)
  owner to gts_rpc_owner;
alter function public.claim_expired_gts_documents(integer) owner to gts_rpc_owner;
alter function public.complete_gts_document_deletion(uuid, uuid, boolean, text)
  owner to gts_rpc_owner;
alter function private.purge_expired_enquiries() owner to gts_rpc_owner;

revoke create on schema public, private from gts_rpc_owner;

revoke all on function public.gts_is_admin_mfa(),
  public.gts_is_active_staff(),
  public.gts_can_access_work_item(uuid),
  public.manage_gts_staff_profile(uuid, text, boolean),
  public.transition_gts_enquiry(uuid, bigint, text, text),
  public.assign_gts_enquiry(uuid, bigint, uuid),
  public.set_gts_enquiry_priority(uuid, bigint, smallint),
  public.add_gts_enquiry_note(uuid, text),
  public.create_gts_follow_up(uuid, uuid, text, text, timestamptz, timestamptz),
  public.complete_gts_follow_up(uuid, bigint),
  public.record_gts_email_delivery_event(uuid, text, text, timestamptz, jsonb),
  public.claim_expired_gts_documents(integer),
  public.complete_gts_document_deletion(uuid, uuid, boolean, text)
  from public, anon, authenticated, service_role;
revoke all on function private.purge_expired_enquiries()
  from public, anon, authenticated, service_role;

grant execute on function public.gts_is_admin_mfa(),
  public.gts_is_active_staff(),
  public.gts_can_access_work_item(uuid),
  public.manage_gts_staff_profile(uuid, text, boolean),
  public.transition_gts_enquiry(uuid, bigint, text, text),
  public.assign_gts_enquiry(uuid, bigint, uuid),
  public.set_gts_enquiry_priority(uuid, bigint, smallint),
  public.add_gts_enquiry_note(uuid, text),
  public.create_gts_follow_up(uuid, uuid, text, text, timestamptz, timestamptz),
  public.complete_gts_follow_up(uuid, bigint)
  to authenticated;
grant execute on function public.record_gts_email_delivery_event(uuid, text, text, timestamptz, jsonb),
  public.claim_expired_gts_documents(integer),
  public.complete_gts_document_deletion(uuid, uuid, boolean, text)
  to service_role;
grant execute on function private.purge_expired_enquiries() to gts_rpc_owner;

alter default privileges for role postgres in schema public
  revoke execute on functions from public, anon, authenticated, service_role;
