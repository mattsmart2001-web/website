-- ============================================================
-- 232 The window closes at the first race, not at the tick
--
-- is_team_window_open() said the window was shut whenever a season
-- was active. That was the same thing as "whenever a season is being
-- raced" right up until season two, which is now active and has not
-- turned a wheel: the calendar is published, applications are open,
-- and drivers cannot change the car they are about to race.
--
-- The thing the window protects is a season in progress. Nothing has
-- happened yet, so there is nothing to protect. It now closes on the
-- first result of the active season.
--
-- Behaviour, before and after:
--
--   no active season          open      open       (unchanged)
--   active, nothing raced     SHUT      OPEN       (the fix)
--   active, has raced         shut      shut       (unchanged)
--
-- Season one raced from the day it went active, so it would have
-- behaved identically throughout under either rule.
--
-- One function covers all of it: the driver's own manufacturer and
-- car (215), a team's marque and car (220), and joining a team (67,
-- 76, 126) all ask it.
-- ============================================================

CREATE OR REPLACE FUNCTION public.is_team_window_open()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT NOT EXISTS (
        SELECT 1
        FROM   public.seasons s
        WHERE  s.is_active
          AND  EXISTS (
                 SELECT 1
                 FROM   public.results r
                 JOIN   public.events  e ON e.id = r.event_id
                 WHERE  e.season_id = s.id)
    );
$$;

GRANT EXECUTE ON FUNCTION public.is_team_window_open() TO anon, authenticated;


-- ---------- check ----------
-- Open right now, because season two is active and unraced.
SELECT is_team_window_open() AS window_open_now;

-- Why: what the active season has done so far.
SELECT s.name AS active_season,
       (SELECT count(*) FROM results r
        JOIN   events e ON e.id = r.event_id
        WHERE  e.season_id = s.id) AS results_so_far
FROM   seasons s
WHERE  s.is_active;
