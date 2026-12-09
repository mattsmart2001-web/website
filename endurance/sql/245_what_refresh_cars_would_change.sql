-- ============================================================
-- 245 What Refresh Cars would change, before you press it
--
-- 244 closed the team half: a team's marque now carries into any
-- unraced season's registration. The free agent half is still open,
-- and cannot be closed the same way.
--
-- A free agent's driver record IS the source for their solo entry.
-- There is no registration in between to follow. 215 lets them change
-- marque and car from their own profile while the window is open, and
-- pre-season that is exactly what people do. An entry created before
-- the change keeps the old car.
--
-- The obvious move is a trigger making the entry follow, and it is the
-- wrong move. It would fire inside the driver's own profile save, and
-- 68 refuses any write to an entry on a locked event, 224's mirror
-- fires on top of it, and entries_mfr_lock runs underneath. A driver
-- would be unable to save their profile because of an event they have
-- never heard of. Writing to a round from a profile page is not worth
-- that.
--
-- The real failure was never that pressing Refresh Cars is hard. It is
-- that nothing said it was needed. Today's McLaren sat on a grid
-- looking entirely deliberate, and the only thing that would have
-- caught it was somebody noticing the car was wrong, which is what
-- eventually happened, mid-session, by eye.
--
-- So this is the preview: every entry on a round whose car disagrees
-- with its source, team and solo alike, with what it would become.
-- Exactly the set 242's Refresh Cars would rewrite. Admin shows it on
-- the Entries panel, so the answer arrives before the race instead of
-- during it.
--
-- Read-only, and resolves a feature to its sprint the same way 242
-- does, so either race of a round gives the round's answer.
-- ============================================================


CREATE OR REPLACE FUNCTION public.entry_car_drift(p_event_id uuid)
RETURNS TABLE (
    who       text,
    source    text,
    on_entry  text,
    should_be text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    WITH ev AS (
        SELECT e.id, e.season_id
        FROM   events e
        WHERE  e.id = COALESCE(paired_sprint_event(p_event_id), p_event_id)
          AND  NOT COALESCE(e.is_locked, false)
    ),
    -- Team entries follow the team's registration for the season.
    team_rows AS (
        SELECT COALESCE(t.name, 'Unnamed team')         AS who,
               'team'::text                             AS source,
               en.car_model                             AS on_entry,
               COALESCE(NULLIF(btrim(mc.name),    ''),
                        NULLIF(btrim(m.car_name), ''),
                        NULLIF(btrim(m.name),     ''),
                        'TBC')                          AS should_be
        FROM   ev
        JOIN   entries en      ON en.event_id = ev.id AND en.team_id IS NOT NULL
        JOIN   team_seasons ts ON ts.team_id  = en.team_id
                              AND ts.season_id = ev.season_id
        LEFT   JOIN teams             t  ON t.id  = en.team_id
        LEFT   JOIN manufacturer_cars mc ON mc.id = ts.car_id
        LEFT   JOIN manufacturers     m  ON m.id  = ts.manufacturer_id
    ),
    -- Solo entries follow the driver. DISTINCT ON keeps it one row per
    -- entry; a solo entry holds one driver by construction.
    solo_rows AS (
        SELECT DISTINCT ON (en.id)
               d.display_name                           AS who,
               'free agent'::text                       AS source,
               en.car_model                             AS on_entry,
               COALESCE(NULLIF(btrim(mc.name),    ''),
                        NULLIF(btrim(m.car_name), ''),
                        NULLIF(btrim(m.name),     ''),
                        'TBC')                          AS should_be
        FROM   ev
        JOIN   entries en       ON en.event_id = ev.id AND en.team_id IS NULL
        JOIN   entry_drivers ed ON ed.entry_id = en.id
        JOIN   drivers d        ON d.id        = ed.driver_id
        LEFT   JOIN manufacturer_cars mc ON mc.id = d.car_id
        LEFT   JOIN manufacturers     m  ON m.id  = d.current_manufacturer_id
        ORDER  BY en.id, ed.driver_id
    )
    SELECT * FROM (
        SELECT * FROM team_rows
        UNION ALL
        SELECT * FROM solo_rows
    ) q
    -- Only the ones that would actually change. A driver with no
    -- manufacturer already reads TBC and would be rewritten to TBC, so
    -- they do not appear here: entries_without_a_car names them
    -- instead, because that is a different job with a different fix.
    WHERE  q.on_entry IS DISTINCT FROM q.should_be
    ORDER  BY q.source, q.who;
$$;

GRANT EXECUTE ON FUNCTION public.entry_car_drift(uuid) TO authenticated;


-- ---------- check ----------
-- Every unraced round, and how many of its cars disagree with their
-- source. All zero is the state to be in before a race.
SELECT e.round, e.kind, e.name,
       (SELECT COUNT(*) FROM public.entry_car_drift(e.id)) AS would_change
FROM   events e
WHERE  e.kind = 'sprint'
  AND  NOT COALESCE(e.is_locked, false)
ORDER  BY e.round;
