-- ============================================================
-- 213 A car preference on the application
--
-- The application already asks which manufacturer someone would like.
-- Now that a manufacturer means a range rather than one car, it can
-- ask which of its Gr.3 cars they would like to run.
--
-- It is a preference, not a pick. The manufacturer on an application
-- is not a promise either: a marque may be oversubscribed, or the grid
-- may need balancing, and an admin moves them. The binding choice is
-- made when the driver record is created, and can be changed up to the
-- point the season starts.
--
-- Nullable, so every application already submitted is untouched and a
-- new one may simply not say.
-- ============================================================

ALTER TABLE applications
    ADD COLUMN IF NOT EXISTS preferred_car_id uuid
        REFERENCES manufacturer_cars(id) ON DELETE SET NULL;

COMMENT ON COLUMN applications.preferred_car_id IS
    'Which of the preferred manufacturer''s Gr.3 cars the applicant would like. A preference only; the binding choice is drivers.car_id or team_seasons.car_id.';


-- The car has to be one that manufacturer makes. Anyone may insert an
-- application, so this is not a formality: without it a hand-made POST
-- could pair a Porsche with a Ferrari and the admin screen would show
-- a pairing that cannot happen. It clears rather than refuses, because
-- a mismatch should never cost someone their application.
CREATE OR REPLACE FUNCTION application_car_matches_manufacturer()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_car_mfr uuid;
BEGIN
    IF NEW.preferred_car_id IS NULL THEN RETURN NEW; END IF;
    SELECT manufacturer_id INTO v_car_mfr
    FROM   manufacturer_cars WHERE id = NEW.preferred_car_id;
    IF v_car_mfr IS DISTINCT FROM NEW.preferred_manufacturer_id THEN
        NEW.preferred_car_id := NULL;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_application_car ON applications;
CREATE TRIGGER trg_application_car
    BEFORE INSERT OR UPDATE OF preferred_car_id, preferred_manufacturer_id ON applications
    FOR EACH ROW EXECUTE FUNCTION application_car_matches_manufacturer();
