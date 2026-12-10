-- Front desk actions: re-alert or call out of order, mark done or no-show, edit settings. Need the owner key.

create function desk_alert(p_place bigint, p_key text, p_ticket uuid) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  update tickets set status = 'called', called_at = now()
  where id = p_ticket and place_id = p_place and status in ('waiting','called')
  returning * into t;
  return t;
end $$;

create function desk_done(p_place bigint, p_key text, p_ticket uuid) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  update tickets set status = 'served'
  where id = p_ticket and place_id = p_place and status in ('waiting','called')
  returning * into t;
  return t;
end $$;

create function desk_no_show(p_place bigint, p_key text, p_ticket uuid) returns tickets
language plpgsql security definer set search_path = public as $$
declare t tickets;
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  update tickets set status = 'left'
  where id = p_ticket and place_id = p_place and status in ('waiting','called')
  returning * into t;
  return t;
end $$;

create function desk_settings(p_place bigint, p_key text, p_name text, p_type text, p_avg_mins int, p_pin text) returns places
language plpgsql security definer set search_path = public as $$
declare p places; clean_name text := left(trim(coalesce(p_name, '')), 40);
begin
  if not exists (select 1 from place_keys where place_id = p_place and owner_key = p_key) then raise exception 'Wrong owner key'; end if;
  if clean_name = '' then raise exception 'Name required'; end if;
  update places set name = clean_name,
                    type = coalesce(nullif(trim(p_type), ''), type),
                    avg_mins = least(greatest(coalesce(p_avg_mins, avg_mins), 1), 60)
  where id = p_place returning * into p;
  if p_pin ~ '^[0-9]{4,8}$' then update place_keys set pin = p_pin where place_id = p_place; end if;
  return p;
end $$;

revoke all on function desk_alert, desk_done, desk_no_show, desk_settings from public;
grant execute on function desk_alert, desk_done, desk_no_show, desk_settings to anon, authenticated;
