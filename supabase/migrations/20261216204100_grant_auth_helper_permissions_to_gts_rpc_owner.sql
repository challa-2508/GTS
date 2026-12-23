grant usage on schema auth to gts_rpc_owner;

grant execute on function auth.uid() to gts_rpc_owner;

grant execute on function auth.jwt() to gts_rpc_owner;
