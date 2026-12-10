-- Business side behind a simple PIN, customer records each business can re-market to.

-- Every place gets a PIN for its front desk. Demo default: 1234.
alter table place_keys add column pin text not null default '1234';

-- Party size is not personal, so it lives on the public ticket.
alter table tickets add column party int not null default 1 check (party between 1 and 8);

-- A business's own customers. Private: only reachable through the owner functions.
create table customers (
  id           uuid primary key default gen_random_uuid(),
  place_id     bigint not null references places(id) on delete cascade,
  name         text not null default '' check (char_length(name) <= 30),
  phone        text check (char_length(phone) <= 20),
  marketing_ok boolean not null default false,
  visits       int not null default 0,
  first_seen   timestamptz not null default now(),
  last_seen    timestamptz not null default now(),
  unique (place_id, phone)
);
alter table customers enable row level security;

alter table ticket_contacts alter column phone drop not null;
alter table ticket_contacts add column name text not null default '' check (char_length(name) <= 30);
alter table ticket_contacts add column customer_id uuid references customers(id) on delete set null;

-- PIN sign-in for the business side: returns the place's owner key.
create function business_login(p_place bigint, p_pin text) returns text
language sql security definer set search_path = public as $$
  select owner_key from place_keys where place_id = p_place and pin = p_pin;
$$;

-- Join with name, phone, party size and marketing consent. Saves or updates the customer record.
create function join_queue_full(p_place bigint, p_name text, p_phone text, p_party int, p_marketing_ok boolean)
returns tickets
language plpgsql security definer set search_path = public as $$
declare
  t tickets;
  clean_phone text := nullif(left(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), 20), '');
  clean_name text := left(trim(coalesce(p_name, '')), 30);
  cust uuid;
begin
  t := join_queue(p_place);
  update tickets set party = least(greatest(coalesce(p_party, 1), 1), 8) where id = t.id returning * into t;
  if clean_phone is not null then
    insert into customers (place_id, name, phone, marketing_ok, visits)
    values (p_place, clean_name, clean_phone, coalesce(p_marketing_ok, false), 1)
    on conflict (place_id, phone) do update
      set name = coalesce(nullif(excluded.name, ''), customers.name),
          marketing_ok = customers.marketing_ok or excluded.marketing_ok,
          visits = customers.visits + 1, last_seen = now()
    returning id into cust;
  elsif clean_name <> '' then
    insert into customers (place_id, name, marketing_ok, visits) values (p_place, clean_name, false, 1) returning id into cust;
  end if;
  insert into ticket_contacts (ticket_id, phone, name, customer_id) values (t.id, clean_phone, clean_name, cust);
  return t;
end $$;

-- Front desk queue, now with name and party size.
drop function desk_tickets(bigint, text);
create function desk_tickets(p_place bigint, p_key text)
returns table (id uuid, number int, status text, party int, created_at timestamptz, called_at timestamptz, name text, phone text)
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  return query select t.id, t.number, t.status, t.party, t.created_at, t.called_at, coalesce(c.name, ''), c.phone
    from tickets t left join ticket_contacts c on c.ticket_id = t.id
    where t.place_id = p_place and t.status in ('waiting','called') order by t.number;
end $$;

-- A business's customer list, for calling or messaging them later.
create function desk_customers(p_place bigint, p_key text)
returns setof customers
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  return query select * from customers where place_id = p_place order by last_seen desc;
end $$;

revoke all on function business_login, join_queue_full, desk_tickets, desk_customers from public;
grant execute on function business_login, join_queue_full, desk_tickets, desk_customers to anon, authenticated;
