-- Bookings: reserve a time slot on any of the next 14 days. One customer at a time per place.
-- On the day, the front desk checks the person in and they go to the front of the line.

create table bookings (
  id           uuid primary key default gen_random_uuid(),
  place_id     bigint not null references places(id) on delete cascade,
  starts_at    timestamptz not null,
  ends_at      timestamptz not null check (ends_at > starts_at),
  service_name text,
  mins         int not null check (mins between 1 and 240),
  party        int not null default 1 check (party between 1 and 8),
  status       text not null default 'booked' check (status in ('booked','checked_in','cancelled','no_show')),
  ticket_id    uuid references tickets(id) on delete set null,
  created_at   timestamptz not null default now()
);
create index bookings_place_time on bookings (place_id, starts_at);
-- Public can see when slots are taken (no names or numbers), so pages can show free times
alter table bookings enable row level security;
create policy "anyone can read booking times" on bookings for select using (true);

-- Who booked: private, like ticket_contacts
create table booking_contacts (
  booking_id  uuid primary key references bookings(id) on delete cascade,
  name        text not null check (char_length(name) <= 30),
  phone       text check (char_length(phone) <= 20),
  customer_id uuid references customers(id) on delete set null
);
alter table booking_contacts enable row level security;

alter publication supabase_realtime add table bookings;

-- Checked-in bookings jump the walk-in line
alter table tickets add column priority boolean not null default false;

create or replace function call_next(p_place bigint, p_key text) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then
    raise exception 'Wrong owner key';
  end if;
  update tickets set status = 'served' where place_id = p_place and status = 'called';
  update tickets set status = 'called', called_at = now()
  where id = (select id from tickets where place_id = p_place and status = 'waiting' order by priority desc, number limit 1)
  returning * into t;
  return t;
end $$;

-- Save or update a business's customer record (shared by walk-ins and bookings)
create function save_customer(p_place bigint, p_name text, p_phone text, p_mkt boolean) returns uuid
language plpgsql security definer set search_path = public as $$
declare cust uuid;
begin
  if p_phone is not null then
    insert into customers (place_id, name, phone, marketing_ok, visits)
    values (p_place, coalesce(p_name, ''), p_phone, coalesce(p_mkt, false), 1)
    on conflict (place_id, phone) do update
      set name = coalesce(nullif(excluded.name, ''), customers.name),
          marketing_ok = customers.marketing_ok or excluded.marketing_ok,
          visits = customers.visits + 1, last_seen = now()
    returning id into cust;
  elsif coalesce(p_name, '') <> '' then
    insert into customers (place_id, name, marketing_ok, visits) values (p_place, p_name, false, 1) returning id into cust;
  end if;
  return cust;
end $$;
revoke execute on function save_customer(bigint, text, text, boolean) from anon, authenticated, public;

-- Free start times on a day, every 15 minutes, for a visit of p_mins x p_party
create function available_slots(p_place bigint, p_day date, p_mins int, p_party int default 1)
returns table (starts_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  p places;
  need int := least(greatest(coalesce(p_mins, 1), 1), 240) * least(greatest(coalesce(p_party, 1), 1), 8);
  day_start timestamptz; day_end timestamptz; today date;
begin
  select * into p from places where id = p_place;
  if not found then return; end if;
  today := (now() at time zone p.tz)::date;
  if p_day < today or p_day > today + 13 then return; end if;
  day_start := (p_day + p.opens) at time zone p.tz;
  day_end := case when p.closes > p.opens then (p_day + p.closes) at time zone p.tz
                  else ((p_day + 1) + p.closes) at time zone p.tz end;
  return query
    select s from generate_series(day_start, day_end - make_interval(mins => need), interval '15 minutes') as s
    where s >= now() + interval '15 minutes'
      and not exists (select 1 from bookings b
                      where b.place_id = p_place and b.status in ('booked', 'checked_in')
                        and b.starts_at < s + make_interval(mins => need) and b.ends_at > s);
end $$;

-- Book a slot. Name and phone are required so the place can reach you.
create function book_slot(p_place bigint, p_starts timestamptz, p_service bigint, p_party int, p_name text, p_phone text, p_mkt boolean)
returns bookings
language plpgsql security definer set search_path = public as $$
declare
  p places; s services; b bookings; m int;
  party int := least(greatest(coalesce(p_party, 1), 1), 8);
  clean_name text := left(trim(coalesce(p_name, '')), 30);
  clean_phone text := nullif(left(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), 20), '');
begin
  select * into p from places where id = p_place for update;  -- one booking at a time per place
  if not found then raise exception 'No such place'; end if;
  if clean_name = '' then raise exception 'Name required'; end if;
  if clean_phone is null then raise exception 'Phone required'; end if;
  select * into s from services where id = p_service and place_id = p_place;
  m := coalesce(s.mins, p.avg_mins);
  if not exists (select 1 from available_slots(p_place, (p_starts at time zone p.tz)::date, m, party) a where a.starts_at = p_starts) then
    raise exception 'Slot taken';
  end if;
  insert into bookings (place_id, starts_at, ends_at, service_name, mins, party)
  values (p_place, p_starts, p_starts + make_interval(mins => m * party), s.name, m, party)
  returning * into b;
  insert into booking_contacts values (b.id, clean_name, clean_phone, save_customer(p_place, clean_name, clean_phone, p_mkt));
  return b;
end $$;

-- The booking id works as the customer's private cancel link
create function cancel_booking(p_booking uuid) returns void
language sql security definer set search_path = public as $$
  update bookings set status = 'cancelled' where id = p_booking and status = 'booked';
$$;

-- Front desk: a day's bookings with who booked
create function desk_bookings(p_place bigint, p_key text, p_day date)
returns table (id uuid, starts_at timestamptz, ends_at timestamptz, service_name text, mins int, party int, status text, ticket_id uuid, name text, phone text)
language plpgsql security definer set search_path = public as $$
declare p places;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  select * into p from places where places.id = p_place;
  return query select b.id, b.starts_at, b.ends_at, b.service_name, b.mins, b.party, b.status, b.ticket_id, c.name, c.phone
    from bookings b left join booking_contacts c on c.booking_id = b.id
    where b.place_id = p_place and (b.starts_at at time zone p.tz)::date = p_day
    order by b.starts_at;
end $$;

-- Front desk: check_in (puts them at the front of today's line), no_show, cancel
create function desk_booking_action(p_place bigint, p_key text, p_booking uuid, p_action text)
returns bookings
language plpgsql security definer set search_path = public as $$
declare b bookings; c booking_contacts; t tickets; p places;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  select * into b from bookings where id = p_booking and place_id = p_place for update;
  if not found then raise exception 'No such booking'; end if;
  if p_action = 'check_in' then
    if b.status <> 'booked' then raise exception 'Not bookable'; end if;
    select * into p from places where id = p_place;
    if (b.starts_at at time zone p.tz)::date <> (now() at time zone p.tz)::date then raise exception 'Not today'; end if;
    t := join_queue(p_place);
    update tickets set priority = true, service_name = b.service_name, mins = b.mins, party = b.party where id = t.id returning * into t;
    select * into c from booking_contacts where booking_id = b.id;
    insert into ticket_contacts (ticket_id, phone, name, customer_id) values (t.id, c.phone, coalesce(c.name, ''), c.customer_id);
    update bookings set status = 'checked_in', ticket_id = t.id where id = b.id returning * into b;
  elsif p_action = 'no_show' then
    update bookings set status = 'no_show' where id = b.id and status = 'booked' returning * into b;
  elsif p_action = 'cancel' then
    update bookings set status = 'cancelled' where id = b.id and status = 'booked' returning * into b;
  else
    raise exception 'Unknown action';
  end if;
  return b;
end $$;

-- Front desk queue now says which tickets came from a booking
drop function desk_tickets(bigint, text);
create function desk_tickets(p_place bigint, p_key text)
returns table (id uuid, number int, status text, party int, created_at timestamptz, called_at timestamptz, name text, phone text, service_name text, mins int, priority boolean)
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  perform expire_old_tickets(p_place);
  return query select t.id, t.number, t.status, t.party, t.created_at, t.called_at, coalesce(c.name, ''), c.phone, t.service_name, t.mins, t.priority
    from tickets t left join ticket_contacts c on c.ticket_id = t.id
    where t.place_id = p_place and t.status in ('waiting','called') order by t.priority desc, t.number;
end $$;

-- Walk-in waits also count bookings due to start before a walk-in would be seen
drop view place_waits;
create view place_waits with (security_invoker = true) as
with base as (
  select p.*, place_is_open(p) as is_open,
    coalesce(sum(t.party) filter (where t.status = 'waiting'), 0)::int as waiting,
    (coalesce(sum(coalesce(t.mins, p.avg_mins) * t.party) filter (where t.status = 'waiting'), 0)
     + coalesce(max(greatest(0, ceil(extract(epoch from (t.called_at + make_interval(mins => coalesce(t.mins, p.avg_mins) * t.party) - now())) / 60))) filter (where t.status = 'called'), 0))::int as queue_mins
  from places p
  left join tickets t on t.place_id = p.id and t.status in ('waiting','called')
    and (t.created_at at time zone p.tz)::date = (now() at time zone p.tz)::date
  group by p.id
)
select base.*,
  (base.queue_mins + coalesce((select sum(b.mins * b.party) from bookings b
     where b.place_id = base.id and b.status = 'booked'
       and b.starts_at >= now() - interval '15 minutes'
       and b.starts_at < now() + make_interval(mins => base.queue_mins)), 0))::int as wait_mins
from base;
grant select on place_waits to anon, authenticated;

revoke all on function available_slots, book_slot, cancel_booking, desk_bookings, desk_booking_action, desk_tickets from public;
grant execute on function available_slots, book_slot, cancel_booking, desk_bookings, desk_booking_action, desk_tickets to anon, authenticated;

-- Demo: a few bookings at Fade Street, today and tomorrow (Toronto time)
insert into bookings (place_id, starts_at, ends_at, service_name, mins, party)
select 1, s, s + make_interval(mins => m), n, m, 1 from (values
  ((((now() at time zone 'America/Toronto')::date + 1) + time '10:00') at time zone 'America/Toronto', 'Haircut', 15),
  ((((now() at time zone 'America/Toronto')::date + 1) + time '11:30') at time zone 'America/Toronto', 'Haircut + beard', 25),
  ((((now() at time zone 'America/Toronto')::date + 1) + time '14:00') at time zone 'America/Toronto', 'Shave', 5),
  ((((now() at time zone 'America/Toronto')::date) + time '20:30') at time zone 'America/Toronto', 'Beard trim', 10)
) as v(s, n, m);
insert into booking_contacts (booking_id, name, phone)
select b.id, x.name, null from bookings b
join (values ('Haircut', 'Jordan'), ('Haircut + beard', 'Priya'), ('Shave', 'Leo'), ('Beard trim', 'Nia')) as x(svc, name) on x.svc = b.service_name
where b.place_id = 1;
