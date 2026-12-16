-- Atualização 5: avisos de despesas
-- * cada conta escolhe quem ela é na viagem ("Eu sou a Luana")
-- * quando alguém lança, edita ou registra um pagamento que envolve você, chega um aviso

alter table public.trip_members add column if not exists person_id text;
create unique index if not exists trip_members_person_idx on public.trip_members(trip_id, person_id) where person_id is not null;

create table if not exists public.notifications (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  trip_id uuid not null references public.trips(id) on delete cascade,
  data jsonb not null,
  read_at timestamptz,
  at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications(user_id, at desc);
alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;

-- Quem eu sou nesta viagem (p_pid nulo desfaz a ligação)
create or replace function public.set_me(p_trip uuid, p_pid text) returns void
language plpgsql security definer set search_path = public as $$
declare v_other text;
begin
  perform require_member(p_trip);
  if p_pid is not null then
    if not exists (select 1 from trips t, jsonb_array_elements(t.people) p where t.id = p_trip and p->>'id' = p_pid) then
      raise exception 'Essa pessoa não está na viagem.';
    end if;
    select coalesce(u.email, 'outra conta') into v_other from trip_members m left join auth.users u on u.id = m.user_id
      where m.trip_id = p_trip and m.person_id = p_pid and m.user_id <> auth.uid();
    if found then raise exception 'Essa pessoa já foi escolhida por %.', split_part(v_other, '@', 1); end if;
  end if;
  update trip_members set person_id = p_pid where trip_id = p_trip and user_id = auth.uid();
end $$;

-- Parte de cada pessoa numa despesa (para o texto do aviso)
create or replace function public.expense_share(p_data jsonb, p_pid text) returns numeric
language plpgsql immutable as $$
declare w numeric; tot numeric;
begin
  if p_data->>'kind' = 'pay' then return case when p_data->>'to' = p_pid then (p_data->>'amt')::numeric else 0 end; end if;
  w := coalesce((p_data->'parts'->>p_pid)::numeric, 0);
  if w <= 0 then return 0; end if;
  if p_data->>'mode' = 'val' then return w; end if;
  if p_data->>'mode' = 'eq' then
    select count(*) into tot from jsonb_each_text(p_data->'parts') where value::numeric > 0;
    return round((p_data->>'amt')::numeric / greatest(tot, 1));
  end if;
  select sum(value::numeric) into tot from jsonb_each_text(p_data->'parts') where value::numeric > 0;
  return round((p_data->>'amt')::numeric * w / greatest(tot, 1));
end $$;

create or replace function public.notify_expense(p_trip uuid, p_data jsonb, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare t trips; v_actor text; m record;
begin
  select * into t from trips where id = p_trip;
  select coalesce((select p->>'name' from jsonb_array_elements(t.people) p where p->>'id' = tm.person_id),
                  split_part(u.email, '@', 1)) into v_actor
    from trip_members tm left join auth.users u on u.id = tm.user_id
    where tm.trip_id = p_trip and tm.user_id = auth.uid();
  for m in select tm.user_id, tm.person_id from trip_members tm
           where tm.trip_id = p_trip and tm.person_id is not null and tm.user_id <> auth.uid()
             and (tm.person_id = p_data->>'payer' or tm.person_id = p_data->>'to' or coalesce((p_data->'parts'->>tm.person_id)::numeric, 0) > 0)
  loop
    insert into notifications(user_id, trip_id, data) values (m.user_id, p_trip, jsonb_build_object(
      'kind', p_kind, 'trip_name', t.name, 'cur', t.cur, 'actor', coalesce(v_actor, 'Alguém'),
      'desc', p_data->>'desc', 'amt', (p_data->>'amt')::numeric, 'share', expense_share(p_data, m.person_id),
      'payer', (select p->>'name' from jsonb_array_elements(t.people) p where p->>'id' = p_data->>'payer'),
      'to', (select p->>'name' from jsonb_array_elements(t.people) p where p->>'id' = p_data->>'to'),
      'you_paid', m.person_id = p_data->>'payer'));
  end loop;
  -- guarda só os 100 avisos mais recentes de cada conta
  delete from notifications n where n.id in (
    select id from (select id, row_number() over (partition by user_id order by at desc) r from notifications
                    where user_id in (select user_id from trip_members where trip_id = p_trip)) x where r > 100);
end $$;

create or replace function public.my_notifications() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'unread', (select count(*) from notifications where user_id = auth.uid() and read_at is null),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'trip', n.trip_id, 'at', n.at, 'read', n.read_at is not null) || n.data order by n.at desc)
                       from (select * from notifications where user_id = auth.uid() order by at desc limit 40) n), '[]'::jsonb));
$$;

create or replace function public.read_notifications() returns void
language sql security definer set search_path = public as $$
  update notifications set read_at = now() where user_id = auth.uid() and read_at is null;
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
    perform notify_expense(p_trip, v_doc, 'edit');
  else
    if (select count(*) from expenses where trip_id = p_trip) >= 2000 then raise exception 'limite de despesas'; end if;
    insert into expenses(id, trip_id, data, created_by, updated_by) values (p_id, p_trip, v_doc, auth.uid(), auth.uid());
    perform log_event(p_trip, case when v_doc->>'kind' = 'pay' then 'registrou' else 'lançou' end, expense_label(v_doc));
    perform notify_expense(p_trip, v_doc, case when v_doc->>'kind' = 'pay' then 'pay' else 'new' end);
  end if;
  perform touch(p_trip);
end $$;

-- Ao remover uma pessoa da viagem, desfaz a ligação com a conta
create or replace function public.unlink_removed_people() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update trip_members m set person_id = null where m.trip_id = new.id and m.person_id is not null
    and not exists (select 1 from jsonb_array_elements(new.people) p where p->>'id' = m.person_id);
  return new;
end $$;
drop trigger if exists trips_unlink_people on public.trips;
create trigger trips_unlink_people after update of people on public.trips for each row execute function public.unlink_removed_people();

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
    'my_person', (select person_id from trip_members where trip_id = t.id and user_id = auth.uid()),
    'invite', t.invite_code,
    'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id, 'email', u.email, 'person', m.person_id,
                           'owner', m.user_id = t.owner) order by m.joined_at)
                         from trip_members m left join auth.users u on u.id = m.user_id where m.trip_id = t.id), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('who', u.email, 'action', l.action, 'detail', l.detail, 'at', l.at) order by l.at desc)
                     from (select * from trip_log where trip_id = t.id order by at desc limit 40) l
                     left join auth.users u on u.id = l.user_id), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'by', e.created_by) || e.data order by e.created_at)
                          from expenses e where e.trip_id = t.id), '[]'::jsonb));
end $$;

revoke execute on function public.set_me(uuid,text), public.expense_share(jsonb,text), public.notify_expense(uuid,jsonb,text),
  public.my_notifications(), public.read_notifications(), public.unlink_removed_people() from public, anon, authenticated;
grant execute on function public.set_me(uuid,text), public.my_notifications(), public.read_notifications() to authenticated;
