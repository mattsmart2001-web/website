-- ============================================================
-- 233 The window closes when the splits go out
--
-- 232 moved the manufacturer and car window from "a season is
-- active" to "the active season has a result". That was the right
-- direction but it runs one step too long: the splits for round one
-- go out days before the race, and the moment a driver can see which
-- split they are in is the moment the field is set. Changing the car
-- after that changes a lobby that has already been published.
--
-- So the window now closes when the splits are notified, which is
-- also the point everything else in the season already treats as
-- final: lobby room codes unlock on it (101), hosts get their early
-- access from it (102), and the absence deadline is measured from it
-- (148). events.splits_notified_at is the stamp, set by
-- notify_lobby_assignments.
--
-- The result test from 232 stays as a backstop. If a round is ever
-- run without the notify button being pressed, racing still shuts
-- the window.
--
-- Behaviour, before and after:
--
--   no active season                open    open    (unchanged)
--   active, nothing notified        open    open    (unchanged)
--   active, round one notified      OPEN    SHUT    (the change)
--   active, has raced               shut    shut    (unchanged)
--
-- Season one is untouched either way: it is not the active season,
-- and it has both notifications and results throughout.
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
          AND  (
                 -- The splits for a race have gone out.
                 EXISTS (
                   SELECT 1
                   FROM   public.events e
                   WHERE  e.season_id = s.id
                     AND  e.splits_notified_at IS NOT NULL)
                 -- Or a race has happened regardless.
                 OR EXISTS (
                   SELECT 1
                   FROM   public.results r
                   JOIN   public.events  e ON e.id = r.event_id
                   WHERE  e.season_id = s.id)
               )
    );
$$;

COMMENT ON FUNCTION public.is_team_window_open() IS
    'Can a driver or team still change manufacturer and car. Open until the active season notifies the splits for its first race, or races without notifying them. Asked by 215 (driver car), 220 (team marque) and 67/76/126 (joining a team).';

GRANT EXECUTE ON FUNCTION public.is_team_window_open() TO anon, authenticated;


-- ---------- check ----------
-- Open right now: season two is active, unnotified and unraced.
SELECT is_team_window_open() AS window_open_now;

-- Why: what the active season has done so far.
SELECT s.name AS active_season,
       (SELECT count(*) FROM events e
        WHERE  e.season_id = s.id
          AND  e.splits_notified_at IS NOT NULL) AS races_notified,
       (SELECT count(*) FROM results r
        JOIN   events e ON e.id = r.event_id
        WHERE  e.season_id = s.id)               AS results_so_far
FROM   seasons s
WHERE  s.is_active;

-- And the first race to notify, once one has, is what shuts it.
SELECT e.round, e.kind, e.name,
       to_char(e.splits_notified_at AT TIME ZONE 'Europe/London',
               'Dy DD Mon HH24:MI') AS splits_went_out
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  s.is_active
  AND  e.splits_notified_at IS NOT NULL
ORDER  BY e.splits_notified_at
LIMIT  1;
