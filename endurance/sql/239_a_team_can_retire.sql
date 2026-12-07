-- ============================================================
-- 239 A team can retire
--
-- There was no way to put a team away. Delete was the only button,
-- and on any team that has raced the database refuses it, correctly:
-- entries.team_id is the one reference to a team with no ON DELETE
-- action, and an entry carries the result, the points and the
-- standings. So a folded team stayed in every picker forever.
--
-- This is the same answer manufacturer_cars already uses. Retire it
-- rather than delete it: the name stays readable everywhere it has
-- ever appeared, and it simply stops being offered.
--
-- What retiring does NOT do is the point of it. It touches no entry,
-- no result, no standing and no past season's registration. A
-- retired team's page, its history and its drivers' records read
-- exactly as they did. Season one is not altered by running this at
-- all: the column arrives true on every existing row.
--
-- Where it bites is the three places a team gets offered:
--
--   * team_open_seats, the portal's Find a Team, handled here
--   * the admin driver form's team picker, handled in the page
--   * registering teams to a season, handled in the page
--
-- Running this twice is safe.
-- ============================================================

ALTER TABLE teams
    ADD COLUMN IF NOT EXISTS is_active boolean NOT NULL DEFAULT true;

COMMENT ON COLUMN teams.is_active IS
    'False for a folded team. Keeps the name readable in every result it has ever appeared in while taking it out of the pickers: Find a Team, the driver form and season registration. Never affects entries, results or standings.';

CREATE INDEX IF NOT EXISTS teams_active_idx ON teams (is_active) WHERE is_active;


-- ---------- Find a Team stops offering a folded team ----------
-- The view is 23's, with one WHERE added and is_active carried out
-- so the admin side can read it from the same place.
DROP VIEW IF EXISTS team_open_seats;
CREATE VIEW team_open_seats AS
SELECT
    t.id                          AS team_id,
    t.name                        AS team_name,
    t.slug                        AS team_slug,
    t.bio                         AS team_bio,
    t.max_drivers                 AS max_drivers,
    COALESCE(c.driver_count, 0)   AS driver_count,
    t.max_drivers - COALESCE(c.driver_count, 0) AS open_seats,
    t.leader_driver_id            AS leader_driver_id,
    lead.display_name             AS leader_name,
    lead.slug                     AS leader_slug,
    lead.psn_id                   AS leader_psn,
    m.id                          AS manufacturer_id,
    m.name                        AS manufacturer_name,
    m.brand_color                 AS brand_color,
    m.logo_url                    AS manufacturer_logo_url
FROM   teams t
LEFT JOIN (
    SELECT current_team_id, COUNT(*) AS driver_count
    FROM   drivers
    WHERE  current_team_id IS NOT NULL
    GROUP  BY current_team_id
) c ON c.current_team_id = t.id
LEFT JOIN drivers      lead ON lead.id = t.leader_driver_id
LEFT JOIN manufacturers m   ON m.id    = t.manufacturer_id
WHERE  t.is_active;

GRANT SELECT ON team_open_seats TO anon, authenticated;


-- ---------- check ----------
-- Every existing team is active, so nothing has changed for anybody.
SELECT count(*) FILTER (WHERE is_active)     AS active,
       count(*) FILTER (WHERE NOT is_active) AS retired
FROM   teams;

-- Find a Team still offers exactly what it did.
SELECT count(*) AS teams_with_a_seat FROM team_open_seats WHERE open_seats > 0;

-- The teams that cannot be deleted, which are the ones this is for.
-- Each has raced, so each keeps its results whatever happens here.
SELECT t.name, count(DISTINCT e.id) AS entries, count(DISTINCT r.id) AS results
FROM   teams t
JOIN   entries e ON e.team_id = t.id
LEFT   JOIN results r ON r.entry_id = e.id
GROUP  BY t.name
ORDER  BY results DESC, t.name;
