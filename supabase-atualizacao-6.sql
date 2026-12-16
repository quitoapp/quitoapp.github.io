-- Atualização 6: convite individual por participante
-- * cada participante pode ter um link próprio; quem entra por ele já fica ligado a esse nome

create table if not exists public.person_invites (
  code text primary key default replace(gen_random_uuid()::text, '-', ''),
  trip_id uuid not null references public.trips(id) on delete cascade,
  person_id text not null,
  created_at timestamptz not null default now(),
  unique (trip_id, person_id)
);
alter table public.person_invites enable row level security;
revoke all on public.person_invites from anon, authenticated;

-- Link individual de um participante (cria na primeira vez)
create or replace function public.person_invite(p_trip uuid, p_pid text) returns text
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  perform require_member(p_trip);
  if not exists (select 1 from trips t, jsonb_array_elements(t.people) p where t.id = p_trip and p->>'id' = p_pid) then
    raise exception 'Essa pessoa não está na viagem.';
  end if;
  select code into c from person_invites where trip_id = p_trip and person_id = p_pid;
  if c is null then
    insert into person_invites(trip_id, person_id) values (p_trip, p_pid) returning code into c;
  end if;
  return c;
end $$;

create or replace function public.join_by_invite(p_code text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; v_pid text;
begin
  if auth.uid() is null then raise exception 'Faça login para continuar.'; end if;
  select id into v from trips where invite_code = p_code;
  if v is null then
    select trip_id, person_id into v, v_pid from person_invites where code = p_code;
    if v is null then return null; end if;
    if not exists (select 1 from trips t, jsonb_array_elements(t.people) p where t.id = v and p->>'id' = v_pid) then v_pid := null; end if;
  end if;
  if not exists (select 1 from trip_members where trip_id = v and user_id = auth.uid()) then
    insert into trip_members(trip_id, user_id) values (v, auth.uid()) on conflict do nothing;
    perform log_event(v, 'entrou pelo convite', (select p->>'name' from trips t, jsonb_array_elements(t.people) p where t.id = v and p->>'id' = v_pid));
  end if;
  -- liga a conta ao participante do convite, se ninguém ainda for ele e a conta ainda não tiver escolhido
  if v_pid is not null
     and not exists (select 1 from trip_members where trip_id = v and person_id = v_pid)
     and exists (select 1 from trip_members where trip_id = v and user_id = auth.uid() and person_id is null) then
    update trip_members set person_id = v_pid where trip_id = v and user_id = auth.uid();
  end if;
  return v;
end $$;

-- Trocar o link de convite também invalida os links individuais
create or replace function public.rotate_invite(p_trip uuid) returns text
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  perform require_owner(p_trip);
  update trips set invite_code = replace(gen_random_uuid()::text, '-', ''), updated_at = now()
  where id = p_trip returning invite_code into c;
  delete from person_invites where trip_id = p_trip;
  perform log_event(p_trip, 'trocou o link de convite', null);
  return c;
end $$;

revoke execute on function public.person_invite(uuid,text) from public, anon, authenticated;
grant execute on function public.person_invite(uuid,text), public.join_by_invite(text), public.rotate_invite(uuid) to authenticated;
