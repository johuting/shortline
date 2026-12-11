-- Ticket and booking ids are public (pages need them to show the line and free times),
-- so an id alone must not be enough to leave a line or cancel a booking.
-- Whoever joins or books gets a private secret; leaving and cancelling need it.

create table ticket_secrets (
  ticket_id uuid primary key references tickets(id) on delete cascade,
  secret    uuid not null default gen_random_uuid()
);
create table booking_secrets (
  booking_id uuid primary key references bookings(id) on delete cascade,
  secret     uuid not null default gen_random_uuid()
);
alter table ticket_secrets  enable row level security;
alter table booking_secrets enable row level security;
insert into ticket_secrets (ticket_id) select id from tickets;
insert into booking_secrets (booking_id) select id from bookings;

-- Every new ticket gets a secret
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
  insert into ticket_secrets (ticket_id) values (t.id);
  return t;
end $$;

-- Public way to join: returns the ticket plus its secret
create function take_ticket(p_place bigint, p_name text, p_phone text, p_party int, p_mkt boolean, p_service bigint default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  if p_service is null then t := join_queue_full(p_place, p_name, p_phone, p_party, p_mkt);
  else t := join_queue_service(p_place, p_name, p_phone, p_party, p_mkt, p_service); end if;
  return to_jsonb(t) || jsonb_build_object('secret', (select secret from ticket_secrets where ticket_id = t.id));
end $$;

drop function leave_queue(uuid);
create function leave_queue(p_ticket uuid, p_secret uuid) returns void
language sql security definer set search_path = public as $$
  update tickets set status = 'left'
  where id = p_ticket and status in ('waiting','called')
    and exists (select 1 from ticket_secrets s where s.ticket_id = p_ticket and s.secret = p_secret);
$$;

-- Every new booking gets a secret; public way to book returns it
create or replace function book_time(p_place bigint, p_starts timestamptz, p_service bigint, p_party int, p_name text, p_phone text, p_mkt boolean)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare b bookings; s uuid;
begin
  b := book_slot(p_place, p_starts, p_service, p_party, p_name, p_phone, p_mkt);
  insert into booking_secrets (booking_id) values (b.id) returning secret into s;
  return to_jsonb(b) || jsonb_build_object('secret', s);
end $$;

drop function cancel_booking(uuid);
create function cancel_booking(p_booking uuid, p_secret uuid) returns void
language sql security definer set search_path = public as $$
  update bookings set status = 'cancelled'
  where id = p_booking and status = 'booked'
    and exists (select 1 from booking_secrets s where s.booking_id = p_booking and s.secret = p_secret);
$$;

-- Check-in: the new ticket takes the booking's secret, so the customer's page can still leave the line
create or replace function desk_booking_action(p_place bigint, p_key text, p_booking uuid, p_action text)
returns bookings
language plpgsql security definer set search_path = public as $$
declare b bookings; c booking_contacts; t tickets; p places;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  select * into b from bookings where id = p_booking and place_id = p_place for update;
  if not found then raise exception 'No such booking'; end if;
  if p_action in ('no_show', 'cancel') and b.status <> 'booked' then raise exception 'Not bookable'; end if;
  if p_action = 'check_in' then
    if b.status <> 'booked' then raise exception 'Not bookable'; end if;
    select * into p from places where id = p_place;
    if (b.starts_at at time zone p.tz)::date <> (now() at time zone p.tz)::date then raise exception 'Not today'; end if;
    t := join_queue(p_place);
    update tickets set priority = true, service_name = b.service_name, mins = b.mins, party = b.party where id = t.id returning * into t;
    update ticket_secrets set secret = coalesce((select secret from booking_secrets where booking_id = b.id), secret) where ticket_id = t.id;
    select * into c from booking_contacts where booking_id = b.id;
    insert into ticket_contacts (ticket_id, phone, name, customer_id) values (t.id, c.phone, coalesce(c.name, ''), c.customer_id);
    update bookings set status = 'checked_in', ticket_id = t.id where id = b.id returning * into b;
  elsif p_action = 'no_show' then
    update bookings set status = 'no_show' where id = b.id returning * into b;
  elsif p_action = 'cancel' then
    update bookings set status = 'cancelled' where id = b.id returning * into b;
  else
    raise exception 'Unknown action';
  end if;
  return b;
end $$;

-- Only the secret-returning functions are public; the older ways in are internal now
revoke execute on function join_queue(bigint) from anon, authenticated, public;
revoke execute on function join_queue_with_phone(bigint, text) from anon, authenticated, public;
revoke execute on function join_queue_full(bigint, text, text, int, boolean) from anon, authenticated, public;
revoke execute on function join_queue_service(bigint, text, text, int, boolean, bigint) from anon, authenticated, public;
revoke execute on function book_slot(bigint, timestamptz, bigint, int, text, text, boolean) from anon, authenticated, public;
revoke all on function take_ticket, leave_queue, book_time, cancel_booking from public;
grant execute on function take_ticket, leave_queue, book_time, cancel_booking to anon, authenticated;
