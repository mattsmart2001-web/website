-- ============================================================
-- 250 Everyone on the grid has a number
--
-- 249 put every stale car number back with its owner, and in doing so
-- showed how many drivers entered for round one have no number at all:
-- 38 of them. Some never picked one, and four had theirs released to
-- somebody else while they were still entered.
--
-- A blank number is not cosmetic. Live timing identifies a car by it,
-- results are read off it, and the splits board lists it. A fifth of
-- the grid with nothing to call it by is a bad evening.
--
-- So every driver entered on a round that has not been raced, and who
-- has no career number, is given the lowest one nobody else holds.
--
-- The number goes on the DRIVER, not on the entry. An entry is a
-- snapshot, which is the whole lesson of 242 and 249: write it to the
-- snapshot alone and the next registration hands out a blank again.
-- The entries are then filled from the drivers, the same way and with
-- the same precedence 249 used.
--
-- Numbers are handed out lowest-first in name order, which is
-- arbitrary but at least repeatable, and starting at 2 so that #1 is
-- left alone: it belongs to whoever wins the thing. A driver who wants
-- a different number can pick one in their profile while the window is
-- open, and admin can change any of them at any time. This is a floor,
-- not a judgement.
--
-- Nobody who already has a number is touched, so this cannot shuffle
-- the grid, and raced rounds are out of reach by the usual two guards.
-- Safe to run twice: the second time there is nobody left to give one
-- to.
-- ============================================================


-- ---------- give a number to everyone entered who has none ----------
WITH need AS (
    SELECT DISTINCT d.id, d.display_name
    FROM   entries en
    JOIN   events e ON e.id = en.event_id
                   AND e.kind = 'sprint'
                   AND NOT COALESCE(e.is_locked, false)
                   AND NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
    JOIN   entry_drivers ed ON ed.entry_id = en.id
    JOIN   drivers d        ON d.id = ed.driver_id
    WHERE  d.career_number IS NULL
),
ranked AS (
    SELECT id, row_number() OVER (ORDER BY display_name, id) AS rn FROM need
),
-- Every number nobody holds, lowest first. 2 upwards: #1 is left for
-- whoever wins the championship.
free AS (
    SELECT n, row_number() OVER (ORDER BY n) AS rn
    FROM   generate_series(2, 999) n
    WHERE  NOT EXISTS (SELECT 1 FROM drivers x WHERE x.career_number = n)
)
UPDATE drivers d
SET    career_number = free.n
FROM   ranked
JOIN   free ON free.rn = ranked.rn
WHERE  d.id = ranked.id;


-- ---------- and put it on their entry ----------
-- 249's second pass, unchanged: the team's nominated car-number driver
-- first, then its leader, then whichever driver has a number. Skips any
-- number another entry on the event already holds.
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
    JOIN   drivers d   ON d.id = ed.driver_id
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
-- Should be empty: nobody on an unraced grid without a number.
SELECT e.name AS event_name,
       (SELECT string_agg(d.display_name, ', ')
          FROM entry_drivers ed JOIN drivers d ON d.id = ed.driver_id
         WHERE ed.entry_id = en.id) AS drivers
FROM   entries en
JOIN   events e ON e.id = en.event_id
WHERE  e.kind = 'sprint'
  AND  NOT COALESCE(e.is_locked, false)
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
  AND  en.car_number IS NULL;

-- The full round one grid, by number, to eyeball before it goes out.
SELECT en.car_number AS "#",
       COALESCE(t.name, 'solo') AS team,
       (SELECT string_agg(d.display_name, ', ' ORDER BY d.display_name)
          FROM entry_drivers ed JOIN drivers d ON d.id = ed.driver_id
         WHERE ed.entry_id = en.id) AS drivers
FROM   entries en
JOIN   events e ON e.id = en.event_id
LEFT   JOIN teams t ON t.id = en.team_id
WHERE  e.kind = 'sprint'
  AND  NOT COALESCE(e.is_locked, false)
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id)
ORDER  BY en.car_number;
