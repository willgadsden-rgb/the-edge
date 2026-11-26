-- Backtest: does the model's price edge over the market actually make money?
-- Read-only. Reconstructs the model's win probability from the stored base_score
-- (softmax at the engine's BLEND_TEMPERATURE=8), compares it to the de-vigged
-- Betfair SP, buckets runners by how far the model out-rates the market, and
-- measures ROI betting at BSP net 8% commission. If higher overlay -> higher ROI
-- (monotonic, positive), there is a tunable value edge; if not, the conservative
-- market-anchored pricing (pricing_engine.calculate_blended_fair_prices, w=0.70)
-- is correctly suppressing phantom overlays.
--
-- Scope note: base_score is only stored on published races (from ~Aug 2026), so
-- this runs on that window. Re-run as history/base_score coverage grows. Add a
-- `and rn.result_bsp between 2 and 20` filter in `o` to restrict to backable odds.

with base as (
  select rn.race_id, rn.base_score, rn.result_bsp, rn.finish_pos
  from public.edge_runners rn
  join public.edge_races er using(race_id)
  where er.result_in = 1 and rn.base_score is not null
    and rn.result_bsp is not null and rn.result_bsp > 1
    and coalesce(rn.scratched,0) = 0
),
norm as (
  select *,
    exp(base_score/8.0) / sum(exp(base_score/8.0)) over (partition by race_id) as p_model,
    (1.0/result_bsp)   / sum(1.0/result_bsp)   over (partition by race_id) as p_market
  from base
),
o as ( select *, (p_model / nullif(p_market,0) - 1) as overlay from norm )
select
  case when overlay < 0    then '1: model < market'
       when overlay < 0.10 then '2: 0-10% over'
       when overlay < 0.25 then '3: 10-25% over'
       when overlay < 0.50 then '4: 25-50% over'
       else                     '5: 50%+ over' end as bucket,
  count(*)                                   as bets,
  count(*) filter (where finish_pos = 1)     as wins,
  round((100.0*count(*) filter (where finish_pos=1)/count(*))::numeric, 1) as win_pct,
  round(avg(result_bsp)::numeric, 2)         as avg_bsp,
  -- flat 1-unit bet at Betfair SP, 8% commission on winnings
  round((sum(case when finish_pos = 1 then (result_bsp-1)*0.92 else -1 end)
         / count(*))::numeric, 4)            as roi_at_bsp_net8
from o
group by 1
order by 1;


-- ============================================================================
-- FULL-HISTORY variant (2018 -> now). base_score is only stored for recent
-- races, so here we RECONSTRUCT each runner's pre-race ability from its prior
-- runs' Form King wfa_rating (recency weights 0.45/0.30/0.15/0.10 over the last
-- 4 rated runs, mirroring rating_engine.calculate_base_rating), with a class-par
-- fallback for debutants. Then the same softmax -> overlay -> ROI-at-BSP test.
-- Result (41,356 VIC bets, BSP $2-20, net 8% commission):
--   model < market  23,154 bets  +1.2%
--   0-10% over       3,734 bets  +0.5%
--   10-25% over      3,150 bets  +2.8%
--   25%+ over       11,318 bets  -4.7%
-- i.e. breakeven where model ~ market, losing where it most disagrees: no
-- exploitable value edge, and the market-anchored pricing is vindicated.
with field as (
  select ru.race_id, ru.horse_name, ru.bsp, ru.finish_pos, rc.race_date, rc.class_band
  from edge.runs ru join edge.races rc on rc.race_id = ru.race_id
  where rc.state='VIC' and ru.bsp is not null and ru.bsp > 1 and ru.finish_pos is not null
),
ability as (
  select f.*,
    coalesce(
      (select sum(q.wfa*q.w)/nullif(sum(q.w),0) from (
         select pr.wfa_rating wfa,
           (array[0.45,0.30,0.15,0.10])[row_number() over (order by prc.race_date desc, pr.race_id desc)] w
         from edge.runs pr join edge.races prc on prc.race_id=pr.race_id
         where pr.horse_name=f.horse_name and prc.race_date < f.race_date and pr.wfa_rating is not null
         order by prc.race_date desc, pr.race_id desc limit 4
       ) q),
      case when lower(coalesce(f.class_band,'')) like '%maiden%' or lower(coalesce(f.class_band,'')) like '%mdn%' then 58
           when lower(coalesce(f.class_band,'')) like '%group%' or lower(coalesce(f.class_band,'')) like '%listed%' or lower(coalesce(f.class_band,'')) like '%stakes%' then 78
           else 64 end
    ) as base_score
  from field f
),
norm as (
  select *,
    exp(base_score/8.0)/sum(exp(base_score/8.0)) over (partition by race_id) p_model,
    (1.0/bsp)/sum(1.0/bsp) over (partition by race_id) p_market
  from ability
),
o as (select *, p_model/nullif(p_market,0)-1 overlay from norm where bsp between 2 and 20)
select
  case when overlay < 0 then '1: model < market'
       when overlay < 0.10 then '2: 0-10% over'
       when overlay < 0.25 then '3: 10-25% over'
       else '4: 25%+ over' end bucket,
  count(*) bets, count(*) filter (where finish_pos=1) wins,
  round((100.0*count(*) filter (where finish_pos=1)/count(*))::numeric,1) win_pct,
  round(avg(bsp)::numeric,2) avg_bsp,
  round((sum(case when finish_pos=1 then (bsp-1)*0.92 else -1 end)/count(*))::numeric,4) roi_bsp_net8
from o group by 1 order by 1;
