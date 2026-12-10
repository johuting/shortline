-- Shortline: live wait times for walk-in places, built on Supabase.
-- The browser only has the public anon key. It can read places and anonymous
-- tickets, and change things only through the functions below.

create table places (
  id          bigint generated always as identity primary key,
  name        text not null check (char_length(name) between 1 and 40),
  type        text not null default 'Other',
  lat         double precision not null,
  lng         double precision not null,
  address     text not null default '',
  avg_mins    int  not null default 6 check (avg_mins between 1 and 60),
  demo        boolean not null default false,
  created_at  timestamptz not null default now()
);

-- Owner keys live apart from places so the public can never read them.
create table place_keys (
  place_id  bigint primary key references places(id) on delete cascade,
  owner_key text not null default encode(extensions.gen_random_bytes(12), 'hex')
);

-- Tickets are anonymous: a number and a status, no names or phone numbers.
create table tickets (
  id         uuid primary key default gen_random_uuid(),
  place_id   bigint not null references places(id) on delete cascade,
  number     int not null,
  status     text not null default 'waiting' check (status in ('waiting','called','served','left')),
  created_at timestamptz not null default now(),
  called_at  timestamptz
);
create index tickets_place_status on tickets (place_id, status, number);

alter table places     enable row level security;
alter table place_keys enable row level security;
alter table tickets    enable row level security;
create policy "anyone can read places"  on places  for select using (true);
create policy "anyone can read tickets" on tickets for select using (true);

-- Live waits per place, for the map
create view place_waits with (security_invoker = true) as
select p.*, count(t.id) filter (where t.status = 'waiting')::int as waiting,
       (count(t.id) filter (where t.status = 'waiting') * p.avg_mins)::int as wait_mins
from places p left join tickets t on t.place_id = p.id and t.status in ('waiting','called')
group by p.id;
grant select on place_waits to anon, authenticated;

-- Join a queue: the number is given out by the database, so two people can't get the same one
create function join_queue(p_place bigint) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  perform 1 from places where id = p_place for update;
  if not found then raise exception 'No such place'; end if;
  insert into tickets (place_id, number)
  values (p_place, coalesce((select max(number) from tickets where place_id = p_place), 0) + 1)
  returning * into t;
  return t;
end $$;

create function leave_queue(p_ticket uuid) returns void
language sql security definer set search_path = public as $$
  update tickets set status = 'left' where id = p_ticket and status in ('waiting','called');
$$;

-- Owner: finish whoever was called, call the next person. Needs the place's owner key.
create function call_next(p_place bigint, p_key text) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then
    raise exception 'Wrong owner key';
  end if;
  update tickets set status = 'served' where place_id = p_place and status = 'called';
  update tickets set status = 'called', called_at = now()
  where id = (select id from tickets where place_id = p_place and status = 'waiting' order by number limit 1)
  returning * into t;
  return t;
end $$;

create function check_owner(p_place bigint, p_key text) returns boolean
language sql security definer set search_path = public as $$
  select exists (select 1 from place_keys where place_id = p_place and owner_key = p_key);
$$;

-- Demo: moves the queues of made-up places only, so the map looks alive.
create function demo_tick() returns void
language plpgsql security definer set search_path = public as $$
declare p places; n int;
begin
  select * into p from places where demo order by random() limit 1;
  if not found then return; end if;
  select count(*) into n from tickets where place_id = p.id and status = 'waiting';
  if n < 1 or (n < 6 and random() < 0.5) then
    perform join_queue(p.id);
  else
    update tickets set status = 'served' where place_id = p.id and status = 'called';
    update tickets set status = 'called', called_at = now()
    where id = (select id from tickets where place_id = p.id and status = 'waiting' order by number limit 1);
  end if;
  delete from tickets where place_id = p.id and status in ('served','left') and created_at < now() - interval '30 minutes';
end $$;

revoke all on function join_queue, leave_queue, call_next, check_owner, demo_tick from public;
grant execute on function join_queue, leave_queue, call_next, check_owner, demo_tick to anon, authenticated;

-- Live updates over Supabase Realtime
alter publication supabase_realtime add table tickets;

-- Made-up places around downtown Toronto (demo = their queues move by themselves)
insert into places (name, type, lat, lng, address, avg_mins, demo) values
  ('Fade Street Barbers',         'Barber',      43.64872, -79.39603, 'Queen St W & Spadina Ave', 6,  false),
  ('Kensington Cuts',             'Barber',      43.65468, -79.40052, 'Augusta Ave, Kensington Market', 7, true),
  ('Harbourfront Walk-in Clinic', 'Clinic',      43.64012, -79.38041, 'Queens Quay W', 8, true),
  ('Maple Taco Truck',            'Food truck',  43.65251, -79.38386, 'Nathan Phillips Square', 2, true),
  ('Bloor Phone Fix',             'Repair shop', 43.66756, -79.39951, 'Bloor St W & Spadina Ave', 10, true),
  ('Ossington Hair Studio',       'Salon',       43.64655, -79.41972, 'Ossington Ave', 15, true),
  ('Market Lane Clinic',          'Clinic',      43.64872, -79.37158, 'Front St E, St. Lawrence', 9, true),
  ('Union Poutine Wagon',         'Food truck',  43.64505, -79.38063, 'Front St W, Union Station', 2, true),
  ('Liberty Village Barbers',     'Barber',      43.63842, -79.42002, 'Liberty St', 6, true);
insert into place_keys (place_id) select id from places;
