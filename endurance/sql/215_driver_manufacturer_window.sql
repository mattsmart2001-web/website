-- ============================================================
-- 215 A free agent changes their own manufacturer too
--
-- 214 gave a free agent their car, between seasons only. The same
-- applies to the marque itself: a driver with no team chooses who they
-- race for in the off-season, and once a season is active the grid is
-- set and an admin makes any change.
--
-- This supersedes 214's trigger rather than sitting beside it, because
-- one function deciding both keeps the rule in one place.
--
-- Three things it has to leave alone:
--
--   Joining or leaving a team moves the manufacturer with it, by the
--   trigger from 11. That has its own window already, on the join and
--   leave paths, so a statement that changes current_team_id is passed
--   through rather than double-judged here.
--
--   Admin changes any of it, in or out of season.
--
--   The manufacturer check from 211 runs first, by name ordering, so a
--   car that the new marque does not make is already cleared by the
--   time this sees the row.
-- ============================================================

CREATE OR REPLACE FUNCTION driver_self_change_window()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- The team's car is the team's. Anything set on the driver is noise.
    IF NEW.current_team_id IS NOT NULL THEN
        NEW.car_id := NULL;
    END IF;

    IF has_role('admin') THEN RETURN NEW; END IF;

    -- A team move carries the manufacturer with it and is judged on its
    -- own path, not here.
    IF NEW.current_team_id IS DISTINCT FROM OLD.current_team_id THEN
        RETURN NEW;
    END IF;

    IF (NEW.car_id IS DISTINCT FROM OLD.car_id
        OR NEW.current_manufacturer_id IS DISTINCT FROM OLD.current_manufacturer_id)
       AND NOT is_team_window_open() THEN
        RAISE EXCEPTION
            'Manufacturer and car changes are closed while a season is running. Ask an admin.';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_driver_car_window ON drivers;
DROP TRIGGER IF EXISTS trg_driver_self_change ON drivers;
CREATE TRIGGER trg_driver_self_change
    BEFORE UPDATE OF car_id, current_manufacturer_id, current_team_id ON drivers
    FOR EACH ROW EXECUTE FUNCTION driver_self_change_window();

-- 214's function is no longer attached to anything.
DROP FUNCTION IF EXISTS driver_car_change_window();
