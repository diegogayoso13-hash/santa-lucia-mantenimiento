-- Avisos por mail, paso 3: el reloj.
-- pg_cron llama cada hora de 8 a 20 de Uruguay (11 a 23 UTC; Uruguay no tiene horario de verano) a la
-- Edge Function mant-avisos, con una clave interna en el encabezado x-avisos-clave.
-- La clave se genera acá adentro y vive solo en Vault (nombre mant_avisos_clave): no está en ningún archivo.
-- La función la comprueba con mant_avisos_clave_ok(), que solo puede llamar service_role.

create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'mant_avisos_clave',
                           'Clave del reloj para la Edge Function mant-avisos');

create or replace function public.mant_avisos_clave_ok(p_clave text)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce(p_clave, '') <> '' and exists (
    select 1 from vault.decrypted_secrets where name = 'mant_avisos_clave' and decrypted_secret = p_clave);
$$;
revoke all on function public.mant_avisos_clave_ok(text) from public, anon, authenticated;
grant execute on function public.mant_avisos_clave_ok(text) to service_role;

-- Lo que corre el reloj: lee la clave de Vault y llama a la función (pg_net, en segundo plano)
create or replace function mant_priv.avisos_disparar()
returns bigint
language plpgsql security definer
set search_path = ''
as $$
declare v_clave text;
begin
  select decrypted_secret into v_clave from vault.decrypted_secrets where name = 'mant_avisos_clave';
  if v_clave is null then raise exception 'Falta la clave mant_avisos_clave en Vault'; end if;
  return net.http_post(
    url := 'https://ncughlkgdgigwkggnxri.supabase.co/functions/v1/mant-avisos',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-avisos-clave', v_clave),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000);
end $$;
revoke all on function mant_priv.avisos_disparar() from public, anon, authenticated;

select cron.schedule('mant-avisos', '0 11-23 * * *', 'select mant_priv.avisos_disparar()');
