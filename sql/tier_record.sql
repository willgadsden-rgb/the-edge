-- Confidence tiers, Betfair place prices and their live record.
-- Applied to Supabase (VIC FORM) as migrations edge_tier_record_and_clean_races,
-- edge_bf_results and edge_bf_results_public_and_place_record. Kept here as the
-- source of truth.
--
-- Place chance: Harville with Benter's discount for 2nd and 3rd (q = p^0.81,
-- s = p^0.65, each normalised). Checked on our resulted races: every band within
-- about 2.5 points of the real place rate; plain Harville overstates favourites.
-- Places paid: 8+ starters 3, 5-7 starters 2, 4 or fewer none.
-- Tiers: BANKER win >= 40%, STRONG win 30-40%, PLACE place >= 60% and win < 30%.
-- Same maths as web/chances.js.

-- Betfair's own results (free monthly files), loaded by betfair_place.py.
create table if not exists public.edge_bf_results (
  market_id text not null,
  place_market_id text,
  meeting_date date not null,
  track text,
  race_no int,
  tab int,
  horse text,
  hkey text not null,
  win int,
  placed int,
  bsp double precision,
  place_bsp double precision,
  place_wap double precision,
  place_vol double precision,
  loaded_at timestamptz default now(),
  primary key (market_id, hkey)
);
create index if not exists bf_results_date_hkey on public.edge_bf_results (meeting_date, hkey);
alter table public.edge_bf_results enable row level security;
create policy "site can read" on public.edge_bf_results for select to anon, authenticated using (true);
grant select on public.edge_bf_results to anon, authenticated;

-- Horse key shared with model_v3.hkey / betfair_place.hkey.
create or replace function public.edge_hkey(s text) returns text language sql immutable set search_path = '' as
$$ select regexp_replace(regexp_replace(lower(coalesce(s, '')), '\(.*?\)', '', 'g'), '[^a-z0-9]', '', 'g') $$;

create or replace view public.edge_tier_runners with (security_invoker = true) as
with x as (
  select n.race_id, n.horse_name, n.p_blend, n.finish_pos, n.result_bsp, n.fair_price, r.meeting_date
  from public.edge_runners n join public.edge_races r using (race_id)
  where coalesce(n.scratched, 0) = 0 and n.p_blend is not null and n.finish_pos is not null and r.result_in = 1),
n0 as (select *, p_blend / sum(p_blend) over (partition by race_id) p, count(*) over (partition by race_id) fs from x),
n as (select *, power(p, 0.81) / sum(power(p, 0.81)) over (partition by race_id) q,
                power(p, 0.65) / sum(power(p, 0.65)) over (partition by race_id) s from n0),
p2 as (select i.race_id, i.horse_name, sum(j.p * i.q / (1 - j.q)) s2
  from n i join n j on j.race_id = i.race_id and j.horse_name <> i.horse_name group by 1, 2),
p3 as (select i.race_id, i.horse_name, sum(j.p * (k.q / (1 - j.q)) * (i.s / nullif(1 - j.s - k.s, 0))) s3
  from n i join n j on j.race_id = i.race_id and j.horse_name <> i.horse_name
           join n k on k.race_id = i.race_id and k.horse_name not in (i.horse_name, j.horse_name)
  where i.fs >= 8 group by 1, 2),
h as (select n.*, case when fs >= 8 then 3 when fs >= 5 then 2 end paid,
         case when fs >= 8 then n.p + coalesce(s2, 0) + coalesce(s3, 0) when fs >= 5 then n.p + coalesce(s2, 0) end place_p
  from n left join p2 using (race_id, horse_name) left join p3 using (race_id, horse_name))
select h.race_id, h.horse_name, h.meeting_date, h.p win_p, h.place_p, h.paid, h.finish_pos, h.result_bsp, h.fair_price,
       case when h.p >= 0.40 then 'BANKER' when h.p >= 0.30 then 'STRONG' when h.place_p >= 0.60 then 'PLACE' end tier,
       b.place_bsp, b.placed bf_placed
from h left join public.edge_bf_results b
  on b.meeting_date = h.meeting_date::date and b.hkey = public.edge_hkey(h.horse_name);

-- place_value_*: only runners whose place SP was at least 10% over our fair
-- place price (place_p * place_bsp >= 1.1): the bets the "Place: take $X+" rule
-- makes (web/chances.js PLACE_BUFFER).
create or replace view public.edge_tier_record with (security_invoker = true) as
with t as (
  select *, (finish_pos <= paid)::int pl,
         case when place_bsp > 1 then case when finish_pos <= paid then (place_bsp - 1) * 0.92 else -1 end end place_pnl
  from public.edge_tier_runners where tier is not null and paid is not null)
select tier, case tier when 'BANKER' then 1 when 'STRONG' then 2 else 3 end sort,
       count(*) n, sum((finish_pos = 1)::int) wins, sum(pl) places,
       round(100.0 * avg((finish_pos = 1)::int), 1) win_pct, round(100.0 * avg(pl), 1) place_pct,
       round((100 * avg(win_p))::numeric, 1) pred_win_pct, round((100 * avg(place_p))::numeric, 1) pred_place_pct,
       round(avg(result_bsp)::numeric, 2) avg_bsp,
       round((100 * avg(case when finish_pos = 1 then (result_bsp - 1) * 0.92 else -1 end) filter (where result_bsp > 1))::numeric, 1) roi_bsp_net,
       count(place_pnl) place_priced,
       round(avg(place_bsp) filter (where place_bsp > 1)::numeric, 2) avg_place_bsp,
       round((100 * avg(place_pnl))::numeric, 1) place_roi_net,
       count(place_pnl) filter (where place_p * place_bsp >= 1.1) place_value_n,
       round((100 * avg(place_pnl) filter (where place_p * place_bsp >= 1.1))::numeric, 1) place_value_roi,
       count(*) filter (where meeting_date >= (current_date - 30)::text) n_30d,
       sum((finish_pos = 1)::int) filter (where meeting_date >= (current_date - 30)::text) wins_30d,
       sum(pl) filter (where meeting_date >= (current_date - 30)::text) places_30d,
       min(meeting_date) first_date, max(meeting_date) last_date
from t group by tier;

grant select on public.edge_tier_runners, public.edge_tier_record to anon, authenticated;

-- Complete-field races for backtests (pre-2025 edge.runs stores only 1-3 runners a race).
create or replace view edge.clean_races as
select r.race_id from edge.races r join edge.runs u using (race_id)
group by r.race_id, r.field_size
having count(*) >= 0.8 * max(coalesce(r.field_size, 99)) and sum((u.finish_pos = 1)::int) = 1;
