-- ============================================================
-- 218 When a team may change its own manufacturer
--
-- A team leader can already edit their team's bio, home country and
-- founded date from the portal, by the policy in 24. Between seasons
-- they should be able to change the marque the team runs too, rather
-- than queueing behind an admin for something that is theirs to decide.
--
-- Same window as everything else: open only when no season is active.
-- Once a season is running the grid is set, and a marque change would
-- rewrite what every one of that team's drivers is shown as racing,
-- because the trigger from 11 syncs a driver's manufacturer to their
-- team's.
--
-- A trigger rather than a rule in the page, for the same reason as
-- 215: the policy from 24 lets a leader update their team's row and
-- leaves the choice of columns to the application. That is fine for a
-- bio and not fine for the marque a whole team races under.
--
-- Nothing here touches team_seasons. A season's registration keeps the
-- marque it was registered with, so changing the team now affects the
-- next registration, not a season already raced. That is the point:
-- season one's results stay as they were run.
-- ============================================================

CREATE OR REPLACE FUNCTION team_manufacturer_change_window()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.manufacturer_id IS NOT DISTINCT FROM OLD.manufacturer_id THEN
        RETURN NEW;
    END IF;

    IF has_role('admin') THEN RETURN NEW; END IF;

    IF NOT is_team_window_open() THEN
        RAISE EXCEPTION
            'Manufacturer changes are closed while a season is running. Ask an admin.';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_team_manufacturer_window ON teams;
CREATE TRIGGER trg_team_manufacturer_window
    BEFORE UPDATE OF manufacturer_id ON teams
    FOR EACH ROW EXECUTE FUNCTION team_manufacturer_change_window();
