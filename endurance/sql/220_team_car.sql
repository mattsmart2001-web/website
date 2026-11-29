-- ============================================================
-- 220 A team's car lives on the team, not only on a registration
--
-- 211 put the car on team_seasons, which is right for the record: a
-- season says what that team ran that year, and it never changes
-- afterwards. But it left nowhere to say what a team runs NOW. A team
-- created in the off-season has no registration yet, so admin had a
-- Manufacturer field and no Car field beside it, and a team leader had
-- no way to choose at all.
--
-- The marque already works the way this should: teams.manufacturer_id
-- is what the team currently runs, and registering them for a season
-- copies it onto team_seasons. The car now does the same.
--
-- Nothing about the season record changes. team_seasons.car_id stays
-- the authority for what was run, this is only what gets carried in.
--
-- Supersedes 218's trigger, which judged the marque alone. One
-- function now covers both, because the two move together: a car only
-- means anything against the marque that makes it.
-- ============================================================

ALTER TABLE teams
    ADD COLUMN IF NOT EXISTS car_id uuid
        REFERENCES manufacturer_cars(id) ON DELETE SET NULL;

COMMENT ON COLUMN teams.car_id IS
    'The Gr.3 car this team currently runs. Copied onto team_seasons.car_id when the team is registered for a season. Null falls back to the manufacturer''s nominated car.';


CREATE OR REPLACE FUNCTION team_marque_and_car_window()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_car_mfr   uuid;
    v_requested boolean;
BEGIN
    -- Judged on what was asked for, before any correcting below, so a
    -- change the trigger itself makes cannot be mistaken for the user's.
    v_requested := (NEW.manufacturer_id IS DISTINCT FROM OLD.manufacturer_id)
                OR (NEW.car_id          IS DISTINCT FROM OLD.car_id);

    -- A car has to be one the marque makes. Cleared rather than refused:
    -- changing marque between seasons is a legitimate thing to do, and
    -- blocking it to protect a car choice would be the tail wagging the
    -- dog. They pick again.
    IF NEW.car_id IS NOT NULL THEN
        SELECT manufacturer_id INTO v_car_mfr
        FROM   manufacturer_cars WHERE id = NEW.car_id;
        IF v_car_mfr IS DISTINCT FROM NEW.manufacturer_id THEN
            NEW.car_id := NULL;
        END IF;
    END IF;

    IF NOT v_requested THEN RETURN NEW; END IF;
    IF has_role('admin') THEN RETURN NEW; END IF;

    IF NOT is_team_window_open() THEN
        RAISE EXCEPTION
            'Manufacturer and car changes are closed while a season is running. Ask an admin.';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_team_manufacturer_window ON teams;
DROP TRIGGER IF EXISTS trg_team_marque_car ON teams;
CREATE TRIGGER trg_team_marque_car
    BEFORE INSERT OR UPDATE OF manufacturer_id, car_id ON teams
    FOR EACH ROW EXECUTE FUNCTION team_marque_and_car_window();

DROP FUNCTION IF EXISTS team_manufacturer_change_window();


-- An INSERT has no OLD row, so the window check above would compare
-- against nothing. A team being created is an admin action anyway, and
-- creating one mid-season is legitimate, so only the marque match
-- applies on insert.
CREATE OR REPLACE FUNCTION team_marque_and_car_insert()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_car_mfr uuid;
BEGIN
    IF NEW.car_id IS NULL THEN RETURN NEW; END IF;
    SELECT manufacturer_id INTO v_car_mfr
    FROM   manufacturer_cars WHERE id = NEW.car_id;
    IF v_car_mfr IS DISTINCT FROM NEW.manufacturer_id THEN
        NEW.car_id := NULL;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_team_marque_car ON teams;
CREATE TRIGGER trg_team_marque_car
    BEFORE UPDATE OF manufacturer_id, car_id ON teams
    FOR EACH ROW EXECUTE FUNCTION team_marque_and_car_window();

DROP TRIGGER IF EXISTS trg_team_marque_car_insert ON teams;
CREATE TRIGGER trg_team_marque_car_insert
    BEFORE INSERT ON teams
    FOR EACH ROW EXECUTE FUNCTION team_marque_and_car_insert();


-- Seed each team with the car it is registered to run in the most
-- recent season it has a registration for, so nobody has to re-pick
-- something they already chose.
UPDATE teams t
SET    car_id = ts.car_id
FROM  (
    SELECT DISTINCT ON (ts.team_id) ts.team_id, ts.car_id
    FROM   team_seasons ts
    JOIN   seasons s ON s.id = ts.season_id
    WHERE  ts.car_id IS NOT NULL
    ORDER  BY ts.team_id, s.starts_on DESC
) ts
WHERE t.id = ts.team_id
  AND t.car_id IS DISTINCT FROM ts.car_id;
