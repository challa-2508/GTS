do $migration_guard$
declare
  v_owner_oid oid;
  v_postgres_oid oid;
begin
  if pg_catalog.to_regclass('public.staff_profiles') is null
    or pg_catalog.to_regclass('private.admin_audit_events') is null then
    raise exception using errcode = '55000',
      message = 'initial Admin bootstrap prerequisites are missing; apply the staff workflow migration first';
  end if;

  select r.oid
    into v_owner_oid
  from pg_catalog.pg_roles as r
  where r.rolname = 'gts_rpc_owner'
    and not r.rolcanlogin
    and not r.rolsuper
    and r.rolbypassrls;

  select r.oid
    into v_postgres_oid
  from pg_catalog.pg_roles as r
  where r.rolname = 'postgres';

  if v_owner_oid is null
    or v_postgres_oid is null
    or not exists (
      select 1
      from pg_catalog.pg_auth_members as m
      where m.roleid = v_owner_oid
        and m.member = v_postgres_oid
    )
    or not pg_catalog.has_schema_privilege(
      'gts_rpc_owner', 'private', 'USAGE'
    )
    or not pg_catalog.has_table_privilege(
      'gts_rpc_owner', 'public.staff_profiles', 'SELECT'
    )
    or not pg_catalog.has_table_privilege(
      'gts_rpc_owner', 'public.staff_profiles', 'INSERT'
    )
    or not pg_catalog.has_table_privilege(
      'gts_rpc_owner', 'private.admin_audit_events', 'INSERT'
    ) then
    raise exception using errcode = '55000',
      message = 'gts_rpc_owner bootstrap privileges are missing or unsafe; inspect role grants manually';
  end if;

  if pg_catalog.to_regprocedure(
    'private.bootstrap_initial_gts_admin(uuid)'
  ) is not null then
    raise exception using errcode = '55000',
      message = 'initial Admin bootstrap function already exists; inspect migration history';
  end if;
end
$migration_guard$;

grant create on schema private to gts_rpc_owner;

create function private.bootstrap_initial_gts_admin(p_user_id uuid)
returns void
language plpgsql
security invoker
set search_path = pg_catalog
as $function$
begin
  if current_user <> 'gts_rpc_owner' then
    raise exception using errcode = '42501',
      message = 'assume gts_rpc_owner before bootstrapping the initial Admin';
  end if;

  if p_user_id is null then
    raise exception using errcode = '22023',
      message = 'Auth user ID is required';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('gts:initial-admin-bootstrap', 0)
  );

  if exists (
    select 1
    from public.staff_profiles as p
    where p.role = 'admin'
  ) then
    raise exception using errcode = '55000',
      message = 'initial Admin bootstrap has already been completed';
  end if;

  if exists (
    select 1
    from public.staff_profiles as p
    where p.user_id = p_user_id
  ) then
    raise exception using errcode = '55000',
      message = 'Auth user already has a staff profile';
  end if;

  begin
    insert into public.staff_profiles (user_id, role, is_active)
    values (p_user_id, 'admin', true);
  exception
    when foreign_key_violation then
      raise exception using errcode = '22023',
        message = 'Auth user does not exist';
  end;

  insert into private.admin_audit_events (
    actor_user_id, action, target_type, target_id, metadata
  ) values (
    null,
    'staff_profile_created',
    'staff_profile',
    p_user_id,
    pg_catalog.jsonb_build_object(
      'bootstrap_source', 'initial_admin_bootstrap'
    )
  );
end
$function$;

alter function private.bootstrap_initial_gts_admin(uuid)
  owner to gts_rpc_owner;

revoke create on schema private from gts_rpc_owner;

revoke all on function private.bootstrap_initial_gts_admin(uuid)
  from public, anon, authenticated, service_role;
grant execute on function private.bootstrap_initial_gts_admin(uuid)
  to gts_rpc_owner;
