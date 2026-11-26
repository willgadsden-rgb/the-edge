-- Backfill the website's published tables (public.edge_*) from the raw history
-- schema (edge.*), so Meeting Review can open every already-run VIC meeting -
-- not just the ~3 months the live harvest had published.
--
-- Why this exists
-- ---------------
-- publish.py only writes public.edge_* for meetings it pulls from Form King
-- (today's card + the --publish-window backfill, 5 credits each). The seeded
-- history (edge.*, back to 2018) was never published, so older meetings showed
-- nothing on the site. This rebuilds a "lite" published row for each historical
-- race straight from stored data - no Form King credits.
--
-- What a lite row has: finishing result, margin, SP/BSP and result_rating (the
-- run's Form King weightForAgeRating) for every runner, plus the race/meeting
-- shell and an approximate form_par. It does NOT fill the pre-race model price,
-- speed map, jockey/trainer overlays or last_runs - those need a live card and
-- are irrelevant for reviewing a race that has already been run.
--
-- Safe to re-run: every statement is scoped to VIC meetings not already on the
-- site and uses ON CONFLICT DO NOTHING, so it never touches a meeting the live
-- harvest published and never duplicates a row. result_rating is then kept in
-- step by publish.sync_result_ratings() on every harvest.
--
-- Run order is runners -> races -> meetings so the "not yet published" filter on
-- runners still sees the races as unpublished.

-- 1) Runners (one row per horse that ran), scored from the stored run.
INSERT INTO public.edge_runners
  (race_id, horse_name, saddlecloth, barrier, weight, jockey,
   finish_pos, margin, result_bsp, result_sp, result_rating, scratched, published_at)
SELECT ru.race_id, ru.horse_name, ru.runner_number, ru.barrier, ru.weight, ru.jockey,
       ru.finish_pos, ru.margin, ru.bsp, ru.sp, ru.wfa_rating, 0, now()::text
FROM edge.runs ru
JOIN edge.races r ON r.race_id = ru.race_id
WHERE r.state = 'VIC'
  AND NOT EXISTS (SELECT 1 FROM public.edge_races p WHERE p.race_id = r.race_id)
ON CONFLICT (race_id, horse_name) DO NOTHING;

-- 2) Races. form_par mirrors rating_engine.CLASS_PAR_BASELINE, extended to the
--    "Bm64"/"Mdn" abbreviations the stored class_band uses.
INSERT INTO public.edge_races
  (race_id, meeting_id, meeting_date, race_number, race_name, distance, class_name,
   form_par, field_size, result_in, published_at)
SELECT r.race_id, r.meeting_id, r.race_date, r.race_number, r.race_name, r.distance, r.class_band,
  CASE
   WHEN lower(coalesce(r.class_band,'')) LIKE '%group 1%' THEN 82
   WHEN lower(coalesce(r.class_band,'')) LIKE '%group 2%' THEN 80
   WHEN lower(coalesce(r.class_band,'')) LIKE '%group 3%' THEN 78
   WHEN lower(coalesce(r.class_band,'')) LIKE '%listed%' THEN 77
   WHEN lower(coalesce(r.class_band,'')) LIKE '%stakes%' THEN 77
   WHEN lower(coalesce(r.class_band,'')) LIKE '%bm84%' OR lower(coalesce(r.class_band,'')) LIKE '%benchmark 84%' THEN 74
   WHEN lower(coalesce(r.class_band,'')) LIKE '%open%' THEN 73
   WHEN lower(coalesce(r.class_band,'')) LIKE '%bm78%' OR lower(coalesce(r.class_band,'')) LIKE '%benchmark 78%' THEN 72
   WHEN lower(coalesce(r.class_band,'')) LIKE '%saturday%' OR lower(coalesce(r.class_band,'')) LIKE '%metro%' THEN 72
   WHEN lower(coalesce(r.class_band,'')) LIKE '%bm70%' OR lower(coalesce(r.class_band,'')) LIKE '%benchmark 70%' OR lower(coalesce(r.class_band,'')) LIKE '%midweek%' THEN 69
   WHEN lower(coalesce(r.class_band,'')) LIKE '%bm64%' OR lower(coalesce(r.class_band,'')) LIKE '%benchmark 64%' OR lower(coalesce(r.class_band,'')) LIKE '%provincial%' THEN 66
   WHEN lower(coalesce(r.class_band,'')) LIKE '%class 1%' OR lower(coalesce(r.class_band,'')) LIKE '%class 2%' THEN 63
   WHEN lower(coalesce(r.class_band,'')) LIKE '%bm58%' OR lower(coalesce(r.class_band,'')) LIKE '%benchmark 58%' OR lower(coalesce(r.class_band,'')) LIKE '%country%' THEN 62
   WHEN lower(coalesce(r.class_band,'')) LIKE '%maiden%' OR lower(coalesce(r.class_band,'')) LIKE '%mdn%' THEN 58
   ELSE 64 END,
  COALESCE(r.field_size, (SELECT count(*) FROM edge.runs ru WHERE ru.race_id = r.race_id)),
  1, now()::text
FROM edge.races r
WHERE r.state = 'VIC'
  AND NOT EXISTS (SELECT 1 FROM public.edge_races p WHERE p.race_id = r.race_id)
ON CONFLICT (race_id) DO NOTHING;

-- 3) Meetings (so the day appears in the Meeting Review list).
INSERT INTO public.edge_meetings
  (meeting_id, meeting_date, track, state, going, rail, penetrometer, rainfall, race_count, published_at)
SELECT h.meeting_id, h.meeting_date, h.track, h.state, h.going, h.rail, h.penetrometer, h.rainfall,
  (SELECT count(*) FROM edge.races r WHERE r.meeting_id = h.meeting_id), now()::text
FROM edge.meetings h
WHERE h.state = 'VIC'
  AND NOT EXISTS (SELECT 1 FROM public.edge_meetings p WHERE p.meeting_id = h.meeting_id)
ON CONFLICT (meeting_id) DO NOTHING;
