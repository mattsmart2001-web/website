-- ============================================================
-- 223 Take the em dash out of the sprint event names
--
-- The paired round creator in admin was naming the sprint
-- "Round 1 Spa Francorchamps — Sprint" with an em dash. The house
-- separator is the middot. Admin has been fixed, so this only has to
-- tidy up the rounds that were already entered.
--
-- Scoped to seasons that are not active and have never raced, so this
-- can only ever reach a season still being drafted. Season one cannot
-- be touched by it: every one of its events is completed.
-- ============================================================

UPDATE events e
SET    name = replace(e.name, ' — Sprint', ' · Sprint')
WHERE  e.name LIKE '% — Sprint'
  AND  EXISTS (
         SELECT 1 FROM seasons s
         WHERE  s.id = e.season_id
           AND  s.is_active IS NOT TRUE
       )
  AND  NOT EXISTS (
         SELECT 1 FROM events x
         WHERE  x.season_id = e.season_id
           AND  x.status = 'completed'
       );

-- Check: nothing left with an em dash, and season one untouched.
SELECT s.name AS season, e.round, e.kind, e.name
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  e.kind = 'sprint'
ORDER  BY s.name, e.round;
