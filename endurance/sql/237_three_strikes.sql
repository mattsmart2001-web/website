-- ============================================================
-- 237 Three strikes
--
-- A warning is a strike. Three strikes and the driver sits out a
-- round. Two clean rounds and a strike comes off again, so a single
-- bad afternoon fades rather than following somebody all season.
--
-- The rules, as agreed:
--
--   * only penalty_type 'warning' counts. Reprimands do not: admin
--     uses them for results penalties too, one of season one's reads
--     "Two place finishing position penalty for failing to wait",
--     which is not a conduct notice
--   * each warning is its own strike. A round holds two races now,
--     so two warnings in one night is two strikes
--   * a clean round is one the driver actually raced without picking
--     up a warning. Sitting out does not clear anything, or a driver
--     could serve their way clean by not turning up
--   * three strikes flags a ban. Nothing is removed automatically:
--     admin is told, and admin decides
--   * serving the ban wipes the slate to zero
--
-- Strikes are counted within a season and do not carry across one,
-- which is what gives everybody the agreed clean slate at season two
-- round one. Season one's thirteen warnings stay on the record and
-- still show in the penalty history; they simply score nothing.
--
-- A ban is not a penalty, so it is not squeezed into penalty_type.
-- It is a decision admin records against a round, and it is the
-- serving of it that clears the strikes.
-- ============================================================


CREATE TABLE IF NOT EXISTS driver_round_bans (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    driver_id   uuid NOT NULL REFERENCES drivers(id) ON DELETE CASCADE,
    season_id   uuid NOT NULL REFERENCES seasons(id) ON DELETE CASCADE,
    round       int  NOT NULL,
    served      boolean NOT NULL DEFAULT false,
    note        text,
    created_by  uuid REFERENCES auth.users(id),
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (driver_id, season_id, round)
);

COMMENT ON TABLE driver_round_bans IS
    'A round a driver must sit out for reaching three strikes. Recorded by admin, not applied automatically. Marking it served wipes that driver''s strikes back to zero.';

CREATE INDEX IF NOT EXISTS driver_round_bans_driver_idx
    ON driver_round_bans (driver_id, season_id, round);

ALTER TABLE driver_round_bans ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "anyone can read round bans" ON driver_round_bans;
CREATE POLICY "anyone can read round bans" ON driver_round_bans
    FOR SELECT TO anon, authenticated USING (true);

DROP POLICY IF EXISTS "admin writes round bans" ON driver_round_bans;
CREATE POLICY "admin writes round bans" ON driver_round_bans
    FOR ALL TO authenticated
    USING      (EXISTS (SELECT 1 FROM user_roles ur WHERE ur.user_id = auth.uid() AND ur.role = 'admin'))
    WITH CHECK (EXISTS (SELECT 1 FROM user_roles ur WHERE ur.user_id = auth.uid() AND ur.role = 'admin'));


-- ---------- the state of a driver's strikes ----------
-- Walks the season's rounds in order, because the count depends on
-- the order things happened in: a warning, then two clean rounds, is
-- zero strikes, while two clean rounds and then a warning is one.
CREATE OR REPLACE FUNCTION driver_strike_state(p_driver_id uuid, p_season_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_season   uuid;
    v_strikes  int := 0;
    v_clean    int := 0;
    v_hit_at   int := NULL;      -- the round the third strike landed
    r          record;
BEGIN
    v_season := COALESCE(p_season_id, (SELECT id FROM seasons WHERE is_active LIMIT 1));
    IF v_season IS NULL THEN
        RETURN jsonb_build_object('strikes', 0, 'clean_streak', 0,
                                  'ban_due', false, 'ban_round', NULL, 'season_id', NULL);
    END IF;

    FOR r IN
        SELECT e.round,
               -- a warning on either race of the round
               (SELECT count(*) FROM penalties p
                 JOIN events pe ON pe.id = p.event_id
                WHERE p.driver_id = p_driver_id
                  AND p.penalty_type = 'warning'
                  AND pe.season_id = v_season
                  AND pe.round = e.round)                                   AS warnings,
               -- did they actually take part
               EXISTS (SELECT 1
                         FROM result_drivers rd
                         JOIN results res ON res.id = rd.result_id
                         JOIN events  re  ON re.id  = res.event_id
                        WHERE rd.driver_id = p_driver_id
                          AND re.season_id = v_season
                          AND re.round     = e.round
                          AND COALESCE(rd.status,'classified') NOT IN ('dns','withdrawn')) AS raced,
               EXISTS (SELECT 1 FROM driver_round_bans b
                        WHERE b.driver_id = p_driver_id
                          AND b.season_id = v_season
                          AND b.round     = e.round
                          AND b.served)                                     AS ban_served
        FROM   events e
        WHERE  e.season_id = v_season
        GROUP  BY e.round
        ORDER  BY e.round
    LOOP
        IF r.warnings > 0 THEN
            v_strikes := v_strikes + r.warnings;
            v_clean   := 0;
            IF v_strikes >= 3 AND v_hit_at IS NULL THEN
                v_hit_at := r.round;
            END IF;
        ELSIF r.raced AND v_strikes < 3 THEN
            -- Clean rounds only wind the count down below three. Once
            -- the third strike lands the debt is owed, and the only
            -- thing that clears it is sitting the round out: otherwise
            -- a ban admin had not got round to recording yet would
            -- quietly evaporate while the driver kept racing.
            v_clean := v_clean + 1;
            IF v_clean >= 2 THEN
                v_strikes := GREATEST(v_strikes - 1, 0);
                v_clean   := 0;
            END IF;
        END IF;

        -- Serving the ban settles the debt.
        IF r.ban_served THEN
            v_strikes := 0;
            v_clean   := 0;
            v_hit_at  := NULL;
        END IF;
    END LOOP;

    RETURN jsonb_build_object(
        'season_id',    v_season,
        'strikes',      v_strikes,
        'clean_streak', v_clean,
        'ban_due',      v_strikes >= 3
                        AND NOT EXISTS (SELECT 1 FROM driver_round_bans b
                                         WHERE b.driver_id = p_driver_id
                                           AND b.season_id = v_season
                                           AND b.served),
        -- The round after the one the third strike landed in.
        'ban_round',    (SELECT MIN(e.round) FROM events e
                          WHERE e.season_id = v_season AND e.round > v_hit_at),
        -- A ban admin has already written down but the driver has not
        -- sat out yet, so the banner can say "scheduled for round 4"
        -- rather than nagging about something already dealt with.
        'ban_pending_round', (SELECT MIN(b.round) FROM driver_round_bans b
                               WHERE b.driver_id = p_driver_id
                                 AND b.season_id = v_season
                                 AND NOT b.served)
    );
END;
$$;

GRANT EXECUTE ON FUNCTION driver_strike_state(uuid, uuid) TO anon, authenticated;


-- ---------- everyone's strikes at once, for the admin panel ----------
CREATE OR REPLACE FUNCTION season_strike_board(p_season_id uuid DEFAULT NULL)
RETURNS TABLE (driver_id uuid, driver_name text, driver_slug text,
               strikes int, clean_streak int, ban_due boolean, ban_round int)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    WITH season AS (
        SELECT COALESCE(p_season_id, (SELECT id FROM seasons WHERE is_active LIMIT 1)) AS id
    ),
    -- Only drivers who have actually been warned in this season can
    -- have a strike, so nobody else needs walking.
    warned AS (
        SELECT DISTINCT p.driver_id
        FROM   penalties p
        JOIN   events e ON e.id = p.event_id
        WHERE  p.penalty_type = 'warning'
          AND  p.driver_id IS NOT NULL
          AND  e.season_id = (SELECT id FROM season)
    ),
    state AS (
        SELECT w.driver_id, driver_strike_state(w.driver_id, (SELECT id FROM season)) AS s
        FROM   warned w
    )
    SELECT st.driver_id, d.display_name, d.slug,
           (st.s->>'strikes')::int,
           (st.s->>'clean_streak')::int,
           (st.s->>'ban_due')::boolean,
           NULLIF(st.s->>'ban_round','')::int
    FROM   state st
    JOIN   drivers d ON d.id = st.driver_id
    WHERE  (st.s->>'strikes')::int > 0
    ORDER  BY (st.s->>'strikes')::int DESC, d.display_name;
$$;

GRANT EXECUTE ON FUNCTION season_strike_board(uuid) TO anon, authenticated;


-- ---------- check ----------
-- Nobody should have a strike yet: season two has not raced, and
-- season one's warnings are in a different season's window.
SELECT * FROM season_strike_board();

-- Season one, had the rule applied to it, for comparison only.
SELECT * FROM season_strike_board((SELECT id FROM seasons WHERE is_active IS NOT TRUE
                                   ORDER BY year LIMIT 1));

-- The warnings that exist, and which season they sit in.
SELECT s.name AS season, count(*) AS warnings
FROM   penalties p
JOIN   events e  ON e.id = p.event_id
JOIN   seasons s ON s.id = e.season_id
WHERE  p.penalty_type = 'warning'
GROUP  BY s.name ORDER BY s.name;
