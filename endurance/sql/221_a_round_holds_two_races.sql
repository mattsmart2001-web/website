-- ============================================================
-- 221 A round can hold two races
--
-- Season two runs a one-make sprint and a Gr.3 feature on the same day.
-- An event in this schema has always been a race rather than a weekend
-- (entries, results, qualifying, penalties, splits, ratings, live
-- timing and locking all hang off one), so a sprint is simply its own
-- event sharing a round number with its feature.
--
-- Everything here is additive and defaults to what happens today:
--
--   kind defaults to 'feature', so all eight season one rounds become
--   features, which is what they were.
--
--   points_system_id is null on every existing event, so they keep
--   scoring off the season's table exactly as before.
--
--   the unique constraint goes from (season, round) to (season, round,
--   kind), which is looser: every row that satisfied the old one
--   satisfies the new one.
--
--   the spec and lap-limit columns are nullable and empty.
--
-- Nothing in season one is read differently after this runs.
-- ============================================================

ALTER TABLE events
    ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'feature';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'events_kind_check') THEN
        ALTER TABLE events ADD CONSTRAINT events_kind_check
            CHECK (kind IN ('sprint', 'feature'));
    END IF;
END $$;

-- A sprint scores on its own table. Null means the season's, which is
-- every event that already exists.
ALTER TABLE events
    ADD COLUMN IF NOT EXISTS points_system_id uuid REFERENCES points_systems(id);

-- The one-make spec, published with the round. Sprint only; null on a
-- feature, where the car comes from the team or driver as it always has.
ALTER TABLE events ADD COLUMN IF NOT EXISTS spec_car        text;
ALTER TABLE events ADD COLUMN IF NOT EXISTS spec_max_power  int;
ALTER TABLE events ADD COLUMN IF NOT EXISTS spec_min_weight int;
ALTER TABLE events ADD COLUMN IF NOT EXISTS spec_max_pp     numeric(6,2);
ALTER TABLE events ADD COLUMN IF NOT EXISTS spec_tyres      text;

-- Le Mans and the Nurburgring run the sprint to a lap count rather than
-- a clock, because thirty minutes there is a handful of laps. duration
-- stays required and holds the expected running time, for the schedule.
ALTER TABLE events ADD COLUMN IF NOT EXISTS lap_limit int;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'events_lap_limit_check') THEN
        ALTER TABLE events ADD CONSTRAINT events_lap_limit_check
            CHECK (lap_limit IS NULL OR lap_limit > 0);
    END IF;
END $$;

COMMENT ON COLUMN events.kind IS
    'sprint or feature. A round is one of each, sharing a round number.';
COMMENT ON COLUMN events.points_system_id IS
    'Overrides the season points table for this event. Null uses the season''s.';
COMMENT ON COLUMN events.lap_limit IS
    'Race ends after this many laps rather than on the clock. Null means timed.';


-- ----- two races may now share a round -----
-- Dropped by lookup rather than by name, since the name depends on how
-- the table was created.
DO $$
DECLARE c text;
BEGIN
    SELECT con.conname INTO c
    FROM   pg_constraint con
    JOIN   pg_class rel ON rel.oid = con.conrelid
    WHERE  rel.relname = 'events'
      AND  con.contype = 'u'
      AND  (SELECT array_agg(att.attname::text ORDER BY att.attname::text)
            FROM unnest(con.conkey) k
            JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = k)
           = ARRAY['round', 'season_id']::text[];
    IF c IS NOT NULL THEN
        EXECUTE format('ALTER TABLE events DROP CONSTRAINT %I', c);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'events_season_round_kind_key') THEN
        ALTER TABLE events ADD CONSTRAINT events_season_round_kind_key
            UNIQUE (season_id, round, kind);
    END IF;
END $$;


-- ----- the sprint points table -----
-- Top ten on a sliding scale, then a point for every other classified
-- finisher, written out to 24 places so a big split never runs off the
-- end. Pole 2 and fastest lap 1, both decided in the sprint, and the
-- fastest lap point requires a finish here even though the feature's
-- does not.
INSERT INTO points_systems (name, points, pole_points, fastest_lap_points, finish_required_for_fl)
SELECT 'GTEC Sprint',
       (SELECT jsonb_agg(jsonb_build_object(
                   'position', p,
                   'points', CASE p
                       WHEN 1 THEN 12 WHEN 2 THEN 10 WHEN 3 THEN 8
                       WHEN 4 THEN 7  WHEN 5 THEN 6  WHEN 6 THEN 5
                       WHEN 7 THEN 4  WHEN 8 THEN 3  WHEN 9 THEN 2
                       ELSE 1 END) ORDER BY p)
        FROM generate_series(1, 24) AS p),
       2, 1, true
WHERE NOT EXISTS (SELECT 1 FROM points_systems WHERE name = 'GTEC Sprint');


-- ----- scoring reads the event's table first -----
CREATE OR REPLACE FUNCTION compute_event_points(p_event_id uuid)
RETURNS json AS $$
DECLARE
    v_season_id uuid;
    v_ps_id     uuid;
    v_ps        points_systems%ROWTYPE;
    r           record;
    pts         int;
    fl_bonus    int;
    pole_bonus  int;
BEGIN
    SELECT e.season_id, e.points_system_id INTO v_season_id, v_ps_id
    FROM   events e WHERE e.id = p_event_id;
    IF v_season_id IS NULL THEN
        RETURN json_build_object('error', 'Event not found');
    END IF;

    -- The event's own table when it has one, the season's otherwise. A
    -- sprint scores differently from the feature it shares a round with,
    -- and every season one event has none, so they are unaffected.
    SELECT ps.* INTO v_ps
    FROM   points_systems ps
    WHERE  ps.id = COALESCE(v_ps_id, (SELECT s.points_system_id FROM seasons s WHERE s.id = v_season_id));

    IF v_ps IS NULL THEN
        RETURN json_build_object('error', 'Season has no points system');
    END IF;

    -- Make sure every entry has a result row.
    INSERT INTO results (event_id, entry_id)
    SELECT en.event_id, en.id
    FROM   entries en
    LEFT   JOIN results res ON res.event_id = en.event_id AND res.entry_id = en.id
    WHERE  en.event_id = p_event_id
      AND  res.id IS NULL;

    -- Make sure every entry's driver has a result_drivers row.
    INSERT INTO result_drivers (result_id, driver_id, points_share)
    SELECT res.id, ed.driver_id, 1.0
    FROM   results res
    JOIN   entry_drivers ed ON ed.entry_id = res.entry_id
    LEFT   JOIN result_drivers rd ON rd.result_id = res.id AND rd.driver_id = ed.driver_id
    WHERE  res.event_id = p_event_id
      AND  rd.id IS NULL;

    -- Pole carries from qualifying.
    UPDATE result_drivers
       SET pole_point = false
     WHERE result_id IN (SELECT id FROM results WHERE event_id = p_event_id);

    UPDATE result_drivers
       SET pole_point = true
     WHERE id IN (
        SELECT rd.id
        FROM   result_drivers rd
        JOIN   results res ON res.id = rd.result_id
        JOIN   qualifying_results qr
          ON   qr.event_id  = res.event_id
         AND   qr.entry_id  = res.entry_id
         AND   qr.driver_id = rd.driver_id
        WHERE  res.event_id = p_event_id
          AND  qr.position  = 1
     );

    -- Per-driver points. DSQ / DNS / withdrawn → 0 points regardless
    -- of finish_position. Scaled by the entry's split.
    FOR r IN
        SELECT rd.id, rd.finish_position, rd.pole_point, rd.fastest_lap_point, rd.status,
               en.lobby_number
        FROM   result_drivers rd
        JOIN   results res ON res.id = rd.result_id
        JOIN   entries  en ON en.id  = res.entry_id
        WHERE  res.event_id = p_event_id
    LOOP
        IF r.status IN ('dsq', 'dns', 'withdrawn') THEN
            pts        := 0;
            fl_bonus   := 0;
            pole_bonus := 0;
        ELSE
            pts := COALESCE((
                SELECT (elem->>'points')::int
                FROM   jsonb_array_elements(v_ps.points) AS elem
                WHERE  (elem->>'position')::int = r.finish_position
            ), 0);

            fl_bonus := 0;
            IF r.fastest_lap_point THEN
                IF NOT v_ps.finish_required_for_fl
                   OR r.status IS NULL
                   OR r.status = 'classified' THEN
                    fl_bonus := v_ps.fastest_lap_points;
                END IF;
            END IF;

            pole_bonus := CASE WHEN r.pole_point THEN v_ps.pole_points ELSE 0 END;
        END IF;

        UPDATE result_drivers
           SET points_awarded = ROUND(pts * split_points_multiplier(r.lobby_number))::int
                               + ROUND(fl_bonus * split_points_multiplier(r.lobby_number))::int
                               + ROUND(pole_bonus * split_points_multiplier(r.lobby_number))::int
         WHERE id = r.id;
    END LOOP;

    -- Roll entry-level points from entry finish_position. DSQ entries
    -- (status dsq/dns/withdrawn) get 0 here too. Scaled by the entry's
    -- own split — same multiplier as its drivers.
    FOR r IN
        SELECT res.*, en.lobby_number
        FROM   results res
        JOIN   entries  en ON en.id = res.entry_id
        WHERE  res.event_id = p_event_id
    LOOP
        IF r.status IN ('dsq', 'dns', 'withdrawn') THEN
            pts := 0; fl_bonus := 0; pole_bonus := 0;
        ELSE
            pts := COALESCE((
                SELECT (elem->>'points')::int
                FROM   jsonb_array_elements(v_ps.points) AS elem
                WHERE  (elem->>'position')::int = r.finish_position
            ), 0);

            fl_bonus := 0;
            IF EXISTS (
                SELECT 1 FROM result_drivers rd
                WHERE  rd.result_id = r.id AND rd.fastest_lap_point
            ) THEN
                IF NOT v_ps.finish_required_for_fl OR r.status = 'classified' THEN
                    fl_bonus := v_ps.fastest_lap_points;
                END IF;
            END IF;

            pole_bonus := CASE WHEN EXISTS (
                SELECT 1 FROM result_drivers rd
                WHERE  rd.result_id = r.id AND rd.pole_point
            ) THEN v_ps.pole_points ELSE 0 END;
        END IF;

        UPDATE results
           SET points_awarded = ROUND(pts * split_points_multiplier(r.lobby_number))::int
                               + ROUND(fl_bonus * split_points_multiplier(r.lobby_number))::int
                               + ROUND(pole_bonus * split_points_multiplier(r.lobby_number))::int
         WHERE id = r.id;
    END LOOP;

    RETURN json_build_object('success', true, 'event_id', p_event_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;
