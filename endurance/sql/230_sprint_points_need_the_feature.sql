-- ============================================================
-- 230 Sprint points need the feature
--
-- The rule, as agreed and as admin asked for it: a driver only keeps
-- their sprint points if they then do the feature properly. Start it
-- and pull out after ten minutes and the sprint points go. The
-- numbers admin wanted, roughly an hour and a half and proof of a
-- disconnect, are a judgement a steward makes, not something the
-- result tells us: stint_seconds exists on result_drivers but has
-- never been filled in and admin does not collect it.
--
-- So this is a flag a steward sets, with the arithmetic behind it.
-- sprint_points_forfeit goes on the driver's FEATURE result, because
-- that is the race they failed to do, and it zeroes their points in
-- that round's SPRINT.
--
-- compute_event_points is a hundred and fifty lines of scoring, last
-- set out in migration 221. Rather than restate it, this renames it
-- and puts a short gate in front, the same shape as 225 did for Elo.
-- The scoring itself is untouched, so season one rescores exactly as
-- it always did, and season one has no sprints so nothing in it can
-- be forfeited at all.
--
-- Running this twice is safe.
-- ============================================================

ALTER TABLE result_drivers
    ADD COLUMN IF NOT EXISTS sprint_points_forfeit boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN result_drivers.sprint_points_forfeit IS
    'Set by a steward on a driver''s FEATURE result: they did not do enough of it to keep that round''s sprint points. Zeroes their points in the paired sprint.';


-- ---------- the sprint that belongs with a feature ----------
CREATE OR REPLACE FUNCTION paired_sprint_event(p_feature_event_id uuid)
RETURNS uuid AS $$
    SELECT sp.id
    FROM   events f
    JOIN   events sp
           ON  sp.season_id = f.season_id
           AND sp.round     = f.round
           AND sp.kind      = 'sprint'
    WHERE  f.id   = p_feature_event_id
      AND  f.kind <> 'sprint'
    LIMIT  1;
$$ LANGUAGE sql STABLE;


-- ---------- the gate ----------
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN   pg_namespace n ON n.oid = p.pronamespace
        WHERE  n.nspname = 'public' AND p.proname = 'compute_event_points_core'
    ) THEN
        ALTER FUNCTION public.compute_event_points(uuid)
            RENAME TO compute_event_points_core;
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION compute_event_points(p_event_id uuid)
RETURNS json AS $$
DECLARE
    v_kind     text;
    v_feature  uuid;
    v_result   json;
    v_voided   int := 0;
BEGIN
    SELECT kind INTO v_kind FROM events WHERE id = p_event_id;
    IF NOT FOUND THEN
        RETURN json_build_object('error', 'Event not found.');
    END IF;

    v_result := compute_event_points_core(p_event_id);

    IF v_kind = 'sprint' THEN
        v_feature := paired_feature_event(p_event_id);
        IF v_feature IS NOT NULL THEN
            -- Zero the drivers a steward has marked on the feature. Matched
            -- on the driver, not the entry, because a forfeit is personal:
            -- a team mate who did their share keeps theirs.
            WITH gone AS (
                UPDATE result_drivers rd
                SET    points_awarded = 0
                FROM   results res
                WHERE  rd.result_id = res.id
                  AND  res.event_id = p_event_id
                  AND  rd.points_awarded <> 0
                  AND  EXISTS (
                         SELECT 1
                         FROM   result_drivers frd
                         JOIN   results fres ON fres.id = frd.result_id
                         WHERE  fres.event_id = v_feature
                           AND  frd.driver_id = rd.driver_id
                           AND  frd.sprint_points_forfeit)
                RETURNING 1)
            SELECT count(*) INTO v_voided FROM gone;

            -- The entry total follows its drivers, as it does everywhere else.
            UPDATE results res
            SET    points_awarded = COALESCE((
                     SELECT SUM(rd.points_awarded)
                     FROM   result_drivers rd WHERE rd.result_id = res.id), 0)
            WHERE  res.event_id = p_event_id;
        END IF;
    END IF;

    RETURN v_result::jsonb || jsonb_build_object('sprint_points_voided', v_voided);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- ---------- keeping the sprint in step ----------
-- Ticking the flag on a feature has to move the sprint's points, and
-- so does unticking it. The sprint is simply rescored, which puts the
-- points back when the flag comes off.
CREATE OR REPLACE FUNCTION forfeit_rescores_the_sprint()
RETURNS trigger AS $$
DECLARE
    v_event   uuid;
    v_sprint  uuid;
BEGIN
    IF pg_trigger_depth() > 1 THEN
        RETURN NULL;
    END IF;

    SELECT res.event_id INTO v_event FROM results res WHERE res.id = NEW.result_id;
    IF v_event IS NULL THEN RETURN NULL; END IF;

    v_sprint := paired_sprint_event(v_event);
    IF v_sprint IS NOT NULL THEN
        PERFORM compute_event_points(v_sprint);
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS gtec_forfeit_rescores_sprint ON result_drivers;
CREATE TRIGGER gtec_forfeit_rescores_sprint
    AFTER UPDATE OF sprint_points_forfeit ON result_drivers
    FOR EACH ROW
    WHEN (OLD.sprint_points_forfeit IS DISTINCT FROM NEW.sprint_points_forfeit)
    EXECUTE FUNCTION forfeit_rescores_the_sprint();


GRANT EXECUTE ON FUNCTION compute_event_points(uuid)      TO authenticated;
GRANT EXECUTE ON FUNCTION compute_event_points_core(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION paired_sprint_event(uuid)       TO authenticated;


-- ---------- check ----------
-- Both names present: the gate and the scoring behind it.
SELECT p.proname
FROM   pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE  n.nspname = 'public'
  AND  p.proname IN ('compute_event_points', 'compute_event_points_core')
ORDER  BY p.proname;

-- Nothing is forfeited yet, and season one cannot be: it has no sprints.
SELECT count(*) AS forfeits_set FROM result_drivers WHERE sprint_points_forfeit;

SELECT s.name AS season,
       count(*) FILTER (WHERE e.kind = 'sprint') AS sprints
FROM   events e JOIN seasons s ON s.id = e.season_id
GROUP  BY s.name ORDER BY s.name;
