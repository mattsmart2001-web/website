-- ============================================================
-- 214 When a driver may change their own car
--
-- A free agent picks any Gr.3 car their manufacturer makes, and from
-- the portal they may do it only between seasons: the same window that
-- governs team moves. Once a season is active the grid is set, and an
-- admin makes any change from there.
--
-- This is a trigger rather than a rule in the page, because the policy
-- on drivers lets someone update their own row and leaves the choice of
-- columns to the application. That is fine for a bio. It is not fine
-- for the car someone races, which decides what the timing board and
-- the results show.
--
-- Two rules, and they follow 211: a driver in a team has their choice
-- cleared rather than refused, because the team picks the car its
-- drivers run and arguing about it helps nobody. A change outside the
-- window is refused, because silently ignoring it would leave someone
-- believing they had changed car.
-- ============================================================

CREATE OR REPLACE FUNCTION driver_car_change_window()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- The team's car is the team's. Anything set on the driver is noise.
    IF NEW.current_team_id IS NOT NULL THEN
        NEW.car_id := NULL;
        RETURN NEW;
    END IF;

    IF NEW.car_id IS NOT DISTINCT FROM OLD.car_id THEN RETURN NEW; END IF;

    -- Admin changes it whenever it needs changing, in or out of season.
    IF has_role('admin') THEN RETURN NEW; END IF;

    IF NOT is_team_window_open() THEN
        RAISE EXCEPTION
            'Car changes are closed while a season is running. Ask an admin.';
    END IF;

    RETURN NEW;
END;
$$;

-- Fires after 211's manufacturer check, which the name ordering gives us:
-- trg_driver_car runs first and clears a car the manufacturer does not
-- make, then this one decides whether the change is allowed at all.
DROP TRIGGER IF EXISTS trg_driver_car_window ON drivers;
CREATE TRIGGER trg_driver_car_window
    BEFORE UPDATE OF car_id, current_team_id ON drivers
    FOR EACH ROW EXECUTE FUNCTION driver_car_change_window();
