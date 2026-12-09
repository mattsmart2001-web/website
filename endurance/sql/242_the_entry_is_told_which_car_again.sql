-- ============================================================
-- 242 The entry is told which car, again
--
-- An entry carries the car as a snapshot. 212 made that deliberate:
-- the entry is the only thing that knows what was actually driven, so
-- live timing, results and the record all read en.car_model first and
-- only fall back to the manufacturer when the entry carries a bare
-- marque or 'TBC'. For a round that has been raced that is exactly
-- right and must never change.
--
-- For a round that has NOT been raced it is a liability, because the
-- snapshot is written once, at registration, and never again:
--
--   * Register All Drivers only INSERTS. candidateTeams filters out
--     any team that already has an entry and solo drivers are filtered
--     by enteredDriverIds, so pressing it a second time is a no-op. It
--     cannot correct a row it has already created.
--   * Everything upstream of the snapshot can move afterwards. A team
--     switches manufacturer for the season, a team picks a different
--     Gr.3 car, a driver joins or leaves, a free agent changes marque.
--     None of that reaches an entry that already exists.
--
-- So a team that registered as McLaren and later moved to AMG keeps
-- '650S GT3 '15' on its entry. The profile says AMG, the team page
-- says AMG, and live timing says McLaren, because live timing is the
-- one place reading the snapshot. 217 already folded a bare marque and
-- 'TBC' into the fallback, but a stale REAL car name has nothing to
-- fall back to: it looks like a deliberate choice, and wins.
--
-- This adds the missing half of the registration: a refresh that
-- rewrites the snapshot on an unraced round from what is true now.
--
-- Where the truth lives:
--   * a team entry  -> team_seasons for that season. Its car if it has
--     picked one, else the manufacturer's nominated car, else the
--     marque. 211's trigger already guarantees that car belongs to
--     that manufacturer, so the pick can be trusted.
--   * a solo entry  -> the driver. Same precedence, same reason.
--
-- What it will not do:
--   * touch a locked round. 68's trigger would refuse the write; this
--     says why rather than failing on a constraint. Season one, and
--     every round already signed off, are untouchable.
--   * invent a manufacturer. A driver with none still reads 'TBC',
--     which is the honest answer and the thing to fix on the driver.
--   * write a row that is already correct, so the counts it reports
--     are the real number of corrections and the mirror does the least
--     work it can.
--
-- A round is entered once, on the sprint, and the feature follows
-- (224). A feature handed in here is therefore redirected to its
-- sprint, and 224's mirror carries the corrected cars across. Run it
-- on either race of a round and the whole round comes out right.
-- ============================================================


CREATE OR REPLACE FUNCTION public.refresh_entry_cars(p_event_id uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_event   uuid;
    v_sprint  uuid;
    v_season  uuid;
    v_locked  boolean;
    v_teams   int   := 0;
    v_solos   int   := 0;
    v_tchg    jsonb := '[]'::jsonb;
    v_schg    jsonb := '[]'::jsonb;
BEGIN
    IF NOT has_role('admin') THEN
        RAISE EXCEPTION 'Only an admin can refresh the cars on a grid.';
    END IF;

    v_sprint := paired_sprint_event(p_event_id);
    v_event  := COALESCE(v_sprint, p_event_id);

    SELECT e.season_id, e.is_locked
      INTO v_season, v_locked
    FROM   events e
    WHERE  e.id = v_event;

    IF v_season IS NULL THEN
        RAISE EXCEPTION 'No such event (%).', p_event_id;
    END IF;

    IF v_locked THEN
        RETURN json_build_object(
            'event_id', v_event,
            'skipped',  'the round is locked, so its entries are the record');
    END IF;

    -- ---------- team entries ----------
    -- want is read before the update, so w.was is the old car and the
    -- RETURNING list can report both sides of each correction.
    WITH want AS (
        SELECT en.id,
               t.name       AS who,
               en.car_model AS was,
               COALESCE(NULLIF(btrim(mc.name),    ''),
                        NULLIF(btrim(m.car_name), ''),
                        NULLIF(btrim(m.name),     ''),
                        'TBC')          AS wants,
               ts.manufacturer_id       AS wants_mfr
        FROM   entries en
        JOIN   team_seasons ts
               ON  ts.team_id   = en.team_id
               AND ts.season_id = v_season
        LEFT   JOIN teams             t  ON t.id  = en.team_id
        LEFT   JOIN manufacturer_cars mc ON mc.id = ts.car_id
        LEFT   JOIN manufacturers     m  ON m.id  = ts.manufacturer_id
        WHERE  en.event_id = v_event
          AND  en.team_id IS NOT NULL
    ),
    hit AS (
        UPDATE entries e
        SET    car_model       = w.wants,
               manufacturer_id = w.wants_mfr
        FROM   want w
        WHERE  e.id = w.id
          AND  (e.car_model       IS DISTINCT FROM w.wants
             OR e.manufacturer_id IS DISTINCT FROM w.wants_mfr)
        RETURNING w.who, w.was, w.wants
    )
    SELECT count(*),
           COALESCE(jsonb_agg(jsonb_build_object(
               'kind', 'team', 'who', hit.who,
               'was',  hit.was, 'now', hit.wants)), '[]'::jsonb)
      INTO v_teams, v_tchg
    FROM   hit;

    -- ---------- solo entries ----------
    -- DISTINCT ON keeps it one row per entry. A solo entry holds one
    -- driver by construction; if one ever held two, this picks the
    -- same one every time rather than whichever the planner found.
    WITH want AS (
        SELECT DISTINCT ON (en.id)
               en.id,
               d.display_name AS who,
               en.car_model   AS was,
               COALESCE(NULLIF(btrim(mc.name),    ''),
                        NULLIF(btrim(m.car_name), ''),
                        NULLIF(btrim(m.name),     ''),
                        'TBC')             AS wants,
               d.current_manufacturer_id   AS wants_mfr
        FROM   entries en
        JOIN   entry_drivers ed ON ed.entry_id = en.id
        JOIN   drivers       d  ON d.id        = ed.driver_id
        LEFT   JOIN manufacturer_cars mc ON mc.id = d.car_id
        LEFT   JOIN manufacturers     m  ON m.id  = d.current_manufacturer_id
        WHERE  en.event_id = v_event
          AND  en.team_id IS NULL
        ORDER  BY en.id, ed.driver_id
    ),
    hit AS (
        UPDATE entries e
        SET    car_model       = w.wants,
               manufacturer_id = w.wants_mfr
        FROM   want w
        WHERE  e.id = w.id
          AND  (e.car_model       IS DISTINCT FROM w.wants
             OR e.manufacturer_id IS DISTINCT FROM w.wants_mfr)
        RETURNING w.who, w.was, w.wants
    )
    SELECT count(*),
           COALESCE(jsonb_agg(jsonb_build_object(
               'kind', 'solo', 'who', hit.who,
               'was',  hit.was, 'now', hit.wants)), '[]'::jsonb)
      INTO v_solos, v_schg
    FROM   hit;

    RETURN json_build_object(
        'event_id',      v_event,
        'was_a_feature', v_sprint IS NOT NULL,
        'teams_changed', v_teams,
        'solos_changed', v_solos,
        'changes',       (v_tchg || v_schg));
END;
$$;

GRANT EXECUTE ON FUNCTION public.refresh_entry_cars(uuid) TO authenticated;


-- ---------- what is still wrong, and why ----------
-- The refresh cannot fix a driver who has no manufacturer: there is
-- nothing to copy. This names them, per event, so the gap is visible
-- before a race rather than as a blank column during one.
CREATE OR REPLACE FUNCTION public.entries_without_a_car(p_event_id uuid)
RETURNS TABLE (
    driver_id    uuid,
    display_name text,
    team_name    text,
    car_model    text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
    SELECT d.id, d.display_name, t.name, en.car_model
    FROM   entries      en
    JOIN   entry_drivers ed ON ed.entry_id = en.id
    JOIN   drivers       d  ON d.id        = ed.driver_id
    LEFT   JOIN teams    t  ON t.id        = en.team_id
    WHERE  en.event_id = COALESCE(paired_sprint_event(p_event_id), p_event_id)
      AND  d.current_manufacturer_id IS NULL
      AND  (en.team_id IS NULL OR NOT EXISTS (
              SELECT 1 FROM team_seasons ts
              JOIN   events ev ON ev.id = en.event_id
              WHERE  ts.team_id   = en.team_id
                AND  ts.season_id = ev.season_id
                AND  ts.manufacturer_id IS NOT NULL))
    ORDER  BY d.display_name;
$$;

GRANT EXECUTE ON FUNCTION public.entries_without_a_car(uuid) TO authenticated;
