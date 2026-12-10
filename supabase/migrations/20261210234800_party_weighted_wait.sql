-- Wait time counts people, not tickets: a party of 3 takes three services.
create or replace view place_waits with (security_invoker = true) as
select p.*,
       coalesce(sum(t.party) filter (where t.status = 'waiting'), 0)::int as waiting,
       (coalesce(sum(t.party) filter (where t.status = 'waiting'), 0) * p.avg_mins)::int as wait_mins
from places p left join tickets t on t.place_id = p.id and t.status in ('waiting','called')
group by p.id;
grant select on place_waits to anon, authenticated;
