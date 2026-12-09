-- ============================================================
-- 247 A team's marque reaches its drivers, and the grid
--
-- 11 settled the rule years ago, in its own first line: "Team is the
-- source of truth: when a driver is on a team, their
-- current_manufacturer_id is auto-synced to the team's manufacturer."
--
-- Its trigger is on DRIVERS, firing when a driver's team or marque
-- changes. Nothing fires when the TEAM changes its marque. So the rule
-- holds the moment somebody joins and never again: a team switching
-- from Porsche to BMW leaves every existing member on Porsche, for
-- ever, with no warning and nothing out of place to look at.
--
-- This is the third time today the same shape of fault has turned up.
-- 244 was the season registration not following the team. 245 was the
-- entry not following the registration. This is the driver not
-- following the team. Each link in the chain was written once, at the
-- point where something is created, and never revisited when the thing
-- above it moved.
--
-- So a team changing marque now carries, in one statement:
--
--   its drivers      -> current_manufacturer_id, and their personal car
--                       is cleared by 215's existing trigger on the way
--                       through, because the team's car is the team's
--   its entries      -> every round that has not been raced, so nobody
--                       has to press Refresh Cars to finish the job
--
-- Order matters and is relied on. 244's trigger is named
-- trg_team_marque_follows and this one trg_team_marque_reaches_the_grid,
-- and Postgres fires row triggers of the same event in alphabetical
-- order, so the season registration is already correct by the time the
-- entries are read from it. Renaming either breaks that, which is why
-- it is written down here.
--
-- Raced rounds are untouchable, by the same two guards as 244: not
-- locked, and no results. Season one cannot be reached.
--
-- Refresh Cars (242) is not retired by this. It is still what fixes an
-- entry whose source changed some other way, a free agent above all,
-- and 245's banner still names anything that has slipped.
-- ============================================================


CREATE OR REPLACE FUNCTION public.team_marque_reaches_its_drivers()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NEW.manufacturer_id IS NOT DISTINCT FROM OLD.manufacturer_id THEN
        RETURN NULL;
    END IF;

    -- ---------- the drivers ----------
    -- 11's own rule, applied when the team is what moved. A team with
    -- no marque leaves its drivers alone rather than blanking them:
    -- clearing a team's marque is not a statement about what its
    -- drivers race.
    IF NEW.manufacturer_id IS NOT NULL THEN
        UPDATE drivers d
           SET current_manufacturer_id = NEW.manufacturer_id
         WHERE d.current_team_id = NEW.id
           AND d.current_manufacturer_id IS DISTINCT FROM NEW.manufacturer_id;
    END IF;

    -- ---------- the grid ----------
    -- Read through team_seasons rather than NEW.manufacturer_id, because
    -- the registration is what an entry is built from and 68's sibling
    -- trigger entries_mfr_lock insists the two agree. 244's trigger has
    -- already brought it into line by the time this runs.
    UPDATE entries en
       SET manufacturer_id = ts.manufacturer_id,
           car_model       = COALESCE(NULLIF(btrim(mc.name),    ''),
                                      NULLIF(btrim(m.car_name), ''),
                                      NULLIF(btrim(m.name),     ''),
                                      'TBC')
      FROM events e
      JOIN team_seasons ts
           ON  ts.team_id   = NEW.id
           AND ts.season_id = e.season_id
      LEFT JOIN manufacturer_cars mc ON mc.id = ts.car_id
      LEFT JOIN manufacturers     m  ON m.id  = ts.manufacturer_id
     WHERE en.event_id = e.id
       AND en.team_id  = NEW.id
       AND NOT COALESCE(e.is_locked, false)
       AND NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id);

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_team_marque_reaches_the_grid ON teams;
CREATE TRIGGER trg_team_marque_reaches_the_grid
    AFTER UPDATE OF manufacturer_id ON teams
    FOR EACH ROW EXECUTE FUNCTION public.team_marque_reaches_its_drivers();


-- ---------- the drivers who already drifted ----------
-- Everyone currently on a team whose marque is not their team's. The
-- trigger only catches changes from here on, and this is the backlog it
-- cannot see.
UPDATE drivers d
   SET current_manufacturer_id = t.manufacturer_id
  FROM teams t
 WHERE t.id = d.current_team_id
   AND t.manufacturer_id IS NOT NULL
   AND d.current_manufacturer_id IS DISTINCT FROM t.manufacturer_id;


-- ---------- who is still out of step ----------
-- The rule, as a question anyone can ask. Should always be empty.
CREATE OR REPLACE FUNCTION public.driver_marque_drift()
RETURNS TABLE (
    display_name text,
    team_name    text,
    driver_says  text,
    team_says    text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT d.display_name, t.name, md.name, mt.name
    FROM   drivers d
    JOIN   teams   t  ON t.id = d.current_team_id
    LEFT   JOIN manufacturers md ON md.id = d.current_manufacturer_id
    LEFT   JOIN manufacturers mt ON mt.id = t.manufacturer_id
    WHERE  t.manufacturer_id IS NOT NULL
      AND  d.current_manufacturer_id IS DISTINCT FROM t.manufacturer_id
    ORDER  BY t.name, d.display_name;
$$;

GRANT EXECUTE ON FUNCTION public.driver_marque_drift() TO authenticated;


-- ---------- check ----------
-- Both should be empty.
SELECT * FROM public.driver_marque_drift();
SELECT * FROM public.team_marque_drift();
