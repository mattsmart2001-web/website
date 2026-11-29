-- ============================================================
-- 219 A solo driver's marque comes from the entry, not from today
--
-- Reported by a driver the evening the transfer window opened: he
-- raced season one in a BMW, joined a Porsche team, and season one's
-- tables began showing him as a Porsche driver. His 102 points moved
-- marque with him and the manufacturers championship changed.
--
-- The cause is here. driver_season_team takes the marque from the
-- team's registration for that season, which is right and stays put.
-- But 109 of the 194 drivers on record raced as solo entries with no
-- team, so team_seasons gave them nothing and this view returned null.
-- The standings page filled that null from the driver's CURRENT record,
-- which was harmless all season because nobody could move, and became
-- wrong the moment they could.
--
-- The entry already knows. entries.manufacturer_id is written when the
-- grid is generated, from whatever the driver was racing at the time,
-- and it never changes afterwards. It covers 106 of those 109; the
-- other three have no marque recorded anywhere and will now show none,
-- which is the truth rather than a guess.
--
-- Nothing is rewritten. No historic row is touched. The view simply
-- stops reaching into the present for an answer the past already has.
-- ============================================================

CREATE OR REPLACE VIEW driver_standings AS
WITH driver_season_team AS (
    SELECT DISTINCT ON (rd.driver_id, s.id)
        rd.driver_id, s.id AS season_id, en.team_id,
        -- A team's drivers take the marque the team was registered
        -- with. Everyone else takes the marque written on the entry
        -- they raced, which is the only record of what a solo driver
        -- actually ran.
        COALESCE(ts.manufacturer_id, en.manufacturer_id) AS manufacturer_id
    FROM   result_drivers rd
    JOIN   results res ON res.id = rd.result_id
    JOIN   entries en  ON en.id  = res.entry_id
    JOIN   events  ev  ON ev.id  = res.event_id
    JOIN   seasons s   ON s.id   = ev.season_id
    LEFT   JOIN team_seasons ts ON ts.team_id = en.team_id AND ts.season_id = s.id
    ORDER  BY rd.driver_id, s.id, ev.starts_at DESC
),
-- Every points adjustment (deduction or bonus), signed, resolved to the
-- driver(s) it affects — a whole-entry adjustment cascades per driver.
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
    (COALESCE(SUM(rd.points_awarded), 0) + COALESCE(MAX(adj.net), 0))::numeric(10,2) AS points,
    COALESCE(MAX(adj.deducted), 0)                      AS points_deducted,
    COUNT(DISTINCT res.event_id) FILTER (
        WHERE COALESCE(rd.status, 'classified') NOT IN ('dns', 'withdrawn'))            AS races,
    COUNT(*) FILTER (WHERE rd.finish_position = 1
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS wins,
    COUNT(*) FILTER (WHERE rd.finish_position BETWEEN 1 AND 3
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS podiums,
    COUNT(*) FILTER (WHERE rd.pole_point
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS poles,
    COUNT(*) FILTER (WHERE rd.fastest_lap_point
                       AND COALESCE(rd.status, 'classified') = 'classified')           AS fastest_laps,
    -- Appended at the end so CREATE OR REPLACE VIEW accepts the new column.
    COALESCE(MAX(adj.bonus), 0)                         AS points_bonus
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
