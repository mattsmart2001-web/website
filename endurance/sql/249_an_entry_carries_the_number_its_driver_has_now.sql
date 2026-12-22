-- ============================================================
-- 249 An entry carries the number its driver has now
--
-- Registering the remaining solo drivers for round one failed on
-- entries_event_id_car_number_key and nobody was added at all.
--
-- A car number is unique per event, and an entry holds the number its
-- driver had WHEN IT WAS CREATED. Free a number from a driver who has
-- left, give it to somebody new, and that new driver now wants a number
-- an older entry on the round is still sitting on.
--
-- The driver-record constraint makes this certain rather than likely.
-- career_number is unique across drivers, so if the driver being added
-- owns #3 then the driver whose entry carries #3 cannot. The entry is
-- stale, not the driver. Here it was #3, #27, #44 and #57.
--
-- This is the same fault as 242, one column across: an entry is a
-- snapshot of its driver, and nothing re-read it. 242 fixed the car.
-- Numbers were left because nothing had gone wrong with them yet.
--
-- Two passes, and the order is the whole trick. Clearing every stale
-- number first means the second pass can hand numbers out without ever
-- colliding with one it is about to clear anyway. Doing it in one pass
-- fails the moment two entries want to swap numbers.
--
-- Raced rounds are untouchable by the usual two guards, not locked and
-- no results, so season one is out of reach and a number somebody
-- actually raced under is never rewritten. Entries carry their own
-- number precisely so history stays as it was run.
--
-- Scoped to sprints. A round is entered once on the sprint and 224's
-- mirror carries the numbers to the feature, which is also why the two
-- races cannot end up disagreeing.
-- ============================================================


-- ---------- what is stale, before anything moves ----------
CREATE OR REPLACE FUNCTION public.entry_number_drift()
RETURNS TABLE (
    event_name   text,
    entry        text,
    drivers      text,
    entry_says   int,
    drivers_have text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT e.name,
           COALESCE(t.name, 'solo entry'),
           (SELECT string_agg(d2.display_name, ', ' ORDER BY d2.display_name)
              FROM entry_drivers ed2 JOIN drivers d2 ON d2.id = ed2.driver_id
             WHERE ed2.entry_id = en.id),
           en.car_number,
           (SELECT string_agg(COALESCE(d3.career_number::text, 'none'), ', ')
              FROM entry_drivers ed3 JOIN drivers d3 ON d3.id = ed3.driver_id
             WHERE ed3.entry_id = en.id)
    FROM   entries en
    JOIN   events e  ON e.id = en.event_id
    LEFT   JOIN teams t ON t.id = en.team_id
    WHERE  e.kind = 'sprint'
      AND  NOT COALESCE(e.is_locked, false)
      AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
      AND  en.car_number IS NOT NULL
      AND  NOT EXISTS (
             SELECT 1 FROM entry_drivers ed JOIN drivers d ON d.id = ed.driver_id
             WHERE  ed.entry_id = en.id AND d.career_number = en.car_number)
    ORDER  BY e.name, en.car_number;
$$;

GRANT EXECUTE ON FUNCTION public.entry_number_drift() TO authenticated;


-- ---------- pass 1: let go of the numbers that are not theirs ----------
UPDATE entries en
SET    car_number = NULL
FROM   events e
WHERE  e.id = en.event_id
  AND  e.kind = 'sprint'
  AND  NOT COALESCE(e.is_locked, false)
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
  AND  en.car_number IS NOT NULL
  AND  NOT EXISTS (
         SELECT 1 FROM entry_drivers ed JOIN drivers d ON d.id = ed.driver_id
         WHERE  ed.entry_id = en.id AND d.career_number = en.car_number);


-- ---------- pass 2: give every numberless entry its driver's number ----------
-- The team's nominated car-number driver first, then its leader, then
-- whichever of its drivers has a number: the same precedence the
-- registration itself uses. A solo entry has one driver, so all three
-- land on the same person.
--
-- Skips a number another entry on the event already holds, which after
-- pass 1 can only be an entry whose driver genuinely owns it.
UPDATE entries en
SET    car_number = want.n
FROM  (
    SELECT ed.entry_id,
           (ARRAY_AGG(d.career_number ORDER BY
                CASE WHEN d.id = t.car_number_driver_id THEN 0
                     WHEN d.id = t.leader_driver_id     THEN 1
                     ELSE 2 END,
                d.career_number))[1] AS n
    FROM   entry_drivers ed
    JOIN   drivers d  ON d.id = ed.driver_id
    JOIN   entries en2 ON en2.id = ed.entry_id
    LEFT   JOIN teams t ON t.id = en2.team_id
    WHERE  d.career_number IS NOT NULL
    GROUP  BY ed.entry_id
) want,
       events e
WHERE  en.id = want.entry_id
  AND  e.id  = en.event_id
  AND  e.kind = 'sprint'
  AND  NOT COALESCE(e.is_locked, false)
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
  AND  en.car_number IS NULL
  AND  want.n IS NOT NULL
  AND  NOT EXISTS (
         SELECT 1 FROM entries x
         WHERE  x.event_id = en.event_id AND x.car_number = want.n);


-- ---------- check ----------
-- Should be empty: no entry on an unraced round still carries a number
-- none of its drivers owns.
SELECT * FROM public.entry_number_drift();

-- Anyone on an unraced round with no number at all. Each is a driver
-- whose own record has no career number, which is a driver-record fix,
-- not an entry one.
SELECT e.name AS event_name,
       (SELECT string_agg(d.display_name, ', ')
          FROM entry_drivers ed JOIN drivers d ON d.id = ed.driver_id
         WHERE ed.entry_id = en.id) AS drivers
FROM   entries en
JOIN   events e ON e.id = en.event_id
WHERE  e.kind = 'sprint'
  AND  NOT COALESCE(e.is_locked, false)
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
  AND  en.car_number IS NULL
ORDER  BY 2;
