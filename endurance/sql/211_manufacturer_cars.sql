-- ============================================================
-- 211 A manufacturer's Gr.3 cars, and who runs which
--
-- From season 2, a competitor is not stuck with the one car named on
-- the manufacturer: they choose any Gr.3 car that manufacturer makes.
--
-- Three pieces. A list of cars per manufacturer, which an admin keeps.
-- A choice on the team for the season, because the team picks and the
-- whole team runs it. And the same choice on the driver, for the
-- roughly half of the grid who race solo and have no team to pick for
-- them.
--
-- The choice is locked for the season in the same way the manufacturer
-- is: a team's car lives on its team_seasons row, so changing it next
-- season is a new row rather than an edit.
--
-- Nothing is forced. Both columns are nullable and everything falls
-- back to manufacturers.car_name exactly as it does today, so a
-- manufacturer whose cars have not been listed yet, or a team that has
-- not chosen, behaves as it always has.
-- ============================================================

CREATE TABLE IF NOT EXISTS manufacturer_cars (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    manufacturer_id uuid NOT NULL REFERENCES manufacturers(id) ON DELETE CASCADE,
    -- Written exactly as GT7 writes it, because this is what appears on
    -- the timing board and in results next to a driver's name.
    name            text NOT NULL,
    sort_order      int  NOT NULL DEFAULT 100,
    -- Gran Turismo adds and retires cars. Retiring one keeps the name
    -- readable on past results instead of leaving a dangling reference.
    is_active       boolean NOT NULL DEFAULT true,
    created_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (manufacturer_id, name),
    CHECK (length(btrim(name)) > 0)
);

CREATE INDEX IF NOT EXISTS manufacturer_cars_mfr_idx
    ON manufacturer_cars (manufacturer_id, sort_order, name);

ALTER TABLE manufacturer_cars ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "public read manufacturer cars" ON manufacturer_cars;
CREATE POLICY "public read manufacturer cars" ON manufacturer_cars
    FOR SELECT USING (true);

DROP POLICY IF EXISTS "admin writes manufacturer cars" ON manufacturer_cars;
CREATE POLICY "admin writes manufacturer cars" ON manufacturer_cars
    FOR ALL TO authenticated
    USING (has_role('admin')) WITH CHECK (has_role('admin'));

GRANT SELECT ON manufacturer_cars TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON manufacturer_cars TO authenticated;


-- Seed each manufacturer's existing nominated car, so the list starts
-- with the car that manufacturer has been running rather than empty.
-- The rest are added in admin, from the game.
INSERT INTO manufacturer_cars (manufacturer_id, name, sort_order)
SELECT m.id, btrim(m.car_name), 10
FROM   manufacturers m
WHERE  m.car_name IS NOT NULL
  AND  length(btrim(m.car_name)) > 0
ON CONFLICT (manufacturer_id, name) DO NOTHING;


-- ----- who runs which -----

ALTER TABLE team_seasons
    ADD COLUMN IF NOT EXISTS car_id uuid REFERENCES manufacturer_cars(id) ON DELETE SET NULL;

ALTER TABLE drivers
    ADD COLUMN IF NOT EXISTS car_id uuid REFERENCES manufacturer_cars(id) ON DELETE SET NULL;

COMMENT ON COLUMN team_seasons.car_id IS
    'The Gr.3 car this team runs for this season. Null falls back to manufacturers.car_name.';
COMMENT ON COLUMN drivers.car_id IS
    'A solo driver''s chosen Gr.3 car. Ignored for drivers in a team, whose car comes from team_seasons.';


-- A car has to belong to the manufacturer it is being run under.
-- Foreign keys cannot express that on their own, since it spans two
-- tables, so it is a trigger.
CREATE OR REPLACE FUNCTION team_season_car_matches_manufacturer()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_car_mfr uuid;
BEGIN
    IF NEW.car_id IS NULL THEN RETURN NEW; END IF;
    SELECT manufacturer_id INTO v_car_mfr FROM manufacturer_cars WHERE id = NEW.car_id;
    IF v_car_mfr IS DISTINCT FROM NEW.manufacturer_id THEN
        RAISE EXCEPTION
            'That car is not made by the manufacturer this team is registered with for the season.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_team_season_car ON team_seasons;
CREATE TRIGGER trg_team_season_car
    BEFORE INSERT OR UPDATE OF car_id, manufacturer_id ON team_seasons
    FOR EACH ROW EXECUTE FUNCTION team_season_car_matches_manufacturer();


-- The same rule for a solo driver, but it clears instead of refusing.
-- A driver changing manufacturer is a legitimate thing to do between
-- seasons, and blocking it to protect a car choice would be the tail
-- wagging the dog. They pick again.
CREATE OR REPLACE FUNCTION driver_car_matches_manufacturer()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_car_mfr uuid;
BEGIN
    IF NEW.car_id IS NULL THEN RETURN NEW; END IF;
    SELECT manufacturer_id INTO v_car_mfr FROM manufacturer_cars WHERE id = NEW.car_id;
    IF v_car_mfr IS DISTINCT FROM NEW.current_manufacturer_id THEN
        NEW.car_id := NULL;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_driver_car ON drivers;
CREATE TRIGGER trg_driver_car
    BEFORE INSERT OR UPDATE OF car_id, current_manufacturer_id ON drivers
    FOR EACH ROW EXECUTE FUNCTION driver_car_matches_manufacturer();
