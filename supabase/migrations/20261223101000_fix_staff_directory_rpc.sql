drop function public.list_gts_staff_directory();

create function public.list_gts_staff_directory()
returns table (
  user_id uuid,
  email text,
  display_name text,
  role text,
  is_active boolean
)
language plpgsql
security definer
set search_path = pg_catalog
as $function$
begin
  if auth.uid() is null or not public.gts_is_admin_mfa() then
    raise exception using errcode = '42501', message = 'admin MFA required';
  end if;

  return query
  select
    p.user_id,
    u.email::text,
    coalesce(
      nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''),
      nullif(btrim(u.raw_user_meta_data ->> 'name'), ''),
      nullif(split_part(coalesce(u.email, ''), '@', 1), '')
    ) as display_name,
    p.role,
    p.is_active
  from public.staff_profiles as p
  join auth.users as u on u.id = p.user_id
  order by coalesce(u.email, p.user_id::text);
end
$function$;

revoke all on function public.list_gts_staff_directory() from public, anon, authenticated, service_role;
grant execute on function public.list_gts_staff_directory() to authenticated;
