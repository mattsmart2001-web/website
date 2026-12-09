-- ============================================================
-- 246 A car that has been gone ten minutes is gone
--
-- live_field has never had a time cutoff. It returns every row in
-- live_positions for the event, however old, and the page does the
-- ageing itself: a car stops counting towards split coverage and
-- stops drawing on the map at 30 seconds, and at five minutes it is
-- flagged Offline and dropped to 30% opacity. Nothing ever removes
-- it. The row survives until the positions are cleared, which is Stop
-- Race, End Practice or End Live Test.
--
-- In a race that is correct and stays correct. A car that loses its
-- connection on lap 40 is still in the race, still on track, still
-- being raced against. Having it silently disappear off the board
-- would be a worse lie than showing it greyed out, and somebody
-- watching for a team mate would simply lose them.
--
-- Outside a race it is only accumulation. A practice window is left
-- open for days at a time, so every driver who has ever connected to
-- it stays on the list for ever and the board slowly fills with
-- ghosts. Nothing about a driver who stopped reporting three hours
-- ago is worth a row in a practice session.
--
-- So: in a real race, everybody stays, exactly as now. Anywhere else,
-- practice and live timing tests alike, a car drops off the list ten
-- minutes after its last beacon. A test is for checking who is
-- actually reporting, so stale rows are if anything worse there than
-- in practice.
--
-- Nothing is deleted. This is a read filter, so the moment that
-- driver's reporter sends another beacon they are back on the board
-- with their laps intact.
--
-- 217's function with one WHERE added to the pos CTE. Nothing else in
-- it moved.
-- ============================================================

DROP FUNCTION IF EXISTS public.live_field(uuid);

CREATE FUNCTION public.live_field(p_event_id uuid DEFAULT NULL)
RETURNS TABLE (
    event_id      uuid,
    event_name    text,
    round         int,
    is_test       boolean,
    mode          text,
    driver_id     uuid,
    display_name  text,
    car_number    int,
    career_number int,
    team_name     text,
    team_id       uuid,
    brand_color   text,
    lobby_number  int,
    lap           int,
    lap_ms        int,
    last_lap_ms   int,
    best_lap_ms   int,
    x             real,
    y             real,
    z             real,
    speed_kph     int,
    on_track      boolean,
    fuel_pct      real,
    laps_in_race  int,
    client        text,
    age_ms        int,
    progress_m    real,
    lap_length_m  real,
    burn_per_lap  real,
    times_void    boolean,
    times_from    timestamptz,
    void_rev      bigint,
    car_name      text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    WITH active AS (SELECT * FROM live_active_event()),
    target AS (
        SELECT COALESCE(p_event_id, (SELECT a.event_id FROM active a)) AS id,
               COALESCE((SELECT a.is_test FROM active a), false)       AS is_test,
               COALESCE((SELECT a.mode    FROM active a), 'race')      AS mode
    ),
    rev AS (
        SELECT (count(*) * 1000000000
                + COALESCE(EXTRACT(EPOCH FROM GREATEST(max(v.created_at),
                                                       max(v.through)))::bigint, 0)) AS n
          FROM live_lap_voids v, target
         WHERE v.event_id = target.id AND v.mode = target.mode
    ),
    pos AS (
        SELECT lp.*, target.id AS t_id, target.is_test AS t_test,
               target.mode AS t_mode,
               EXISTS (SELECT 1 FROM live_lap_voids v
                        WHERE v.event_id  = lp.event_id
                          AND v.driver_id = lp.driver_id
                          AND v.mode      = target.mode
                          AND v.through IS NULL)                      AS void,
               (SELECT v.through FROM live_lap_voids v
                 WHERE v.event_id  = lp.event_id
                   AND v.driver_id = lp.driver_id
                   AND v.mode      = target.mode
                   AND v.through IS NOT NULL)                         AS cut
          FROM live_positions lp
          JOIN target ON target.id = lp.event_id
         -- 246: outside a real race, a car that stopped reporting ten
         -- minutes ago is gone, not quiet, and keeping it on the board
         -- for ever is how a practice window that has been open for
         -- days fills with everybody who ever connected to it. In a
         -- race every car stays, however long it has been silent: a
         -- car that loses its connection on lap 40 is still in the
         -- race, and vanishing it would be worse than greying it out.
         WHERE (target.mode = 'race' AND NOT target.is_test)
            OR lp.updated_at > now() - interval '10 minutes'
    )
    SELECT
        e.id, e.name, e.round, r.t_test, r.t_mode,
        d.id, d.display_name, en.car_number, d.career_number,
        t.name, t.id, m.brand_color,
        r.lobby_number, r.lap, r.lap_ms,
        CASE WHEN r.void THEN NULL
             WHEN r.cut IS NOT NULL THEN
                 (SELECT l.lap_ms FROM live_laps l
                   WHERE l.event_id = r.event_id AND l.driver_id = r.driver_id
                     AND l.mode = r.t_mode AND l.recorded_at > r.cut
                   ORDER BY l.id DESC LIMIT 1)
             ELSE r.last_lap_ms END,
        CASE WHEN r.void THEN NULL
             WHEN r.cut IS NOT NULL THEN
                 (SELECT min(l.lap_ms)::int FROM live_laps l
                   WHERE l.event_id = r.event_id AND l.driver_id = r.driver_id
                     AND l.mode = r.t_mode AND l.recorded_at > r.cut)
             ELSE r.best_lap_ms END,
        r.x, r.y, r.z, r.speed_kph, r.on_track, r.fuel_pct, r.laps_in_race,
        r.client,
        (EXTRACT(EPOCH FROM (now() - r.updated_at)) * 1000)::int,
        r.progress_m, e.lap_length_m, r.burn_per_lap, r.void, r.cut,
        (SELECT NULLIF(rev.n, 0) FROM rev),
        -- The car they are entered in. An entry that names only the
        -- marque, or the TBC placeholder, never recorded a car, so the
        -- manufacturer's nominated car is used instead. Compared without
        -- regard to case, so respelling a marque cannot turn its old
        -- spelling into a car name on last season's board.
        COALESCE(
            CASE WHEN lower(btrim(en.car_model)) IN (lower(btrim(m.name)), 'tbc')
                 THEN NULL ELSE btrim(en.car_model) END,
            m.car_name, m.name)
    FROM   pos r
    JOIN   events  e     ON e.id = r.event_id
    JOIN   drivers d     ON d.id = r.driver_id
    LEFT   JOIN entries en ON en.event_id = r.event_id
            AND EXISTS (SELECT 1 FROM entry_drivers ed
                         WHERE ed.entry_id = en.id AND ed.driver_id = r.driver_id)
    LEFT   JOIN teams t  ON t.id = d.current_team_id
    LEFT   JOIN manufacturers m
            ON m.id = COALESCE(d.current_manufacturer_id, t.manufacturer_id)
    ORDER BY r.lobby_number,
             CASE WHEN r.t_mode =  'race' THEN r.lap         END DESC NULLS LAST,
             CASE WHEN r.t_mode =  'race' THEN r.progress_m  END DESC NULLS LAST,
             CASE WHEN r.t_mode =  'race' THEN r.lap_ms      END DESC NULLS LAST,
             CASE WHEN r.t_mode <> 'race' THEN
                 CASE WHEN r.void THEN NULL
                      WHEN r.cut IS NOT NULL THEN
                          (SELECT min(l.lap_ms)::int FROM live_laps l
                            WHERE l.event_id = r.event_id AND l.driver_id = r.driver_id
                              AND l.mode = r.t_mode AND l.recorded_at > r.cut)
                      ELSE r.best_lap_ms END
             END ASC NULLS LAST,
             r.driver_id;
$$;

GRANT EXECUTE ON FUNCTION public.live_field(uuid) TO anon, authenticated;

-- ---------- check ----------
-- What the board is showing now, and how stale the oldest of them is.
SELECT f.event_name, f.mode,
       count(*)                                   AS cars,
       (max(f.age_ms) / 60000)::int               AS oldest_minutes
FROM   public.live_field() f
GROUP  BY f.event_name, f.mode;
