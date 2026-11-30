-- ============================================================
-- 225 Elo skips the sprint
--
-- The sprint is a thirty minute one-make race off a ten minute
-- qualifying, and the feature grid is its result reversed. Rating
-- drivers on it would measure the wrong thing twice over: the field is
-- equalised so pace differences are squeezed, and a driver who did
-- well in the sprint is then deliberately handicapped in the feature.
-- Elo is for the feature.
--
-- Rather than restate compute_elo_for_event, which is a hundred and
-- sixty lines of pairwise scoring last set out in migration 138, this
-- renames it and puts a short gate in front. The scoring itself is
-- untouched, so season one rescores exactly as it always did.
--
-- Running this twice is safe: the second run sees the gate is already
-- in place and does nothing.
-- ============================================================

DO $$
BEGIN
    -- Only move the real function out of the way the first time. Without
    -- this the second run would rename the gate itself and the gate would
    -- end up calling itself.
    IF NOT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN   pg_namespace n ON n.oid = p.pronamespace
        WHERE  n.nspname = 'public'
          AND  p.proname = 'compute_elo_for_event_scoring'
    ) THEN
        ALTER FUNCTION public.compute_elo_for_event(uuid)
            RENAME TO compute_elo_for_event_scoring;
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION compute_elo_for_event(p_event_id uuid)
RETURNS json AS $$
DECLARE
    v_kind text;
BEGIN
    SELECT kind INTO v_kind FROM events WHERE id = p_event_id;
    IF NOT FOUND THEN
        RETURN json_build_object('error', 'Event not found.');
    END IF;

    IF v_kind = 'sprint' THEN
        -- Clear anything a previous run left behind, so a sprint that was
        -- rated by mistake can be put right by pressing the button again.
        DELETE FROM driver_ratings WHERE event_id = p_event_id;
        RETURN json_build_object(
            'skipped', 'sprint',
            'drivers_rated', 0,
            'message', 'Sprints are not rated. Elo comes from the feature.');
    END IF;

    RETURN compute_elo_for_event_scoring(p_event_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION compute_elo_for_event(uuid)         TO authenticated;
GRANT EXECUTE ON FUNCTION compute_elo_for_event_scoring(uuid) TO authenticated;


-- ---------- check ----------
-- Both names should be present: the gate and the scoring behind it.
SELECT p.proname
FROM   pg_proc p
JOIN   pg_namespace n ON n.oid = p.pronamespace
WHERE  n.nspname = 'public'
  AND  p.proname IN ('compute_elo_for_event', 'compute_elo_for_event_scoring')
ORDER  BY p.proname;

-- No season one event is a sprint, so nothing it holds can be affected.
SELECT s.name AS season, count(*) FILTER (WHERE e.kind = 'sprint') AS sprints,
       count(*) FILTER (WHERE e.kind <> 'sprint') AS features
FROM   events e
JOIN   seasons s ON s.id = e.season_id
GROUP  BY s.name
ORDER  BY s.name;

-- And no ratings exist against a sprint.
SELECT count(*) AS ratings_on_sprints
FROM   driver_ratings dr
JOIN   events e ON e.id = dr.event_id
WHERE  e.kind = 'sprint';
