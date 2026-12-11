-- Opening hours, an open/closed check, and a daily reset so yesterday's tickets never count today.

alter table places add column opens  time not null default '09:00';
alter table places add column closes time not null default '19:00';
alter table places add column tz     text not null default 'America/Toronto';

-- Demo hours: most places open into the evening, a couple already closed for the day
update places set opens = '09:00', closes = '21:00' where name = 'Fade Street Barbers';
update places set opens = '10:00', closes = '20:00' where name = 'Kensington Cuts';
update places set opens = '08:00', closes = '21:00' where name = 'Harbourfront Walk-in Clinic';
update places set opens = '11:00', closes = '22:00' where name = 'Maple Taco Truck';
update places set opens = '10:00', closes = '18:00' where name = 'Bloor Phone Fix';
update places set opens = '10:00', closes = '21:00' where name = 'Ossington Hair Studio';
update places set opens = '08:00', closes = '17:00' where name = 'Market Lane Clinic';
update places set opens = '11:00', closes = '23:00' where name = 'Union Poutine Wagon';
update places set opens = '09:00', closes = '21:00' where name = 'Liberty Village Barbers';

-- Open right now, in the place's own time zone (handles hours past midnight too)
create function place_is_open(p places) returns boolean language sql stable as $$
  select case when p.closes > p.opens then (now() at time zone p.tz)::time >= p.opens and (now() at time zone p.tz)::time < p.closes
              else (now() at time zone p.tz)::time >= p.opens or (now() at time zone p.tz)::time < p.closes end;
$$;

-- Tickets from an earlier day (in the place's time zone) are closed off as 'left'
create function expire_old_tickets(p_place bigint default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update tickets t set status = 'left'
  from places p
  where t.place_id = p.id and (p_place is null or p.id = p_place)
    and t.status in ('waiting', 'called')
    and (t.created_at at time zone p.tz)::date < (now() at time zone p.tz)::date;
  get diagnostics n = row_count;
  return n;
end $$;

-- Waits count today's tickets only, and say whether the place is open
drop view place_waits;
create view place_waits with (security_invoker = true) as
select p.*, place_is_open(p) as is_open,
  coalesce(sum(t.party) filter (where t.status = 'waiting'), 0)::int as waiting,
  (coalesce(sum(coalesce(t.mins, p.avg_mins) * t.party) filter (where t.status = 'waiting'), 0)
   + coalesce(max(greatest(0, ceil(extract(epoch from (t.called_at + make_interval(mins => coalesce(t.mins, p.avg_mins) * t.party) - now())) / 60))) filter (where t.status = 'called'), 0))::int as wait_mins
from places p
left join tickets t on t.place_id = p.id and t.status in ('waiting','called')
  and (t.created_at at time zone p.tz)::date = (now() at time zone p.tz)::date
group by p.id;
grant select on place_waits to anon, authenticated;

-- No new tickets while closed; clear yesterday's leftovers first
create or replace function join_queue(p_place bigint) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets; p places;
begin
  select * into p from places where id = p_place for update;
  if not found then raise exception 'No such place'; end if;
  if not place_is_open(p) then raise exception 'Closed'; end if;
  perform expire_old_tickets(p_place);
  insert into tickets (place_id, number)
  values (p_place, coalesce((select max(number) from tickets where place_id = p_place
                             and (created_at at time zone p.tz)::date = (now() at time zone p.tz)::date), 0) + 1)
  returning * into t;
  return t;
end $$;

-- The front desk also clears yesterday's leftovers when it loads
create or replace function desk_tickets(p_place bigint, p_key text)
returns table (id uuid, number int, status text, party int, created_at timestamptz, called_at timestamptz, name text, phone text, service_name text, mins int)
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  perform expire_old_tickets(p_place);
  return query select t.id, t.number, t.status, t.party, t.created_at, t.called_at, coalesce(c.name, ''), c.phone, t.service_name, t.mins
    from tickets t left join ticket_contacts c on c.ticket_id = t.id
    where t.place_id = p_place and t.status in ('waiting','called') order by t.number;
end $$;

-- Demo lines only move at places that are open
create or replace function demo_tick() returns void
language plpgsql security definer set search_path = public as $$
declare p places; n int;
begin
  select * into p from places where demo and place_is_open(places) order by random() limit 1;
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

-- Sign-up and settings take opening hours
drop function create_place(text, text, double precision, double precision, text, int);
create function create_place(p_name text, p_type text, p_lat double precision, p_lng double precision, p_address text, p_avg_mins int,
                             p_opens time default '09:00', p_closes time default '19:00')
returns table (id bigint, owner_key text)
language plpgsql security definer set search_path = public as $$
declare new_id bigint;
begin
  if coalesce(trim(p_name), '') = '' then raise exception 'Name required'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then raise exception 'Location required'; end if;
  if p_opens = p_closes then raise exception 'Opening and closing times must differ'; end if;
  insert into places (name, type, lat, lng, address, avg_mins, opens, closes)
  values (left(trim(p_name), 40), coalesce(nullif(p_type, ''), 'Other'), p_lat, p_lng, left(coalesce(p_address, ''), 80),
          least(greatest(coalesce(p_avg_mins, 6), 1), 60), coalesce(p_opens, '09:00'), coalesce(p_closes, '19:00'))
  returning places.id into new_id;
  insert into place_keys (place_id) values (new_id);
  return query select k.place_id, k.owner_key from place_keys k where k.place_id = new_id;
end $$;

drop function desk_settings(bigint, text, text, text, int, text);
create function desk_settings(p_place bigint, p_key text, p_name text, p_type text, p_avg_mins int, p_pin text,
                              p_opens time default null, p_closes time default null) returns places
language plpgsql security definer set search_path = public as $$
declare p places; clean_name text := left(trim(coalesce(p_name, '')), 40);
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  if clean_name = '' then raise exception 'Name required'; end if;
  if p_opens is not null and p_opens = coalesce(p_closes, p_opens + interval '1 minute') then raise exception 'Opening and closing times must differ'; end if;
  update places set name = clean_name,
                    type = coalesce(nullif(trim(p_type), ''), type),
                    avg_mins = least(greatest(coalesce(p_avg_mins, avg_mins), 1), 60),
                    opens = coalesce(p_opens, opens),
                    closes = coalesce(p_closes, closes)
  where id = p_place returning * into p;
  if p_pin ~ '^[0-9]{4,8}$' then update place_keys set pin = p_pin where place_id = p_place; end if;
  return p;
end $$;

revoke all on function expire_old_tickets, create_place, desk_settings from public;
grant execute on function create_place, desk_settings to anon, authenticated;

-- Nightly safety net: 00:05 Toronto (05:05 UTC) closes off any leftover tickets
create extension if not exists pg_cron;
select cron.schedule('shortline-expire-tickets', '5 5 * * *', 'select public.expire_old_tickets()');
