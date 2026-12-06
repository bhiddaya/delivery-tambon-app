-- The web-application notice sent its webhook secret as a literal in the body, and that value leaked
-- in a public repo file. Send the Vault secret notify_secret in header x-notify-secret instead
-- (same pattern as notify_new_order); the n8n router checks it with rpc get_notify_secret.
create or replace function public.notify_web_application_insert()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare v_secret text;
begin
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret' limit 1;
  if v_secret is null then
    raise warning 'notify_web_application_insert: notify_secret missing';
    return new;
  end if;
  perform net.http_post(
    url := 'https://srv2091778.hstgr.cloud/webhook/web-application-new',
    body := jsonb_build_object('id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret)
  );
  return new;
exception when others then
  raise warning 'notify_web_application_insert: %', sqlerrm;
  return new;
end;
$function$;
