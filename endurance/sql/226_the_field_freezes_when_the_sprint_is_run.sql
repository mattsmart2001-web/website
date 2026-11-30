-- ============================================================
-- 226 The field freezes when the sprint has been run
--
-- 224 keeps the feature's field in step with the sprint's, which is
-- right up to the moment the sprint is run. After that the two races
-- can legitimately differ: a driver races the sprint and then drops
-- out before the feature, and that has to be recorded against the
-- feature alone. Changing it on the sprint would rewrite a race that
-- has already happened.
--
-- 224 stopped mirroring once the sprint was locked, which worked but
-- leaned on somebody remembering to lock it on the night. This moves
-- the line to something that happens by itself: the first sprint
-- result freezes the feature's field.
--
-- From then on the feature's entries are admin's to edit and nothing
-- overwrites them. The Sync Field button can still force a copy for
-- the case where the two have drifted and the sprint is right, but it
-- now has to be asked for deliberately.
-- ============================================================

-- The signature changes, so the old one goes first. Dropping it also
-- drops nothing else: the triggers resolve the name when they run.
DROP FUNCTION IF EXISTS sync_round_entries(uuid);

CREATE OR REPLACE FUNCTION sync_round_entries(
    p_sprint_event_id uuid,
    p_force           boolean DEFAULT false)
RETURNS json AS $$
DECLARE
    v_feature uuid;
    v_locked  boolean;
    v_added   int := 0;
    v_updated int := 0;
    v_removed int := 0;
BEGIN
    v_feature := paired_feature_event(p_sprint_event_id);
    IF v_feature IS NULL THEN
        RETURN json_build_object('skipped', 'no paired feature');
    END IF;

    SELECT is_locked INTO v_locked FROM events WHERE id = v_feature;
    IF v_locked THEN
        -- A locked feature has been raced and signed off. Never reach
        -- into it, and never fail the sprint's write because of it.
        RETURN json_build_object('skipped', 'feature is locked');
    END IF;

    -- The freeze. Once the sprint has a result the two races are
    -- separate things, so the feature's field stops following along.
    IF NOT p_force AND EXISTS (
        SELECT 1 FROM results WHERE event_id = p_sprint_event_id
    ) THEN
        RETURN json_build_object('skipped', 'sprint has been run');
    END IF;

    -- 1. Drop feature entries whose car number is no longer in the
    --    sprint. entry_drivers goes with them on cascade.
    WITH gone AS (
        DELETE FROM entries f
        WHERE  f.event_id = v_feature
          AND  NOT EXISTS (
                 SELECT 1 FROM entries s
                 WHERE  s.event_id = p_sprint_event_id
                   AND  s.car_number = f.car_number)
        RETURNING 1)
    SELECT count(*) INTO v_removed FROM gone;

    -- 2. Update the ones that are in both.
    WITH touched AS (
        UPDATE entries f
        SET    team_id          = s.team_id,
               manufacturer_id  = s.manufacturer_id,
               car_model        = s.car_model,
               livery_image_url = s.livery_image_url,
               status           = s.status,
               lobby_number     = s.lobby_number,
               host_driver_id   = s.host_driver_id
        FROM   entries s
        WHERE  f.event_id   = v_feature
          AND  s.event_id   = p_sprint_event_id
          AND  s.car_number = f.car_number
        RETURNING 1)
    SELECT count(*) INTO v_updated FROM touched;

    -- 3. Add the ones that are only in the sprint.
    WITH fresh AS (
        INSERT INTO entries (event_id, team_id, car_number, manufacturer_id,
                             car_model, livery_image_url, status,
                             lobby_number, host_driver_id)
        SELECT v_feature, s.team_id, s.car_number, s.manufacturer_id,
               s.car_model, s.livery_image_url, s.status,
               s.lobby_number, s.host_driver_id
        FROM   entries s
        WHERE  s.event_id = p_sprint_event_id
          AND  NOT EXISTS (
                 SELECT 1 FROM entries f
                 WHERE  f.event_id = v_feature
                   AND  f.car_number = s.car_number)
        RETURNING 1)
    SELECT count(*) INTO v_added FROM fresh;

    -- 4. The drivers on each entry, matched up by car number.
    DELETE FROM entry_drivers fd
    USING  entries f
    WHERE  fd.entry_id = f.id
      AND  f.event_id  = v_feature
      AND  NOT EXISTS (
             SELECT 1
             FROM   entries s
             JOIN   entry_drivers sd ON sd.entry_id = s.id
             WHERE  s.event_id   = p_sprint_event_id
               AND  s.car_number = f.car_number
               AND  sd.driver_id = fd.driver_id);

    INSERT INTO entry_drivers (entry_id, driver_id, stint_role)
    SELECT f.id, sd.driver_id, sd.stint_role
    FROM   entries f
    JOIN   entries s      ON s.event_id = p_sprint_event_id
                         AND s.car_number = f.car_number
    JOIN   entry_drivers sd ON sd.entry_id = s.id
    WHERE  f.event_id = v_feature
    ON CONFLICT (entry_id, driver_id)
    DO UPDATE SET stint_role = EXCLUDED.stint_role;

    RETURN json_build_object(
        'feature_event_id', v_feature,
        'added',   v_added,
        'updated', v_updated,
        'removed', v_removed,
        'forced',  p_force);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION sync_round_entries(uuid, boolean) TO authenticated;


-- ---------- check ----------
-- One sync_round_entries, taking two arguments.
SELECT p.proname, pg_get_function_identity_arguments(p.oid) AS args
FROM   pg_proc p
JOIN   pg_namespace n ON n.oid = p.pronamespace
WHERE  n.nspname = 'public'
  AND  p.proname = 'sync_round_entries';

-- Where each paired round stands: whether the sprint has been run, and
-- so whether the feature's field is still following it.
SELECT s.name AS season, e.round,
       EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id) AS sprint_has_results,
       CASE WHEN EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
            THEN 'frozen' ELSE 'following the sprint' END       AS feature_field
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  e.kind = 'sprint'
  AND  paired_feature_event(e.id) IS NOT NULL
ORDER  BY s.name, e.round;
