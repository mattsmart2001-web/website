-- ============================================================
-- 244 The registration follows the marque, while the season is unraced
--
-- A team's marque lives in two places. teams.manufacturer_id is what
-- the team runs now, and is what the team page and a driver's profile
-- show. team_seasons.manufacturer_id is what the team is registered
-- with FOR A SEASON, and is what builds an entry. Changing the first
-- does not change the second.
--
-- 218 made that deliberate, and it was right to:
--
--     "Nothing here touches team_seasons. A season's registration
--      keeps the marque it was registered with, so changing the team
--      now affects the next registration, not a season already raced.
--      That is the point: season one's results stay as they were run."
--
-- The flaw is not the rule, it is that the rule has no exception for a
-- season that has not been raced yet. Pre-season, a team changing
-- marque means the change should carry: there is no result to protect,
-- and the registration is a plan rather than a record.
--
-- Left as it was, the two drift apart in silence. Five of this
-- league's teams had drifted before anybody noticed, and the way it
-- surfaced was a driver appearing on live timing in a McLaren while
-- their profile, their team page and their own memory all said AMG.
-- Nothing looked broken. Registration was faithfully reporting a
-- registration nobody had revisited, and re-registering could never
-- fix it, because re-registering reads the very thing that is wrong.
--
-- So: when a team's marque changes, every registration of that team
-- for a season with NO results follows it. A season with results is
-- untouched, which keeps 218's guarantee intact and puts season one
-- permanently out of reach.
--
-- The season's car pick is cleared at the same time, because a car
-- belongs to a manufacturer and 211's trigger would refuse the pair
-- otherwise. 211 already does exactly this for a driver, and for the
-- same reason: "A driver changing manufacturer is a legitimate thing
-- to do between seasons, and blocking it to protect a car choice
-- would be the tail wagging the dog. They pick again."
--
-- Existing entries are NOT rewritten here. Registration is the source;
-- an entry is a snapshot of it. 242's Refresh Cars is what pushes a
-- corrected registration onto entries that already exist, and keeping
-- the two steps separate is what stops this reaching a raced round.
-- ============================================================


-- ---------- the registration follows ----------
CREATE OR REPLACE FUNCTION public.team_marque_follows_into_unraced_seasons()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NEW.manufacturer_id IS NOT DISTINCT FROM OLD.manufacturer_id THEN
        RETURN NULL;
    END IF;

    -- Nothing to follow with. Clearing a team's marque should not
    -- blank a registration that still says something useful.
    IF NEW.manufacturer_id IS NULL THEN
        RETURN NULL;
    END IF;

    UPDATE team_seasons ts
       SET manufacturer_id = NEW.manufacturer_id,
           -- The old pick is a car of the old marque, so it cannot
           -- survive the change. 211's trigger would refuse the pair.
           car_id          = NULL
     WHERE ts.team_id = NEW.id
       AND ts.manufacturer_id IS DISTINCT FROM NEW.manufacturer_id
       AND NOT EXISTS (
             SELECT 1
             FROM   events  e
             JOIN   results r ON r.event_id = e.id
             WHERE  e.season_id = ts.season_id);

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_team_marque_follows ON teams;
CREATE TRIGGER trg_team_marque_follows
    AFTER UPDATE OF manufacturer_id ON teams
    FOR EACH ROW EXECUTE FUNCTION public.team_marque_follows_into_unraced_seasons();


-- ---------- what has already drifted ----------
-- The trigger only catches changes from here on. This names the ones
-- that drifted before it existed, and is what admin shows so a drift
-- is noticed on the Entries panel rather than on a race night.
CREATE OR REPLACE FUNCTION public.team_marque_drift(p_season_id uuid DEFAULT NULL)
RETURNS TABLE (
    team_id      uuid,
    team_name    text,
    season_id    uuid,
    marque_now   text,
    registered   text,
    season_car   text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT t.id, t.name, ts.season_id, mt.name, mts.name, mc.name
    FROM   team_seasons ts
    JOIN   teams t  ON t.id = ts.team_id
    LEFT   JOIN manufacturers     mt  ON mt.id  = t.manufacturer_id
    LEFT   JOIN manufacturers     mts ON mts.id = ts.manufacturer_id
    LEFT   JOIN manufacturer_cars mc  ON mc.id  = ts.car_id
    WHERE  (p_season_id IS NULL OR ts.season_id = p_season_id)
      AND  t.manufacturer_id IS NOT NULL
      AND  t.manufacturer_id IS DISTINCT FROM ts.manufacturer_id
      -- A raced season's registration is the record of what was run,
      -- not a drift to correct.
      AND  NOT EXISTS (
             SELECT 1
             FROM   events  e
             JOIN   results r ON r.event_id = e.id
             WHERE  e.season_id = ts.season_id)
    ORDER  BY t.name;
$$;

GRANT EXECUTE ON FUNCTION public.team_marque_drift(uuid) TO authenticated;


-- ---------- the ones that drifted before today ----------
-- Idempotent, and bounded by the same two guards as the trigger: a
-- team with no marque is skipped, and a season with any result is out
-- of reach.
UPDATE team_seasons ts
   SET manufacturer_id = t.manufacturer_id,
       car_id          = NULL
  FROM teams t
 WHERE t.id = ts.team_id
   AND t.manufacturer_id IS NOT NULL
   AND t.manufacturer_id IS DISTINCT FROM ts.manufacturer_id
   AND NOT EXISTS (
         SELECT 1
         FROM   events  e
         JOIN   results r ON r.event_id = e.id
         WHERE  e.season_id = ts.season_id);


-- ---------- check ----------
-- Should be empty. Anything left is a team whose own marque is unset,
-- which the trigger cannot help with and which has to be decided.
SELECT * FROM public.team_marque_drift();

-- And the teams with no marque at all, which is the remaining gap.
SELECT t.name AS team_with_no_marque
FROM   teams t
WHERE  t.manufacturer_id IS NULL
ORDER  BY t.name;
