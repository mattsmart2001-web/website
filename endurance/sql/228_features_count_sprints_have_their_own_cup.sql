-- ============================================================
-- 228 Features count, sprints have their own cup
--
-- Season two scores points in both races, so the championship total
-- is already right: driver_standings sums every result in the season and
-- a sprint result is a result. Nothing needs doing there.
--
-- What is wrong is everything beside the points. races, wins,
-- podiums, poles and fastest laps currently count a sprint the same
-- as a four hour feature, so a driver would show twenty races in a
-- ten round season and a sprint win would read as a race win. The
-- agreed rule is that a profile counts features, and sprint wins live
-- in the Sprint Cup.
--
-- So:
--   * points stay as they are, both races, for the championship
--   * the counters are filtered to features
--   * feature_points is added, for the manufacturers table, which
--     counts feature races only
--   * sprint_points is added, so the sprint half can be shown
--   * sprint_cup_standings is new: the sprint championship on its own
--
-- Season one cannot be affected by any of it. Every season one event
-- is a feature, so every filter added here is a no-op against it and
-- feature_points equals points. The check at the bottom proves that
-- rather than asserting it.
-- ============================================================


CREATE OR REPLACE VIEW driver_standings AS
WITH driver_season_team AS (
    SELECT DISTINCT ON (rd.driver_id, s.id)
        rd.driver_id, s.id AS season_id, en.team_id,
        COALESCE(ts.manufacturer_id, en.manufacturer_id) AS manufacturer_id
    FROM   result_drivers rd
    JOIN   results res ON res.id = rd.result_id
    JOIN   entries en  ON en.id  = res.entry_id
    JOIN   events  ev  ON ev.id  = res.event_id
    JOIN   seasons s   ON s.id   = ev.season_id
    LEFT   JOIN team_seasons ts ON ts.team_id = en.team_id AND ts.season_id = s.id
    ORDER  BY rd.driver_id, s.id, ev.starts_at DESC
),
adjustments AS (
    SELECT p.driver_id, ev.season_id,
           CASE WHEN p.penalty_type::text = 'points_bonus'
                THEN  COALESCE(p.points_amount, 0)
                ELSE -COALESCE(p.points_amount, 0) END AS delta
    FROM   penalties p JOIN events ev ON ev.id = p.event_id
    WHERE  p.penalty_type::text IN ('points_deduction', 'points_bonus')
      AND  p.driver_id IS NOT NULL AND p.points_amount IS NOT NULL
    UNION ALL
    SELECT ed.driver_id, ev.season_id,
           CASE WHEN p.penalty_type::text = 'points_bonus'
                THEN  COALESCE(p.points_amount, 0)
                ELSE -COALESCE(p.points_amount, 0) END AS delta
    FROM   penalties p
    JOIN   events ev ON ev.id = p.event_id
    JOIN   entries en ON en.id = p.entry_id
    JOIN   entry_drivers ed ON ed.entry_id = en.id
    WHERE  p.penalty_type::text IN ('points_deduction', 'points_bonus')
      AND  p.driver_id IS NULL AND p.points_amount IS NOT NULL
),
adj_total AS (
    SELECT driver_id, season_id,
           SUM(delta)::int                                       AS net,
           SUM(CASE WHEN delta < 0 THEN -delta ELSE 0 END)::int  AS deducted,
           SUM(CASE WHEN delta > 0 THEN  delta ELSE 0 END)::int  AS bonus
    FROM   adjustments GROUP BY driver_id, season_id
)
SELECT
    d.id AS driver_id, d.display_name AS driver_name, d.slug AS driver_slug,
    d.nationality, d.career_number,
    s.id AS season_id, s.year AS season_year,
    dst.team_id, t.name AS team_name, t.slug AS team_slug,
    dst.manufacturer_id, m.name AS manufacturer_name, m.brand_color, m.logo_url AS manufacturer_logo_url,
    -- The championship: both races, as agreed.
    (COALESCE(SUM(rd.points_awarded), 0) + COALESCE(MAX(adj.net), 0))::numeric(10,2) AS points,
    COALESCE(MAX(adj.deducted), 0)                      AS points_deducted,
    -- Everything below counts features. A thirty minute sprint is not a
    -- race start on a profile and a sprint win is not a race win.
    COUNT(DISTINCT res.event_id) FILTER (
        WHERE ev.kind <> 'sprint'
          AND COALESCE(rd.status, 'classified') NOT IN ('dns', 'withdrawn'))           AS races,
    COUNT(*) FILTER (WHERE ev.kind <> 'sprint' AND rd.finish_position = 1
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS wins,
    COUNT(*) FILTER (WHERE ev.kind <> 'sprint' AND rd.finish_position BETWEEN 1 AND 3
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS podiums,
    COUNT(*) FILTER (WHERE ev.kind <> 'sprint' AND rd.pole_point
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS poles,
    COUNT(*) FILTER (WHERE ev.kind <> 'sprint' AND rd.fastest_lap_point
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS fastest_laps,
    COALESCE(MAX(adj.bonus), 0)                         AS points_bonus,
    -- Appended, so CREATE OR REPLACE accepts them. The manufacturers
    -- table counts features only and reads feature_points; the
    -- adjustment is not split between the two halves, it sits with the
    -- feature side where the stewarding happens.
    (COALESCE(SUM(rd.points_awarded) FILTER (WHERE ev.kind <> 'sprint'), 0)
        + COALESCE(MAX(adj.net), 0))::numeric(10,2)     AS feature_points,
    COALESCE(SUM(rd.points_awarded) FILTER (WHERE ev.kind = 'sprint'), 0)::numeric(10,2)
                                                        AS sprint_points
FROM   result_drivers rd
JOIN   results res ON res.id = rd.result_id
JOIN   events  ev  ON ev.id  = res.event_id
JOIN   seasons s   ON s.id   = ev.season_id
JOIN   drivers d   ON d.id   = rd.driver_id
LEFT   JOIN driver_season_team dst ON dst.driver_id = d.id AND dst.season_id = s.id
LEFT   JOIN teams         t ON t.id = dst.team_id
LEFT   JOIN manufacturers m ON m.id = dst.manufacturer_id
LEFT   JOIN adj_total adj ON adj.driver_id = d.id AND adj.season_id = s.id
GROUP  BY d.id, s.id, s.year, dst.team_id, t.name, t.slug,
          dst.manufacturer_id, m.name, m.brand_color, m.logo_url;

GRANT SELECT ON driver_standings TO anon, authenticated;


-- ---------- the Sprint Cup ----------
-- The sprint championship, on its own. Same shape as the drivers
-- table so the page can render it with what it already has. Empty
-- until a sprint is run, and empty for season one for ever.
CREATE OR REPLACE VIEW sprint_cup_standings AS
SELECT
    d.id AS driver_id, d.display_name AS driver_name, d.slug AS driver_slug,
    d.nationality, d.career_number,
    s.id AS season_id, s.year AS season_year,
    en.team_id, t.name AS team_name, t.slug AS team_slug,
    COALESCE(SUM(rd.points_awarded), 0)::numeric(10,2) AS points,
    COUNT(DISTINCT res.event_id) FILTER (
        WHERE COALESCE(rd.status, 'classified') NOT IN ('dns', 'withdrawn'))  AS races,
    COUNT(*) FILTER (WHERE rd.finish_position = 1
                       AND COALESCE(rd.status, 'classified') = 'classified')  AS wins,
    COUNT(*) FILTER (WHERE rd.finish_position BETWEEN 1 AND 3
                       AND COALESCE(rd.status, 'classified') = 'classified')  AS podiums,
    COUNT(*) FILTER (WHERE rd.pole_point
                       AND COALESCE(rd.status, 'classified') = 'classified')  AS poles
FROM   result_drivers rd
JOIN   results res ON res.id = rd.result_id
JOIN   entries en  ON en.id  = res.entry_id
JOIN   events  ev  ON ev.id  = res.event_id
JOIN   seasons s   ON s.id   = ev.season_id
JOIN   drivers d   ON d.id   = rd.driver_id
LEFT   JOIN teams t ON t.id = en.team_id
WHERE  ev.kind = 'sprint'
GROUP  BY d.id, s.id, s.year, en.team_id, t.name, t.slug;

GRANT SELECT ON sprint_cup_standings TO anon, authenticated;


-- ---------- team standings ----------
-- Same split: points from both races, counters from features.
CREATE OR REPLACE VIEW team_standings AS
WITH per_driver_event AS (
    SELECT
        en.team_id, s.id AS season_id, ev.id AS event_id,
        (ev.kind <> 'sprint')               AS is_feature,
        COALESCE(rd.points_awarded, 0)::int AS driver_points,
        (ev.kind <> 'sprint' AND rd.finish_position = 1
            AND COALESCE(rd.status, 'classified') = 'classified') AS is_win,
        (ev.kind <> 'sprint' AND rd.finish_position BETWEEN 1 AND 3
            AND COALESCE(rd.status, 'classified') = 'classified') AS is_podium,
        (ev.kind <> 'sprint' AND rd.pole_point
            AND COALESCE(rd.status, 'classified') = 'classified') AS is_pole,
        (ev.kind <> 'sprint' AND rd.fastest_lap_point
            AND COALESCE(rd.status, 'classified') = 'classified') AS is_fl
    FROM   result_drivers rd
    JOIN   results res ON res.id = rd.result_id
    JOIN   entries en  ON en.id  = res.entry_id
    JOIN   events  ev  ON ev.id  = res.event_id
    JOIN   seasons s   ON s.id   = ev.season_id
    WHERE  en.team_id IS NOT NULL
),
team_adjustments AS (
    SELECT team_id, season_id,
           SUM(delta)::int                                       AS net,
           SUM(CASE WHEN delta < 0 THEN -delta ELSE 0 END)::int  AS deducted,
           SUM(CASE WHEN delta > 0 THEN  delta ELSE 0 END)::int  AS bonus
    FROM (
        SELECT en.team_id, ev.season_id,
               CASE WHEN p.penalty_type::text = 'points_bonus'
                    THEN  COALESCE(p.points_amount, 0)
                    ELSE -COALESCE(p.points_amount, 0) END AS delta
        FROM   penalties p
        JOIN   entries en ON en.id = p.entry_id
        JOIN   events  ev ON ev.id = p.event_id
        WHERE  p.penalty_type::text IN ('points_deduction', 'points_bonus')
          AND  p.points_amount IS NOT NULL AND p.driver_id IS NOT NULL AND en.team_id IS NOT NULL
        UNION ALL
        SELECT en.team_id, ev.season_id,
               CASE WHEN p.penalty_type::text = 'points_bonus'
                    THEN  COALESCE(p.points_amount, 0)
                    ELSE -COALESCE(p.points_amount, 0) END AS delta
        FROM   penalties p
        JOIN   entries en ON en.id = p.entry_id
        JOIN   events  ev ON ev.id = p.event_id
        JOIN   entry_drivers ed ON ed.entry_id = en.id
        WHERE  p.penalty_type::text IN ('points_deduction', 'points_bonus')
          AND  p.points_amount IS NOT NULL AND p.driver_id IS NULL AND en.team_id IS NOT NULL
    ) x
    GROUP  BY team_id, season_id
)
SELECT
    t.id AS team_id, t.name AS team_name, t.slug AS team_slug,
    s.id AS season_id, s.year AS season_year,
    ts.manufacturer_id, m.name AS manufacturer_name, m.brand_color, m.logo_url AS manufacturer_logo_url,
    (SUM(pde.driver_points) + COALESCE(MAX(adj.net), 0))::int AS points,
    COALESCE(MAX(adj.deducted), 0)                     AS points_deducted,
    COALESCE(MAX(adj.bonus), 0)                        AS points_bonus,
    COUNT(DISTINCT pde.event_id) FILTER (WHERE pde.is_feature) AS races,
    COUNT(*) FILTER (WHERE pde.is_win)                 AS wins,
    COUNT(*) FILTER (WHERE pde.is_podium)              AS podiums,
    COUNT(*) FILTER (WHERE pde.is_pole)                AS poles,
    COUNT(*) FILTER (WHERE pde.is_fl)                  AS fastest_laps,
    -- Appended: the feature-only half, for anything that must not count
    -- the sprint.
    (SUM(pde.driver_points) FILTER (WHERE pde.is_feature)
        + COALESCE(MAX(adj.net), 0))::int              AS feature_points
FROM   teams t
JOIN   per_driver_event pde ON pde.team_id = t.id
JOIN   seasons          s   ON s.id        = pde.season_id
LEFT   JOIN team_seasons   ts ON ts.team_id  = t.id AND ts.season_id = s.id
LEFT   JOIN manufacturers  m  ON m.id        = ts.manufacturer_id
LEFT   JOIN team_adjustments adj ON adj.team_id = t.id AND adj.season_id = s.id
GROUP  BY t.id, s.id, s.year, ts.manufacturer_id, m.name, m.brand_color, m.logo_url;

GRANT SELECT ON team_standings TO anon, authenticated;


-- ---------- check ----------
-- Season one must be identical: every event in it is a feature, so
-- points and feature_points agree and sprint_points is zero. Any row
-- here is a problem.
SELECT ds.driver_name, ds.points, ds.feature_points, ds.sprint_points
FROM   driver_standings ds
JOIN   seasons s ON s.id = ds.season_id
WHERE  s.name = 'GTEC Championship Season 1'
  AND  (ds.points <> ds.feature_points OR ds.sprint_points <> 0)
ORDER  BY ds.driver_name;

-- The season one top five, to eyeball against what the site shows now.
SELECT ds.driver_name, ds.points, ds.races, ds.wins, ds.podiums, ds.poles, ds.fastest_laps
FROM   driver_standings ds
JOIN   seasons s ON s.id = ds.season_id
WHERE  s.name = 'GTEC Championship Season 1'
ORDER  BY ds.points DESC, ds.wins DESC
LIMIT  5;

-- And the teams top three.
SELECT t.team_name, t.points, t.feature_points, t.races, t.wins
FROM   team_standings t
JOIN   seasons s ON s.id = t.season_id
WHERE  s.name = 'GTEC Championship Season 1'
ORDER  BY t.points DESC
LIMIT  3;

-- The Sprint Cup is empty until a sprint is run.
SELECT count(*) AS sprint_cup_rows FROM sprint_cup_standings;
