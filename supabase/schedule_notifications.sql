create extension if not exists pg_net with schema extensions;

select cron.schedule(
  'gts-enquiry-notification-dispatch',
  '* * * * *',
  $job$
    select net.http_post(
      url := (
        select decrypted_secret
          from vault.decrypted_secrets
          where name = 'gts_supabase_url'
      ) || '/functions/v1/dispatch-enquiry-notifications',
      headers := jsonb_build_object(
        'content-type', 'application/json',
        'x-internal-worker-secret', (
          select decrypted_secret
            from vault.decrypted_secrets
            where name = 'gts_worker_secret'
        )
      ),
      body := '{}'::jsonb
    );
  $job$
);
