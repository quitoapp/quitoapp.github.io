-- Atualização 7: avisos no celular (Web Push)
-- * cada aparelho que ativa os avisos fica guardado na conta
-- * cada aviso novo chama a função "push" do Supabase, que manda para os aparelhos da pessoa
-- * as chaves de envio (VAPID) são criadas pela própria função e ficam só no banco

create extension if not exists pg_net;

create table if not exists public.push_subs (
  endpoint text primary key,
  user_id uuid not null,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_subs_user_idx on public.push_subs(user_id);
alter table public.push_subs enable row level security;
revoke all on public.push_subs from anon, authenticated;

create table if not exists public.push_keys (
  id int primary key default 1 check (id = 1),
  keys jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.push_keys enable row level security;
revoke all on public.push_keys from anon, authenticated;

alter table public.notifications add column if not exists pushed_at timestamptz;

-- App: guardar / apagar o aparelho
create or replace function public.save_push_sub(p_sub jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare e text := p_sub->>'endpoint';
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  if e is null or e !~ '^https://' or length(e) > 1000
     or coalesce(p_sub#>>'{keys,p256dh}','') = '' or coalesce(p_sub#>>'{keys,auth}','') = '' then
    raise exception 'Aparelho inválido.';
  end if;
  if (select count(*) from push_subs where user_id = auth.uid()) >= 10 then
    delete from push_subs where endpoint = (select endpoint from push_subs where user_id = auth.uid() order by created_at limit 1);
  end if;
  insert into push_subs(endpoint, user_id, p256dh, auth) values (e, auth.uid(), left(p_sub#>>'{keys,p256dh}',200), left(p_sub#>>'{keys,auth}',100))
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
end $$;

create or replace function public.delete_push_sub(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from push_subs where endpoint = p_endpoint and user_id = auth.uid();
$$;

-- Função push (usa a chave de serviço): chaves, aviso a enviar e limpeza
create or replace function public.push_get_keys() returns jsonb
language sql stable security definer set search_path = public as $$ select keys from push_keys where id = 1 $$;

create or replace function public.push_set_keys(p_keys jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  insert into push_keys(id, keys) values (1, p_keys) on conflict (id) do nothing;
  return (select keys from push_keys where id = 1);
end $$;

-- Marca o aviso como enviado (só uma vez) e devolve o texto e os aparelhos
create or replace function public.push_claim(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n notifications;
begin
  update notifications set pushed_at = now() where id = p_id and pushed_at is null and at > now() - interval '1 hour' returning * into n;
  if not found then return null; end if;
  return jsonb_build_object('trip', n.trip_id, 'data', n.data,
    'subs', coalesce((select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'keys', jsonb_build_object('p256dh', s.p256dh, 'auth', s.auth)))
                      from push_subs s where s.user_id = n.user_id), '[]'::jsonb));
end $$;

create or replace function public.push_drop(p_endpoint text) returns void
language sql security definer set search_path = public as $$ delete from push_subs where endpoint = p_endpoint $$;

-- Cada aviso novo chama a função push (se falhar, a despesa é salva do mesmo jeito)
create or replace function public.notify_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from push_subs where user_id = new.user_id) then
    begin
      perform net.http_post(url := 'https://czfshejljktbhfxifnfy.supabase.co/functions/v1/push',
                            body := jsonb_build_object('id', new.id),
                            headers := '{"Content-Type":"application/json"}'::jsonb);
    exception when others then null;
    end;
  end if;
  return new;
end $$;
drop trigger if exists notifications_push on public.notifications;
create trigger notifications_push after insert on public.notifications for each row execute function public.notify_push();

revoke execute on function public.save_push_sub(jsonb), public.delete_push_sub(text), public.push_get_keys(), public.push_set_keys(jsonb),
  public.push_claim(bigint), public.push_drop(text), public.notify_push() from public, anon, authenticated;
grant execute on function public.save_push_sub(jsonb), public.delete_push_sub(text) to authenticated;
grant execute on function public.push_get_keys(), public.push_set_keys(jsonb), public.push_claim(bigint), public.push_drop(text) to service_role;
