-- Businesses list themselves; customers can leave a phone number for the front desk.

-- Sign up a place. Returns its id and the private owner key for the front desk.
create function create_place(p_name text, p_type text, p_lat double precision, p_lng double precision, p_address text, p_avg_mins int)
returns table (id bigint, owner_key text)
language plpgsql security definer set search_path = public as $$
declare new_id bigint;
begin
  if coalesce(trim(p_name), '') = '' then raise exception 'Name required'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then raise exception 'Location required'; end if;
  insert into places (name, type, lat, lng, address, avg_mins)
  values (left(trim(p_name), 40), coalesce(nullif(p_type, ''), 'Other'), p_lat, p_lng, left(coalesce(p_address, ''), 80), least(greatest(coalesce(p_avg_mins, 6), 1), 60))
  returning places.id into new_id;
  insert into place_keys (place_id) values (new_id);
  return query select k.place_id, k.owner_key from place_keys k where k.place_id = new_id;
end $$;

-- Phone numbers live apart from tickets: the public can read tickets, never these.
create table ticket_contacts (
  ticket_id uuid primary key references tickets(id) on delete cascade,
  phone     text not null check (char_length(phone) <= 20)
);
alter table ticket_contacts enable row level security;

create function join_queue_with_phone(p_place bigint, p_phone text) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets; clean text := left(regexp_replace(coalesce(p_phone, ''), '[^0-9+ ]', '', 'g'), 20);
begin
  t := join_queue(p_place);
  if clean <> '' then insert into ticket_contacts values (t.id, clean); end if;
  return t;
end $$;

-- Front desk view of its own queue, with phone numbers. Needs the owner key.
create function desk_tickets(p_place bigint, p_key text)
returns table (id uuid, number int, status text, created_at timestamptz, phone text)
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  return query select t.id, t.number, t.status, t.created_at, c.phone
    from tickets t left join ticket_contacts c on c.ticket_id = t.id
    where t.place_id = p_place and t.status in ('waiting','called') order by t.number;
end $$;

revoke all on function create_place, join_queue_with_phone, desk_tickets from public;
grant execute on function create_place, join_queue_with_phone, desk_tickets to anon, authenticated;
