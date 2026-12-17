-- Confidence tiers and their live record.
--
-- Place chance per runner from our published win chance (p_blend) with the
-- Harville formula, discounted for 2nd/3rd as Benter did (exponents 0.81 and
-- 0.65). Validated on our resulted races Dec 2026: every place-chance band
-- landed within ~2.5 points of the actual place rate (plain Harville
-- overstated short-priced runners by ~7 points).
-- Places paid (Australian rule): 8+ starters -> 3, 5-7 -> 2, 4 or fewer -> none.
--
-- Tiers (same thresholds as web/chances.js):
--   BANKER  win chance 40%+
--   STRONG  win chance 30-40%
--   PLACE   place chance 60%+ with win chance under 30%
--
-- The site reads public.edge_tier_record (anon can select; security_invoker
-- so the edge_runners read policy applies).

create or replace view public.edge_tier_runners with (security_invoker = true) as
with x as (
  select n.race_id, n.horse_name, n.p_blend, n.finish_pos, n.result_bsp, n.fair_price, r.meeting_date
  from public.edge_runners n join public.edge_races r using (race_id)
  where coalesce(n.scratched, 0) = 0 and n.p_blend is not null and n.finish_pos is not null and r.result_in = 1),
n0 as (
  select *, p_blend / sum(p_blend) over (partition by race_id) p, count(*) over (partition by race_id) fs from x),
n as (
  select *, power(p, 0.81) / sum(power(p, 0.81)) over (partition by race_id) q,
            power(p, 0.65) / sum(power(p, 0.65)) over (partition by race_id) s from n0),
p2 as (
  select i.race_id, i.horse_name, sum(j.p * i.q / (1 - j.q)) s2
  from n i join n j on j.race_id = i.race_id and j.horse_name <> i.horse_name group by 1, 2),
p3 as (
  select i.race_id, i.horse_name, sum(j.p * (k.q / (1 - j.q)) * (i.s / nullif(1 - j.s - k.s, 0))) s3
  from n i join n j on j.race_id = i.race_id and j.horse_name <> i.horse_name
           join n k on k.race_id = i.race_id and k.horse_name not in (i.horse_name, j.horse_name)
  where i.fs >= 8 group by 1, 2),
h as (
  select n.*, case when fs >= 8 then 3 when fs >= 5 then 2 end paid,
         case when fs >= 8 then n.p + coalesce(s2, 0) + coalesce(s3, 0) when fs >= 5 then n.p + coalesce(s2, 0) end place_p
  from n left join p2 using (race_id, horse_name) left join p3 using (race_id, horse_name))
select race_id, horse_name, meeting_date, p win_p, place_p, paid, finish_pos, result_bsp, fair_price,
       case when p >= 0.40 then 'BANKER' when p >= 0.30 then 'STRONG' when place_p >= 0.60 then 'PLACE' end tier
from h;

create or replace view public.edge_tier_record with (security_invoker = true) as
select tier,
       case tier when 'BANKER' then 1 when 'STRONG' then 2 else 3 end sort,
       count(*) n,
       sum((finish_pos = 1)::int) wins,
       sum((finish_pos <= paid)::int) places,
       round(100.0 * avg((finish_pos = 1)::int), 1) win_pct,
       round(100.0 * avg((finish_pos <= paid)::int), 1) place_pct,
       round((100 * avg(win_p))::numeric, 1) pred_win_pct,
       round((100 * avg(place_p))::numeric, 1) pred_place_pct,
       round(avg(result_bsp)::numeric, 2) avg_bsp,
       round((100 * avg(case when finish_pos = 1 then (result_bsp - 1) * 0.92 else -1 end) filter (where result_bsp > 1))::numeric, 1) roi_bsp_net,
       count(*) filter (where meeting_date >= (current_date - 30)::text) n_30d,
       sum((finish_pos = 1)::int) filter (where meeting_date >= (current_date - 30)::text) wins_30d,
       sum((finish_pos <= paid)::int) filter (where meeting_date >= (current_date - 30)::text) places_30d,
       min(meeting_date) first_date, max(meeting_date) last_date
from public.edge_tier_runners
where tier is not null and paid is not null
group by tier;

grant select on public.edge_tier_runners, public.edge_tier_record to anon, authenticated;

-- Races where we hold the complete field (exactly one winner, 80%+ of starters
-- stored). Use for any backtest on edge.runs: before 2025 the table holds only
-- the 1-3 runners per race that later appeared on our cards (survivorship).
create or replace view edge.clean_races as
select r.race_id
from edge.races r join edge.runs u using (race_id)
group by r.race_id, r.field_size
having count(*) >= 0.8 * max(coalesce(r.field_size, 99)) and sum((u.finish_pos = 1)::int) = 1;
