-- ============================================================
-- 229 Sprint lap limits at the long circuits
--
-- A thirty minute sprint is a sensible race at Spa or Watkins Glen.
-- At the Sarthe it is about two laps, and at the Nordschleife about
-- two as well, which makes the sprint a one lap dash after a warm up
-- rather than a race. Both were agreed as lap races instead:
--
--   Round 8,  Le Mans          6 laps
--   Round 10, Nurburgring      3 laps
--
-- duration_hours stays at 0.5 on both. It is what the schedule is
-- built from, not how long the laps actually take, so the feature
-- still starts at 12:00. The lap limit is what the race runs to.
--
-- Scoped to a season that is not active and has never raced, so this
-- cannot reach season one, and matched on round rather than on a name
-- so a renamed circuit does not slip past it.
-- ============================================================

UPDATE events e
SET    lap_limit = v.laps
FROM   (VALUES (8, 6), (10, 3)) AS v(round, laps)
WHERE  e.round = v.round
  AND  e.kind  = 'sprint'
  AND  EXISTS (
         SELECT 1 FROM seasons s
         WHERE  s.id = e.season_id
           AND  s.is_active IS NOT TRUE
           AND  NOT EXISTS (
                  SELECT 1 FROM events x
                  WHERE  x.season_id = s.id AND x.status = 'completed'))
  -- Belt and braces: only a round that actually holds a sprint and a
  -- feature, which is season two and nothing else.
  AND  paired_feature_event(e.id) IS NOT NULL;


-- ---------- check ----------
-- Every sprint in the season, with the two that now run to laps.
SELECT s.name AS season, e.round, e.circuit_name,
       e.duration_hours AS scheduled_length,
       COALESCE(e.lap_limit::text, 'timed') AS runs_to
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  e.kind = 'sprint'
ORDER  BY s.name, e.round;

-- And the feature still starts at 12:00 at both.
SELECT e.round, e.kind,
       to_char(e.starts_at AT TIME ZONE 'Europe/London', 'Dy DD Mon HH24:MI') AS london
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  e.round IN (8, 10)
  AND  s.is_active IS NOT TRUE
ORDER  BY e.round, e.kind;
