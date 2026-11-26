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
