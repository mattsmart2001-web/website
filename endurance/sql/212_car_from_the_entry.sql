-- ============================================================
-- 212 Show the car that was actually chosen
--
-- 202 took the car name off the manufacturer, which was right when a
-- manufacturer fielded exactly one car. From season 2 a team picks any
-- Gr.3 car its manufacturer makes (211), so the manufacturer no longer
-- knows the answer and the board would have shown every Porsche as a
-- 911 GT3 R whatever was on track.
--
-- The entry does know. Its car_model is written when the grid is
-- generated, from the team's choice for the season or a solo driver's
-- own, and 202 said as much itself: "It is the car they are ENTERED
-- in." That was already the intent; this makes it true now that the
-- entry can disagree with the manufacturer.
--
-- live_field already joined the driver's entry for other reasons and
-- simply reads one more column from it. live_lap_summary had no entry
-- to read, so it gains the same join and one more GROUP BY term.
--
--
-- Season 1 is deliberately untouched, and checking showed why that
-- needed care. 313 of the 722 entries on record carry a car_model that
-- is only the manufacturer's name, "Porsche" or "Ferrari", because
-- they were generated before manufacturers had a car recorded against
-- them and the code fell back to the name. 140 of those are Porsches.
-- Preferring the entry blindly would have replaced "911 GT3 R (992)
-- '22" with "Porsche" right across last season's lap log.
--
-- So an entry's car is only believed when it actually names a car. A
-- car_model equal to the manufacturer's own name, or the placeholder
-- TBC, means nothing was ever recorded, and the manufacturer's
-- nominated car is used exactly as it is today. No historical row is
-- rewritten to achieve that.
-- Both still fall back to the manufacturer's nominated car and then to
-- its name, so a round generated before any of this reads exactly as
-- it did before.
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
    -- The car this driver is entered in. Appended rather than slotted in
    -- beside brand_color, so the column order of everything that was
    -- already here is untouched and a page built against the old shape
    -- carries on working.
    car_name      text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
    WITH active AS (SELECT * FROM live_active_event()),
    target AS (
        SELECT COALESCE(p_event_id, (SELECT a.event_id FROM active a)) AS id,
               COALESCE((SELECT a.is_test FROM active a), false)       AS is_test,
               COALESCE((SELECT a.mode    FROM active a), 'race')      AS mode
    ),
    -- A signature of the voids, so a page already open knows to read the
    -- feed again. The newest change counts, which is a created_at or a
    -- through, whichever is later; GREATEST skips the nulls.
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
        -- The car they are entered in, which from season 2 is a choice:
        -- a team picks any Gr.3 car its manufacturer makes, and that
        -- choice is written onto the entry when the grid is generated.
        -- The entry is therefore the only thing that knows what is
        -- actually being driven. Falls back to the manufacturer's
        -- nominated car, then its name, so a round generated before any
        -- of this reads exactly as it did.
        COALESCE(NULLIF(NULLIF(btrim(en.car_model), btrim(m.name)), 'TBC'),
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
    -- Practice order is by best lap, and a driver being counted from a cut
    -- sorts on the best of the laps that are being counted, which is the
    -- figure the column is showing him.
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
           -- Same source as the live board, and for the same reason:
           -- the entry knows which Gr.3 car was chosen, the
           -- manufacturer only knows its nominated one.
           COALESCE(NULLIF(NULLIF(btrim(en.car_model), btrim(mf.name)), 'TBC'),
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
