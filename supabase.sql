-- Banco de dados do app de rateio de viagens
-- Cole tudo no Supabase em: SQL Editor > New query > Run

create extension if not exists pgcrypto;

create table if not exists public.trips (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  cur text not null default 'BRL' check (char_length(cur) = 3),
  start date,
  people jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.expenses (
  id uuid primary key,
  trip_id uuid not null references public.trips(id) on delete cascade,
  data jsonb not null check (pg_column_size(data) < 8000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists expenses_trip_idx on public.expenses(trip_id);

-- Ninguém lê as tabelas direto: só pelas funções abaixo, que exigem o código da viagem.
alter table public.trips enable row level security;
alter table public.expenses enable row level security;
revoke all on public.trips, public.expenses from anon, authenticated;

create or replace function public.touch(p_trip uuid) returns void
language sql security definer set search_path = public as $$
  update trips set updated_at = now() where id = p_trip;
$$;

create or replace function public.create_trip(p_name text, p_cur text, p_start date, p_people jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if jsonb_typeof(p_people) <> 'array' or jsonb_array_length(p_people) > 50 then raise exception 'pessoas inválidas'; end if;
  insert into trips(name, cur, start, people) values (left(p_name,80), upper(p_cur), p_start, p_people) returning id into v;
  return v;
end $$;

create or replace function public.get_trip(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t trips;
begin
  select * into t from trips where id = p_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', t.id, 'name', t.name, 'cur', t.cur, 'start', t.start, 'people', t.people, 'updated_at', t.updated_at,
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id) || e.data order by e.created_at)
                          from expenses e where e.trip_id = t.id), '[]'::jsonb));
end $$;

create or replace function public.list_trips(p_ids uuid[])
returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'name', name, 'cur', cur, 'start', start,
    'n', jsonb_array_length(people)) order by created_at desc), '[]'::json)
  from trips where id = any(p_ids[1:100]);
$$;

create or replace function public.update_trip(p_id uuid, p_name text, p_cur text)
returns void language sql security definer set search_path = public as $$
  update trips set name = left(coalesce(nullif(trim(p_name),''), name),80),
                   cur = upper(coalesce(p_cur, cur)), updated_at = now()
  where id = p_id;
$$;

create or replace function public.add_person(p_trip uuid, p_pid text, p_name text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update trips set people = people || jsonb_build_array(jsonb_build_object('id', left(p_pid,40), 'name', left(p_name,40))),
                   updated_at = now()
  where id = p_trip and jsonb_array_length(people) < 50;
end $$;

create or replace function public.rename_person(p_trip uuid, p_pid text, p_name text)
returns void language sql security definer set search_path = public as $$
  update trips set people = (
    select coalesce(jsonb_agg(case when p->>'id' = p_pid then jsonb_set(p, '{name}', to_jsonb(left(p_name,40))) else p end order by o), '[]'::jsonb)
    from jsonb_array_elements(people) with ordinality as a(p, o)), updated_at = now()
  where id = p_trip;
$$;

create or replace function public.remove_person(p_trip uuid, p_pid text)
returns void language sql security definer set search_path = public as $$
  update trips set people = (
    select coalesce(jsonb_agg(p order by o), '[]'::jsonb)
    from jsonb_array_elements(people) with ordinality as a(p, o) where p->>'id' <> p_pid), updated_at = now()
  where id = p_trip;
$$;

create or replace function public.delete_trip(p_id uuid)
returns void language sql security definer set search_path = public as $$
  delete from trips where id = p_id;
$$;

create or replace function public.save_expense(p_trip uuid, p_id uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from trips where id = p_trip) then raise exception 'viagem não encontrada'; end if;
  if (select count(*) from expenses where trip_id = p_trip) >= 2000 then raise exception 'limite de despesas'; end if;
  insert into expenses(id, trip_id, data) values (p_id, p_trip, p_data - 'id')
  on conflict (id) do update set data = excluded.data, updated_at = now() where expenses.trip_id = p_trip;
  perform touch(p_trip);
end $$;

create or replace function public.delete_expense(p_trip uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from expenses where id = p_id and trip_id = p_trip;
  perform touch(p_trip);
end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.create_trip(text,text,date,jsonb), public.get_trip(uuid), public.list_trips(uuid[]),
  public.update_trip(uuid,text,text), public.add_person(uuid,text,text), public.rename_person(uuid,text,text),
  public.remove_person(uuid,text), public.delete_trip(uuid), public.save_expense(uuid,uuid,jsonb),
  public.delete_expense(uuid,uuid) to anon, authenticated;
-- Atualização: viagens encerradas
alter table public.trips add column if not exists closed_at timestamptz;

create or replace function public.set_trip_closed(p_id uuid, p_closed boolean)
returns void language sql security definer set search_path = public as $$
  update trips set closed_at = case when p_closed then coalesce(closed_at, now()) else null end, updated_at = now()
  where id = p_id;
$$;

create or replace function public.get_trip(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t trips;
begin
  select * into t from trips where id = p_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', t.id, 'name', t.name, 'cur', t.cur, 'start', t.start, 'people', t.people, 'updated_at', t.updated_at,
    'closed_at', t.closed_at,
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id) || e.data order by e.created_at)
                          from expenses e where e.trip_id = t.id), '[]'::jsonb));
end $$;

create or replace function public.list_trips(p_ids uuid[])
returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'name', name, 'cur', cur, 'start', start,
    'n', jsonb_array_length(people), 'closed', closed_at is not null) order by created_at desc), '[]'::json)
  from trips where id = any(p_ids[1:100]);
$$;

create or replace function public.save_expense(p_trip uuid, p_id uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_closed timestamptz;
begin
  select closed_at into v_closed from trips where id = p_trip;
  if not found then raise exception 'viagem nao encontrada'; end if;
  if v_closed is not null and coalesce(p_data->>'kind','') <> 'pay' then raise exception 'Viagem encerrada. Reabra para lancar despesas.'; end if;
  if (select count(*) from expenses where trip_id = p_trip) >= 2000 then raise exception 'limite de despesas'; end if;
  insert into expenses(id, trip_id, data) values (p_id, p_trip, p_data - 'id')
  on conflict (id) do update set data = excluded.data, updated_at = now() where expenses.trip_id = p_trip;
  perform touch(p_trip);
end $$;

create or replace function public.delete_expense(p_trip uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from trips where id = p_trip and closed_at is not null)
     and exists (select 1 from expenses where id = p_id and trip_id = p_trip and coalesce(data->>'kind','') <> 'pay') then
    raise exception 'Viagem encerrada. Reabra para apagar despesas.';
  end if;
  delete from expenses where id = p_id and trip_id = p_trip;
  perform touch(p_trip);
end $$;

revoke execute on function public.set_trip_closed(uuid, boolean) from public;
grant execute on function public.set_trip_closed(uuid, boolean) to anon, authenticated;

-- Atualização 3: login (Supabase Auth) e membros por viagem
create table if not exists public.trip_members (
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null,
  joined_at timestamptz not null default now(),
  primary key (trip_id, user_id)
);
create index if not exists trip_members_user_idx on public.trip_members(user_id);
alter table public.trip_members enable row level security;
revoke all on public.trip_members from anon, authenticated;
alter table public.trips add column if not exists owner uuid;

create or replace function public.require_member(p_trip uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  if not exists (select 1 from trip_members where trip_id = p_trip and user_id = auth.uid()) then
    raise exception 'Você não participa desta viagem.';
  end if;
end $$;

create or replace function public.create_trip(p_name text, p_cur text, p_start date, p_people jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  if jsonb_typeof(p_people) <> 'array' or jsonb_array_length(p_people) > 50 then raise exception 'pessoas invalidas'; end if;
  insert into trips(name, cur, start, people, owner) values (left(p_name,80), upper(p_cur), p_start, p_people, auth.uid()) returning id into v;
  insert into trip_members(trip_id, user_id) values (v, auth.uid());
  return v;
end $$;

create or replace function public.join_trip(p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  if not exists (select 1 from trips where id = p_id) then return false; end if;
  insert into trip_members(trip_id, user_id) values (p_id, auth.uid()) on conflict do nothing;
  update trips set owner = auth.uid() where id = p_id and owner is null;
  return true;
end $$;

create or replace function public.leave_trip(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from trip_members where trip_id = p_id and user_id = auth.uid();
end $$;

create or replace function public.my_trips() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'cur', t.cur, 'start', t.start,
    'n', jsonb_array_length(t.people), 'closed', t.closed_at is not null) order by t.created_at desc), '[]'::json)
  from trips t join trip_members m on m.trip_id = t.id and m.user_id = auth.uid();
$$;

create or replace function public.get_trip(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t trips;
begin
  perform require_member(p_id);
  select * into t from trips where id = p_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', t.id, 'name', t.name, 'cur', t.cur, 'start', t.start, 'people', t.people, 'updated_at', t.updated_at,
    'closed_at', t.closed_at, 'is_owner', t.owner = auth.uid(),
    'members', (select count(*) from trip_members where trip_id = t.id),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id) || e.data order by e.created_at)
                          from expenses e where e.trip_id = t.id), '[]'::jsonb));
end $$;

create or replace function public.update_trip(p_id uuid, p_name text, p_cur text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_id);
  update trips set name = left(coalesce(nullif(trim(p_name),''), name),80),
                   cur = upper(coalesce(p_cur, cur)), updated_at = now()
  where id = p_id;
end $$;

create or replace function public.add_person(p_trip uuid, p_pid text, p_name text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_trip);
  update trips set people = people || jsonb_build_array(jsonb_build_object('id', left(p_pid,40), 'name', left(p_name,40))),
                   updated_at = now()
  where id = p_trip and jsonb_array_length(people) < 50;
end $$;

create or replace function public.rename_person(p_trip uuid, p_pid text, p_name text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_trip);
  update trips set people = (
    select coalesce(jsonb_agg(case when p->>'id' = p_pid then jsonb_set(p, '{name}', to_jsonb(left(p_name,40))) else p end order by o), '[]'::jsonb)
    from jsonb_array_elements(people) with ordinality as a(p, o)), updated_at = now()
  where id = p_trip;
end $$;

create or replace function public.remove_person(p_trip uuid, p_pid text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_trip);
  update trips set people = (
    select coalesce(jsonb_agg(p order by o), '[]'::jsonb)
    from jsonb_array_elements(people) with ordinality as a(p, o) where p->>'id' <> p_pid), updated_at = now()
  where id = p_trip;
end $$;

create or replace function public.delete_trip(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_id);
  if exists (select 1 from trips where id = p_id and owner is not null and owner <> auth.uid()) then
    raise exception 'Só quem criou a viagem pode apagá-la.';
  end if;
  delete from trips where id = p_id;
end $$;

create or replace function public.set_trip_closed(p_id uuid, p_closed boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_id);
  update trips set closed_at = case when p_closed then coalesce(closed_at, now()) else null end, updated_at = now()
  where id = p_id;
end $$;

create or replace function public.save_expense(p_trip uuid, p_id uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_closed timestamptz;
begin
  perform require_member(p_trip);
  select closed_at into v_closed from trips where id = p_trip;
  if not found then raise exception 'viagem nao encontrada'; end if;
  if v_closed is not null and coalesce(p_data->>'kind','') <> 'pay' then raise exception 'Viagem encerrada. Reabra para lancar despesas.'; end if;
  if (select count(*) from expenses where trip_id = p_trip) >= 2000 then raise exception 'limite de despesas'; end if;
  insert into expenses(id, trip_id, data) values (p_id, p_trip, p_data - 'id')
  on conflict (id) do update set data = excluded.data, updated_at = now() where expenses.trip_id = p_trip;
  perform touch(p_trip);
end $$;

create or replace function public.delete_expense(p_trip uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_trip);
  if exists (select 1 from trips where id = p_trip and closed_at is not null)
     and exists (select 1 from expenses where id = p_id and trip_id = p_trip and coalesce(data->>'kind','') <> 'pay') then
    raise exception 'Viagem encerrada. Reabra para apagar despesas.';
  end if;
  delete from expenses where id = p_id and trip_id = p_trip;
  perform touch(p_trip);
end $$;

drop function if exists public.list_trips(uuid[]);

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.create_trip(text,text,date,jsonb), public.get_trip(uuid), public.my_trips(),
  public.join_trip(uuid), public.leave_trip(uuid),
  public.update_trip(uuid,text,text), public.add_person(uuid,text,text), public.rename_person(uuid,text,text),
  public.remove_person(uuid,text), public.delete_trip(uuid), public.save_expense(uuid,uuid,jsonb),
  public.delete_expense(uuid,uuid), public.set_trip_closed(uuid,boolean) to authenticated;

-- Atualização 4: segurança
-- * link de convite separado do código da viagem, que dá para trocar
-- * quem criou a viagem pode remover membros
-- * cada despesa guarda quem lançou; só essa pessoa ou quem criou a viagem altera ou apaga
-- * histórico do que cada membro fez na viagem
-- * o banco confere os dados de cada despesa antes de gravar
-- * contas antigas com e-mail falso (nome@quito.app) passam para nome@quito.invalid,
--   um domínio que não existe, para nenhum e-mail de troca de senha sair para fora

-- Convite e autoria
alter table public.trips add column if not exists invite_code text;
update public.trips set invite_code = replace(gen_random_uuid()::text, '-', '') where invite_code is null;
alter table public.trips alter column invite_code set default replace(gen_random_uuid()::text, '-', '');
alter table public.trips alter column invite_code set not null;
create unique index if not exists trips_invite_idx on public.trips(invite_code);

alter table public.expenses add column if not exists created_by uuid;
alter table public.expenses add column if not exists updated_by uuid;

-- Viagens antigas sem dono: o dono passa a ser o membro mais antigo
update public.trips t set owner = (select m.user_id from public.trip_members m where m.trip_id = t.id order by m.joined_at limit 1)
where t.owner is null and exists (select 1 from public.trip_members m where m.trip_id = t.id);

-- Histórico
create table if not exists public.trip_log (
  id bigint generated always as identity primary key,
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid,
  action text not null,
  detail text,
  at timestamptz not null default now()
);
create index if not exists trip_log_trip_idx on public.trip_log(trip_id, at desc);
alter table public.trip_log enable row level security;
revoke all on public.trip_log from anon, authenticated;

create or replace function public.log_event(p_trip uuid, p_action text, p_detail text) returns void
language sql security definer set search_path = public as $$
  insert into trip_log(trip_id, user_id, action, detail) values (p_trip, auth.uid(), p_action, left(p_detail, 200));
$$;

create or replace function public.is_owner(p_trip uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from trips where id = p_trip and (owner = auth.uid() or owner is null));
$$;

create or replace function public.require_owner(p_trip uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_member(p_trip);
  if not is_owner(p_trip) then raise exception 'Só quem criou a viagem pode fazer isso.'; end if;
end $$;

create or replace function public.money_txt(p_amt numeric) returns text
language sql immutable as $$ select replace(to_char(coalesce(p_amt,0) / 100.0, 'FM999999999990.00'), '.', ',') $$;

-- Conferência dos dados de uma despesa: devolve só os campos conhecidos, já limpos
create or replace function public.clean_expense(p_trip uuid, p_data jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  ppl text[]; amt numeric; d text; k text; v jsonb; s numeric := 0; n int := 0;
  kind text; ds text; parts jsonb := '{}'::jsonb; v_at jsonb;
begin
  select coalesce(array_agg(p->>'id'), '{}') into ppl from trips t, jsonb_array_elements(t.people) p where t.id = p_trip;
  if jsonb_typeof(p_data) is distinct from 'object' then raise exception 'Despesa inválida.'; end if;
  if jsonb_typeof(p_data->'amt') is distinct from 'number' then raise exception 'Valor inválido.'; end if;
  amt := (p_data->>'amt')::numeric;
  if amt <> trunc(amt) or amt <= 0 or amt > 100000000000 then raise exception 'Valor inválido.'; end if;
  d := p_data->>'date';
  if coalesce(d, '') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'Data inválida.'; end if;
  begin perform d::date; exception when others then raise exception 'Data inválida.'; end;
  if not (coalesce(p_data->>'payer', '') = any(ppl)) then raise exception 'Quem pagou não está na viagem.'; end if;
  v_at := case when jsonb_typeof(p_data->'at') = 'number' then p_data->'at'
             else to_jsonb(floor(extract(epoch from now()) * 1000)::bigint) end;
  kind := coalesce(p_data->>'kind', 'exp');

  if kind = 'pay' then
    if not (coalesce(p_data->>'to', '') = any(ppl)) then raise exception 'Quem recebeu não está na viagem.'; end if;
    return jsonb_build_object('kind', 'pay', 'payer', p_data->>'payer', 'to', p_data->>'to',
                              'amt', amt, 'date', d, 'at', v_at);
  elsif kind <> 'exp' then
    raise exception 'Tipo de despesa inválido.';
  end if;

  ds := btrim(coalesce(p_data->>'desc', ''));
  if jsonb_typeof(p_data->'desc') is distinct from 'string' or ds = '' then raise exception 'Escreva uma descrição.'; end if;
  if coalesce(p_data->>'cat', '') not in ('hosp','trans','comida','passeio','compras','mercado','outros') then raise exception 'Categoria inválida.'; end if;
  if coalesce(p_data->>'mode', '') not in ('eq','cot','val') then raise exception 'Forma de divisão inválida.'; end if;
  if jsonb_typeof(p_data->'parts') is distinct from 'object' then raise exception 'Divisão inválida.'; end if;
  for k, v in select * from jsonb_each(p_data->'parts') loop
    if not (k = any(ppl)) then raise exception 'A divisão tem alguém que não está na viagem.'; end if;
    if jsonb_typeof(v) <> 'number' or (v #>> '{}')::numeric < 0 or (v #>> '{}')::numeric > 100000000000 then
      raise exception 'Divisão inválida.';
    end if;
    if p_data->>'mode' = 'val' and (v #>> '{}')::numeric <> trunc((v #>> '{}')::numeric) then raise exception 'Divisão inválida.'; end if;
    if (v #>> '{}')::numeric > 0 then n := n + 1; s := s + (v #>> '{}')::numeric; parts := parts || jsonb_build_object(k, v); end if;
  end loop;
  if n = 0 then raise exception 'Marque pelo menos uma pessoa na divisão.'; end if;
  if p_data->>'mode' = 'val' and s <> amt then raise exception 'A soma dos valores não bate com o total.'; end if;
  return jsonb_build_object('kind', 'exp', 'desc', left(ds, 120), 'amt', amt, 'date', d, 'payer', p_data->>'payer',
                            'cat', p_data->>'cat', 'mode', p_data->>'mode', 'parts', parts, 'at', v_at);
end $$;

-- Pessoas da viagem: confere a lista enviada ao criar
create or replace function public.clean_people(p_people jsonb) returns jsonb
language plpgsql immutable as $$
declare p jsonb; v_out jsonb := '[]'::jsonb; ids text[] := '{}';
begin
  if jsonb_typeof(p_people) is distinct from 'array' or jsonb_array_length(p_people) > 50 then raise exception 'Lista de pessoas inválida.'; end if;
  for p in select * from jsonb_array_elements(p_people) loop
    if jsonb_typeof(p) <> 'object' or jsonb_typeof(p->'id') <> 'string' or jsonb_typeof(p->'name') <> 'string'
       or btrim(p->>'id') = '' or btrim(p->>'name') = '' or (p->>'id') = any(ids) then
      raise exception 'Lista de pessoas inválida.';
    end if;
    ids := ids || left(p->>'id', 40);
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', left(p->>'id', 40), 'name', left(btrim(p->>'name'), 40)));
  end loop;
  return v_out;
end $$;

create or replace function public.create_trip(p_name text, p_cur text, p_start date, p_people jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  if btrim(coalesce(p_name, '')) = '' then raise exception 'Dê um nome para a viagem.'; end if;
  insert into trips(name, cur, start, people, owner)
  values (left(btrim(p_name), 80), upper(p_cur), p_start, clean_people(p_people), auth.uid()) returning id into v;
  insert into trip_members(trip_id, user_id) values (v, auth.uid());
  perform log_event(v, 'criou a viagem', null);
  return v;
end $$;

-- Abrir pelo código da viagem só funciona para quem já participa.
-- A única exceção são viagens de antes do login, que ainda não têm nenhum membro.
create or replace function public.join_trip(p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  if exists (select 1 from trip_members where trip_id = p_id and user_id = auth.uid()) then return true; end if;
  if exists (select 1 from trips where id = p_id and owner is null)
     and not exists (select 1 from trip_members where trip_id = p_id) then
    insert into trip_members(trip_id, user_id) values (p_id, auth.uid()) on conflict do nothing;
    update trips set owner = auth.uid() where id = p_id and owner is null;
    perform log_event(p_id, 'entrou na viagem', null);
    return true;
  end if;
  return false;
end $$;

create or replace function public.join_by_invite(p_code text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  select id into v from trips where invite_code = p_code;
  if v is null then return null; end if;
  if not exists (select 1 from trip_members where trip_id = v and user_id = auth.uid()) then
    insert into trip_members(trip_id, user_id) values (v, auth.uid()) on conflict do nothing;
    perform log_event(v, 'entrou pelo convite', null);
  end if;
  return v;
end $$;

create or replace function public.rotate_invite(p_trip uuid) returns text
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  perform require_owner(p_trip);
  update trips set invite_code = replace(gen_random_uuid()::text, '-', ''), updated_at = now()
  where id = p_trip returning invite_code into c;
  perform log_event(p_trip, 'trocou o link de convite', null);
  return c;
end $$;

create or replace function public.remove_member(p_trip uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare e text;
begin
  perform require_owner(p_trip);
  if p_user = auth.uid() then raise exception 'Para sair, use "Sair desta viagem".'; end if;
  select email into e from auth.users where id = p_user;
  delete from trip_members where trip_id = p_trip and user_id = p_user;
  if found then
    update trips set updated_at = now() where id = p_trip;
    perform log_event(p_trip, 'removeu da viagem', coalesce(e, 'conta apagada'));
  end if;
end $$;

create or replace function public.leave_trip(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from trip_members where trip_id = p_id and user_id = auth.uid();
  if found then
    perform log_event(p_id, 'saiu da viagem', null);
    -- se quem criou sair, o membro mais antigo vira o responsável
    update trips set owner = (select user_id from trip_members where trip_id = p_id order by joined_at limit 1)
    where id = p_id and owner = auth.uid() and exists (select 1 from trip_members where trip_id = p_id);
  end if;
end $$;

create or replace function public.get_trip(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t trips;
begin
  perform require_member(p_id);
  select * into t from trips where id = p_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', t.id, 'name', t.name, 'cur', t.cur, 'start', t.start, 'people', t.people, 'updated_at', t.updated_at,
    'closed_at', t.closed_at, 'is_owner', coalesce(t.owner = auth.uid(), t.owner is null), 'me', auth.uid(),
    'invite', t.invite_code,
    'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id, 'email', u.email,
                           'owner', m.user_id = t.owner) order by m.joined_at)
                         from trip_members m left join auth.users u on u.id = m.user_id where m.trip_id = t.id), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('who', u.email, 'action', l.action, 'detail', l.detail, 'at', l.at) order by l.at desc)
                     from (select * from trip_log where trip_id = t.id order by at desc limit 40) l
                     left join auth.users u on u.id = l.user_id), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'by', e.created_by) || e.data order by e.created_at)
                          from expenses e where e.trip_id = t.id), '[]'::jsonb));
end $$;

create or replace function public.update_trip(p_id uuid, p_name text, p_cur text)
returns void language plpgsql security definer set search_path = public as $$
declare o trips;
begin
  perform require_member(p_id);
  select * into o from trips where id = p_id;
  update trips set name = left(coalesce(nullif(btrim(p_name),''), name),80),
                   cur = upper(coalesce(p_cur, cur)), updated_at = now()
  where id = p_id;
  if nullif(btrim(p_name),'') is not null and left(btrim(p_name),80) <> o.name then perform log_event(p_id, 'renomeou a viagem', o.name || ' → ' || left(btrim(p_name),80)); end if;
  if p_cur is not null and upper(p_cur) <> o.cur then perform log_event(p_id, 'trocou a moeda', o.cur || ' → ' || upper(p_cur)); end if;
end $$;

create or replace function public.add_person(p_trip uuid, p_pid text, p_name text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_trip);
  if btrim(coalesce(p_name,'')) = '' or btrim(coalesce(p_pid,'')) = '' then raise exception 'Nome inválido.'; end if;
  update trips set people = people || jsonb_build_array(jsonb_build_object('id', left(p_pid,40), 'name', left(btrim(p_name),40))),
                   updated_at = now()
  where id = p_trip and jsonb_array_length(people) < 50
    and not exists (select 1 from jsonb_array_elements(people) p where p->>'id' = left(p_pid,40));
  if found then perform log_event(p_trip, 'adicionou a pessoa', left(btrim(p_name),40)); end if;
end $$;

create or replace function public.rename_person(p_trip uuid, p_pid text, p_name text)
returns void language plpgsql security definer set search_path = public as $$
declare v_old text;
begin
  perform require_member(p_trip);
  if btrim(coalesce(p_name,'')) = '' then raise exception 'Nome inválido.'; end if;
  select p->>'name' into v_old from trips t, jsonb_array_elements(t.people) p where t.id = p_trip and p->>'id' = p_pid;
  if v_old is null then return; end if;
  update trips set people = (
    select coalesce(jsonb_agg(case when p->>'id' = p_pid then jsonb_set(p, '{name}', to_jsonb(left(btrim(p_name),40))) else p end order by o), '[]'::jsonb)
    from jsonb_array_elements(people) with ordinality as a(p, o)), updated_at = now()
  where id = p_trip;
  perform log_event(p_trip, 'renomeou a pessoa', v_old || ' → ' || left(btrim(p_name),40));
end $$;

create or replace function public.remove_person(p_trip uuid, p_pid text)
returns void language plpgsql security definer set search_path = public as $$
declare v_old text;
begin
  perform require_member(p_trip);
  if exists (select 1 from expenses where trip_id = p_trip
             and (data->>'payer' = p_pid or data->>'to' = p_pid or (data->'parts') ? p_pid)) then
    raise exception 'Essa pessoa já aparece em despesas. Edite ou apague essas despesas antes.';
  end if;
  select p->>'name' into v_old from trips t, jsonb_array_elements(t.people) p where t.id = p_trip and p->>'id' = p_pid;
  if v_old is null then return; end if;
  update trips set people = (
    select coalesce(jsonb_agg(p order by o), '[]'::jsonb)
    from jsonb_array_elements(people) with ordinality as a(p, o) where p->>'id' <> p_pid), updated_at = now()
  where id = p_trip;
  perform log_event(p_trip, 'removeu a pessoa', v_old);
end $$;

create or replace function public.delete_trip(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_owner(p_id);
  delete from trips where id = p_id;
end $$;

create or replace function public.set_trip_closed(p_id uuid, p_closed boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform require_member(p_id);
  update trips set closed_at = case when p_closed then coalesce(closed_at, now()) else null end, updated_at = now()
  where id = p_id and (closed_at is null) = p_closed;
  if found then perform log_event(p_id, case when p_closed then 'encerrou a viagem' else 'reabriu a viagem' end, null); end if;
end $$;

-- Quem pode mexer numa despesa que já existe: quem lançou, ou quem criou a viagem.
-- Despesas de antes desta atualização (sem autor) continuam editáveis por qualquer membro.
create or replace function public.require_expense_editor(p_trip uuid, p_id uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v_trip uuid; v_by uuid;
begin
  select trip_id, created_by into v_trip, v_by from expenses where id = p_id;
  if not found then return false; end if;
  if v_trip <> p_trip then raise exception 'Despesa inválida.'; end if;
  if v_by is not null and v_by <> auth.uid() and not is_owner(p_trip) then
    raise exception 'Só quem lançou esta despesa ou quem criou a viagem pode alterá-la.';
  end if;
  return true;
end $$;

create or replace function public.expense_label(p_data jsonb) returns text
language sql immutable as $$
  select case when p_data->>'kind' = 'pay' then 'pagamento de ' || money_txt((p_data->>'amt')::numeric)
              else coalesce(p_data->>'desc', '') || ' (' || money_txt((p_data->>'amt')::numeric) || ')' end
$$;

create or replace function public.save_expense(p_trip uuid, p_id uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_closed timestamptz; v_exists boolean; v_doc jsonb;
begin
  perform require_member(p_trip);
  select closed_at into v_closed from trips where id = p_trip;
  if not found then raise exception 'viagem nao encontrada'; end if;
  v_doc := clean_expense(p_trip, p_data);
  if v_closed is not null and v_doc->>'kind' <> 'pay' then raise exception 'Viagem encerrada. Reabra para lancar despesas.'; end if;
  v_exists := require_expense_editor(p_trip, p_id);
  if v_exists then
    update expenses set data = v_doc, updated_at = now(), updated_by = auth.uid() where id = p_id and trip_id = p_trip;
    perform log_event(p_trip, 'editou', expense_label(v_doc));
  else
    if (select count(*) from expenses where trip_id = p_trip) >= 2000 then raise exception 'limite de despesas'; end if;
    insert into expenses(id, trip_id, data, created_by, updated_by) values (p_id, p_trip, v_doc, auth.uid(), auth.uid());
    perform log_event(p_trip, case when v_doc->>'kind' = 'pay' then 'registrou' else 'lançou' end, expense_label(v_doc));
  end if;
  perform touch(p_trip);
end $$;

create or replace function public.delete_expense(p_trip uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_data jsonb;
begin
  perform require_member(p_trip);
  if not require_expense_editor(p_trip, p_id) then return; end if;
  select data into v_data from expenses where id = p_id and trip_id = p_trip;
  if exists (select 1 from trips where id = p_trip and closed_at is not null) and coalesce(v_data->>'kind','') <> 'pay' then
    raise exception 'Viagem encerrada. Reabra para apagar despesas.';
  end if;
  delete from expenses where id = p_id and trip_id = p_trip;
  perform log_event(p_trip, 'apagou', expense_label(v_data));
  perform touch(p_trip);
end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.create_trip(text,text,date,jsonb), public.get_trip(uuid), public.my_trips(),
  public.join_trip(uuid), public.join_by_invite(text), public.rotate_invite(uuid), public.remove_member(uuid,uuid),
  public.leave_trip(uuid), public.update_trip(uuid,text,text), public.add_person(uuid,text,text),
  public.rename_person(uuid,text,text), public.remove_person(uuid,text), public.delete_trip(uuid),
  public.save_expense(uuid,uuid,jsonb), public.delete_expense(uuid,uuid), public.set_trip_closed(uuid,boolean)
  to authenticated;

-- Contas antigas criadas com nome de usuário: troca nome@quito.app por nome@quito.invalid.
-- ".invalid" é reservado e nunca recebe e-mail, então nenhum link de senha sai para um domínio de terceiros.
-- O login com o nome de usuário continua funcionando no app.
update auth.identities set identity_data = jsonb_set(identity_data, '{email}',
         to_jsonb(regexp_replace(identity_data->>'email', '@quito\.app$', '@quito.invalid')))
where provider = 'email' and identity_data->>'email' like '%@quito.app';
update auth.users set email = regexp_replace(email, '@quito\.app$', '@quito.invalid')
where email like '%@quito.app';
