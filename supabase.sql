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
