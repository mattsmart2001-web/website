-- ============================================================
-- 224 A round is entered once
--
-- From season two a round holds a sprint and a feature. The field is
-- the same for both: same cars, same numbers, same team pairings, same
-- splits. Entering it twice is work nobody needs and, worse, the two
-- lists drift, which breaks the reverse grid the moment they disagree.
--
-- So the sprint is where a round's field lives, and the feature's
-- entries are kept in step with it automatically. Admin carries on
-- using the sprint's Entries and Splits panels exactly as in season
-- one; the feature follows.
--
-- What is mirrored: the entry itself (team, car number, manufacturer,
-- car model, livery, status), its split and host, and its drivers.
--
-- What is NOT touched:
--   * a round with no sprint, which is every round of season one
--   * a locked feature, which is skipped rather than failing the
--     sprint's write
--   * results, qualifying, penalties and stewarding, which are per
--     race and must stay that way
-- ============================================================


-- ---------- the pairing ----------
-- The feature that belongs with a sprint. Null for a round that has no
-- sprint, and null for the sprint of a round with no feature, so every
-- caller below degrades to doing nothing.
CREATE OR REPLACE FUNCTION paired_feature_event(p_sprint_event_id uuid)
RETURNS uuid AS $$
    SELECT f.id
    FROM   events s
    JOIN   events f
           ON  f.season_id = s.season_id
           AND f.round     = s.round
           AND f.kind      = 'feature'
    WHERE  s.id   = p_sprint_event_id
      AND  s.kind = 'sprint'
    LIMIT  1;
$$ LANGUAGE sql STABLE;


-- ---------- the sync ----------
-- Idempotent: run it as often as you like, the feature ends up matching
-- the sprint. Keyed on car number, which is unique per event, so an
-- entry that already exists is updated in place and keeps its id. That
-- matters because results and qualifying point at entry ids.
CREATE OR REPLACE FUNCTION sync_round_entries(p_sprint_event_id uuid)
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
        'removed', v_removed);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- ---------- keeping it in step ----------
-- Statement level, with transition tables, so a bulk register syncs
-- once rather than once per row. Only a sprint's rows trigger a sync,
-- which is also what stops this recursing: the rows the sync writes
-- belong to the feature, and a feature is not a sprint.
CREATE OR REPLACE FUNCTION entries_mirror_to_feature()
RETURNS trigger AS $$
DECLARE
    v_event uuid;
BEGIN
    IF pg_trigger_depth() > 1 THEN
        RETURN NULL;
    END IF;

    FOR v_event IN
        SELECT DISTINCT e.event_id
        FROM   changed_rows e
        JOIN   events ev ON ev.id = e.event_id
        WHERE  ev.kind = 'sprint'
    LOOP
        PERFORM sync_round_entries(v_event);
    END LOOP;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS gtec_entries_mirror_ins ON entries;
CREATE TRIGGER gtec_entries_mirror_ins
    AFTER INSERT ON entries
    REFERENCING NEW TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION entries_mirror_to_feature();

DROP TRIGGER IF EXISTS gtec_entries_mirror_upd ON entries;
CREATE TRIGGER gtec_entries_mirror_upd
    AFTER UPDATE ON entries
    REFERENCING NEW TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION entries_mirror_to_feature();

DROP TRIGGER IF EXISTS gtec_entries_mirror_del ON entries;
CREATE TRIGGER gtec_entries_mirror_del
    AFTER DELETE ON entries
    REFERENCING OLD TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION entries_mirror_to_feature();


-- entry_drivers does not carry an event, so it resolves one through its
-- entry. Same shape otherwise.
CREATE OR REPLACE FUNCTION entry_drivers_mirror_to_feature()
RETURNS trigger AS $$
DECLARE
    v_event uuid;
BEGIN
    IF pg_trigger_depth() > 1 THEN
        RETURN NULL;
    END IF;

    FOR v_event IN
        SELECT DISTINCT en.event_id
        FROM   changed_rows cd
        JOIN   entries en ON en.id = cd.entry_id
        JOIN   events  ev ON ev.id = en.event_id
        WHERE  ev.kind = 'sprint'
    LOOP
        PERFORM sync_round_entries(v_event);
    END LOOP;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS gtec_entry_drivers_mirror_ins ON entry_drivers;
CREATE TRIGGER gtec_entry_drivers_mirror_ins
    AFTER INSERT ON entry_drivers
    REFERENCING NEW TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION entry_drivers_mirror_to_feature();

DROP TRIGGER IF EXISTS gtec_entry_drivers_mirror_upd ON entry_drivers;
CREATE TRIGGER gtec_entry_drivers_mirror_upd
    AFTER UPDATE ON entry_drivers
    REFERENCING NEW TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION entry_drivers_mirror_to_feature();

DROP TRIGGER IF EXISTS gtec_entry_drivers_mirror_del ON entry_drivers;
CREATE TRIGGER gtec_entry_drivers_mirror_del
    AFTER DELETE ON entry_drivers
    REFERENCING OLD TABLE AS changed_rows
    FOR EACH STATEMENT EXECUTE FUNCTION entry_drivers_mirror_to_feature();


GRANT EXECUTE ON FUNCTION sync_round_entries(uuid)   TO authenticated;
GRANT EXECUTE ON FUNCTION paired_feature_event(uuid) TO authenticated;


-- ---------- check ----------
-- Season one must be untouched: no sprints, so no pairings and no
-- mirroring. This should return no rows at all.
SELECT s.name AS season, e.round, e.kind, e.name
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  e.kind = 'sprint'
  AND  paired_feature_event(e.id) IS NULL
ORDER  BY s.name, e.round;

-- And every sprint that does have a feature, with the counts as they
-- stand right now. Nothing has been synced yet: that happens the next
-- time a sprint's entries are touched, or when you press the button.
SELECT s.name AS season, e.round,
       (SELECT count(*) FROM entries x WHERE x.event_id = e.id)                        AS sprint_entries,
       (SELECT count(*) FROM entries x WHERE x.event_id = paired_feature_event(e.id))  AS feature_entries
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  e.kind = 'sprint'
  AND  paired_feature_event(e.id) IS NOT NULL
ORDER  BY s.name, e.round;
