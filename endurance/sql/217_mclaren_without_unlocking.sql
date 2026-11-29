-- ============================================================
-- 217 McLaren, without unlocking a single round
--
-- Supersedes 216, which could not run. 216 tried to rewrite the eight
-- season one entries carrying the bare string "Mclaren" before
-- renaming the marque. Every one of those rounds is locked, and the
-- trigger from 68 refuses any write to an entry on a locked event, so
-- the whole script rolled back. Do not run 216.
--
-- Unlocking eight finished rounds to correct a capital letter is the
-- wrong trade. The real problem is not the data, it is that 212
-- compares an entry's car_model against the manufacturer's name
-- exactly. 313 of the 722 entries on record carry a bare marque rather
-- than a car, and that comparison is what makes them fall back to the
-- nominated car instead of printing "Porsche" where a car belongs.
-- Case sensitivity means any marque that is ever respelled quietly
-- stops matching and starts printing the old spelling as a car name.
--
-- So the comparison is made case insensitive, which fixes the whole
-- class rather than this one instance, and then the marque is renamed.
-- The entries are left exactly as they are, which they have to be:
-- they are the record of what was entered.
--
-- 'TBC' is folded into the same check, so a lowercase placeholder is
-- caught too. That is a wider net than before and a welcome one.
--
-- Nothing else about either function changes.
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


DROP FUNCTION IF EXISTS public.live_lap_summary(uuid, text);

CREATE FUNCTION public.live_lap_summary(p_event_id uuid,
                                        p_mode text DEFAULT 'race')
RETURNS TABLE (
    driver_id    uuid,
    display_name text,
    lobby_number int,
    laps         int,
    clean_laps   int,
    best_ms      int,
    median_ms    int,
    mean_ms      int,
    spread_ms    int,
    car_name     text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    WITH mine AS (
        SELECT l.*, min(l.lap_ms) OVER (PARTITION BY l.driver_id) AS own_best
          FROM live_laps l
         WHERE l.event_id = p_event_id
           AND (p_mode IS NULL OR l.mode = p_mode)
           AND live_lap_kept(l.event_id, l.driver_id, l.mode, l.recorded_at)
    )
    SELECT m.driver_id, d.display_name, max(m.lobby_number),
           count(*)::int,
           count(*) FILTER (WHERE m.lap_ms <= m.own_best * 1.07)::int,
           min(m.lap_ms)::int,
           percentile_cont(0.5) WITHIN GROUP (
               ORDER BY m.lap_ms) FILTER (WHERE m.lap_ms <= m.own_best * 1.07)::int,
           avg(m.lap_ms) FILTER (WHERE m.lap_ms <= m.own_best * 1.07)::int,
           COALESCE(stddev_pop(m.lap_ms) FILTER (
               WHERE m.lap_ms <= m.own_best * 1.07), 0)::int,
           -- Same source and same case-insensitive fallback as the board.
           COALESCE(
               CASE WHEN lower(btrim(en.car_model)) IN (lower(btrim(mf.name)), 'tbc')
                    THEN NULL ELSE btrim(en.car_model) END,
               mf.car_name, mf.name)
      FROM mine m
      JOIN drivers d ON d.id = m.driver_id
      LEFT JOIN teams t ON t.id = d.current_team_id
      LEFT JOIN manufacturers mf
             ON mf.id = COALESCE(d.current_manufacturer_id, t.manufacturer_id)
      LEFT JOIN entries en ON en.event_id = p_event_id
            AND EXISTS (SELECT 1 FROM entry_drivers ed
                         WHERE ed.entry_id = en.id AND ed.driver_id = m.driver_id)
     GROUP BY m.driver_id, d.display_name, en.car_model, mf.car_name, mf.name
     ORDER BY min(m.lap_ms);
$$;

GRANT EXECUTE ON FUNCTION public.live_lap_summary(uuid, text) TO anon, authenticated;


-- Now the marque can be renamed on its own, with nothing locked touched
-- and the eight "Mclaren" entries still falling back as they always have.
UPDATE manufacturers
SET    name = 'McLaren'
WHERE  name = 'Mclaren';
