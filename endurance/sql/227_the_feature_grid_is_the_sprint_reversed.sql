-- ============================================================
-- 227 The feature grid is the sprint reversed
--
-- The sprint sets the feature grid. Win the sprint and you start the
-- feature last; finish the sprint last and you start the feature
-- first. Each split is its own race, so each split is reversed on its
-- own.
--
-- The reverse applies to the drivers who were classified. Anyone who
-- did not finish, and anyone who did not turn up, starts at the back:
--
--   1. classified finishers, in reverse finishing order
--   2. then DNF and DSQ, most laps first
--   3. then anyone with no sprint result at all
--
-- A literal full reverse would hand pole to whoever crashed out on lap
-- one, which is an invitation to park it. This keeps the reverse doing
-- what it is for, which is mixing up the order of the people who
-- raced, without paying anyone for not racing.
--
-- The order lives on the feature's own entries, in grid_position. It
-- deliberately does NOT go in qualifying_results: a row there would
-- read as a pole somewhere else, and there is no feature pole in
-- season two.
--
-- Season one has no sprints, so no round in it has a pairing and
-- nothing it holds is touched.
-- ============================================================

ALTER TABLE entries ADD COLUMN IF NOT EXISTS grid_position int;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'entries_grid_position_positive'
    ) THEN
        ALTER TABLE entries ADD CONSTRAINT entries_grid_position_positive
            CHECK (grid_position IS NULL OR grid_position > 0);
    END IF;
END
$$;

COMMENT ON COLUMN entries.grid_position IS
    'Starting slot within the split. Set on a feature from the reversed sprint result by set_feature_grid(). Null everywhere else.';


CREATE OR REPLACE FUNCTION set_feature_grid(p_sprint_event_id uuid)
RETURNS json AS $$
DECLARE
    v_feature uuid;
    v_locked  boolean;
    v_placed  int := 0;
BEGIN
    v_feature := paired_feature_event(p_sprint_event_id);
    IF v_feature IS NULL THEN
        RETURN json_build_object('skipped', 'no paired feature');
    END IF;

    SELECT is_locked INTO v_locked FROM events WHERE id = v_feature;
    IF v_locked THEN
        RETURN json_build_object('skipped', 'feature is locked');
    END IF;

    -- Clear first, so a car that has since been withdrawn from the
    -- feature does not keep a slot from an earlier run.
    UPDATE entries SET grid_position = NULL WHERE event_id = v_feature;

    WITH ordered AS (
        SELECT f.id,
               row_number() OVER (
                   PARTITION BY COALESCE(f.lobby_number, 0)
                   ORDER BY
                       -- the three bands: raced, did not finish, did not run
                       CASE
                           WHEN sr.finish_position IS NOT NULL
                            AND COALESCE(sr.status::text, 'classified') = 'classified' THEN 1
                           WHEN sr.id IS NOT NULL                                      THEN 2
                           ELSE                                                             3
                       END,
                       -- within band 1 the order is reversed: last becomes first
                       CASE
                           WHEN sr.finish_position IS NOT NULL
                            AND COALESCE(sr.status::text, 'classified') = 'classified'
                           THEN -sr.finish_position
                       END,
                       -- within band 2 the one who got furthest starts ahead
                       COALESCE(sr.laps_completed, 0) DESC,
                       -- and a stable tiebreak so repeat runs agree
                       f.car_number
               ) AS slot
        FROM   entries f
        LEFT   JOIN entries s  ON s.event_id  = p_sprint_event_id
                              AND s.car_number = f.car_number
        LEFT   JOIN results sr ON sr.event_id = p_sprint_event_id
                              AND sr.entry_id = s.id
        WHERE  f.event_id = v_feature
          AND  f.status   = 'confirmed'
    )
    UPDATE entries f
    SET    grid_position = o.slot
    FROM   ordered o
    WHERE  f.id = o.id;

    GET DIAGNOSTICS v_placed = ROW_COUNT;

    RETURN json_build_object(
        'feature_event_id', v_feature,
        'placed', v_placed);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- ---------- keeping it current ----------
-- The grid follows the sprint result, so it is rebuilt whenever that
-- result changes rather than waiting to be asked for. Statement level,
-- so entering a whole classification rebuilds the grid once.
--
-- No recursion: this writes to the feature's entries, and the entries
-- mirror from 224 only acts on a sprint's rows.
CREATE OR REPLACE FUNCTION results_set_feature_grid()
RETURNS trigger AS $$
DECLARE
    v_event uuid;
BEGIN
    IF pg_trigger_depth() > 1 THEN
        RETURN NULL;
    END IF;

    FOR v_event IN
        SELECT DISTINCT r.event_id
        FROM   changed_rows r
        JOIN   events ev ON ev.id = r.event_id
        WHERE  ev.kind = 'sprint'
    LOOP
        PERFORM set_feature_grid(v_event);
    END LOOP;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS gtec_results_feature_grid_ins ON results;
CREATE TRIGGER gtec_results_feature_grid_ins
    AFTER INSERT ON results
    REFERENCING NEW TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION results_set_feature_grid();

DROP TRIGGER IF EXISTS gtec_results_feature_grid_upd ON results;
CREATE TRIGGER gtec_results_feature_grid_upd
    AFTER UPDATE ON results
    REFERENCING NEW TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION results_set_feature_grid();

DROP TRIGGER IF EXISTS gtec_results_feature_grid_del ON results;
CREATE TRIGGER gtec_results_feature_grid_del
    AFTER DELETE ON results
    REFERENCING OLD TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION results_set_feature_grid();


GRANT EXECUTE ON FUNCTION set_feature_grid(uuid) TO authenticated;


-- ---------- check ----------
-- The column is there and nothing holds a slot yet.
SELECT count(*) AS entries_with_a_grid_slot
FROM   entries WHERE grid_position IS NOT NULL;

-- Season one is untouched: no sprints, so no pairings.
SELECT s.name AS season,
       count(*) FILTER (WHERE e.kind = 'sprint') AS sprints
FROM   events e
JOIN   seasons s ON s.id = e.season_id
GROUP  BY s.name
ORDER  BY s.name;
