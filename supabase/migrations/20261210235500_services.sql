-- Services with their own times. A ticket remembers its service's minutes per person,
-- so wait = sum of (minutes x party) for everyone ahead, plus what's left of whoever is being served.

create table services (
  id       bigint generated always as identity primary key,
  place_id bigint not null references places(id) on delete cascade,
  name     text not null check (char_length(name) between 1 and 30),
  mins     int  not null check (mins between 1 and 240),
  sort     int  not null default 0
);
alter table services enable row level security;
create policy "anyone can read services" on services for select using (true);

alter table tickets add column service_name text;
alter table tickets add column mins int check (mins between 1 and 240);

insert into services (place_id, name, mins, sort) values
  (1, 'Shave', 5, 1), (1, 'Beard trim', 10, 2), (1, 'Haircut', 15, 3), (1, 'Haircut + beard', 25, 4), (1, 'Facial', 15, 5);

-- Minutes one ticket takes: its service time (or the place's average) times party size
create function ticket_mins(t tickets, avg int) returns int language sql immutable as $$
  select coalesce(t.mins, avg) * coalesce(t.party, 1);
$$;

create or replace view place_waits with (security_invoker = true) as
select p.*,
  coalesce(sum(t.party) filter (where t.status = 'waiting'), 0)::int as waiting,
  (coalesce(sum(coalesce(t.mins, p.avg_mins) * t.party) filter (where t.status = 'waiting'), 0)
   + coalesce(max(greatest(0, ceil(extract(epoch from (t.called_at + make_interval(mins => coalesce(t.mins, p.avg_mins) * t.party) - now())) / 60))) filter (where t.status = 'called'), 0))::int as wait_mins
from places p left join tickets t on t.place_id = p.id and t.status in ('waiting','called')
group by p.id;
grant select on place_waits to anon, authenticated;

-- Join with a service
create function join_queue_service(p_place bigint, p_name text, p_phone text, p_party int, p_marketing_ok boolean, p_service bigint)
returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets; s services;
begin
  t := join_queue_full(p_place, p_name, p_phone, p_party, p_marketing_ok);
  select * into s from services where id = p_service and place_id = p_place;
  if found then update tickets set service_name = s.name, mins = s.mins where id = t.id returning * into t; end if;
  return t;
end $$;

-- Front desk sees the service and its time
drop function desk_tickets(bigint, text);
create function desk_tickets(p_place bigint, p_key text)
returns table (id uuid, number int, status text, party int, created_at timestamptz, called_at timestamptz, name text, phone text, service_name text, mins int)
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  return query select t.id, t.number, t.status, t.party, t.created_at, t.called_at, coalesce(c.name, ''), c.phone, t.service_name, t.mins
    from tickets t left join ticket_contacts c on c.ticket_id = t.id
    where t.place_id = p_place and t.status in ('waiting','called') order by t.number;
end $$;

-- Front desk replaces its service list: [{"name": "Shave", "mins": 5}, ...]
create function desk_save_services(p_place bigint, p_key text, p_services jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  delete from services where place_id = p_place;
  insert into services (place_id, name, mins, sort)
  select p_place, left(trim(x->>'name'), 30), least(greatest((x->>'mins')::int, 1), 240), ord
  from jsonb_array_elements(p_services) with ordinality as e(x, ord)
  where coalesce(trim(x->>'name'), '') <> '' and (x->>'mins') ~ '^[0-9]+$';
end $$;

revoke all on function join_queue_service, desk_tickets, desk_save_services from public;
grant execute on function join_queue_service, desk_tickets, desk_save_services to anon, authenticated;
alter publication supabase_realtime add table services;
