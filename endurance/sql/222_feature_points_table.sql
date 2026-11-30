-- ============================================================
-- 222 A feature points table with no pole point
--
-- From season two the feature grid comes from the reversed sprint, so
-- there is no feature qualifying and no pole to win. In practice the
-- old table would never award it, because there would be no qualifying
-- result to award it from. But it would sit there at 1, waiting for
-- someone to enter feature qualifying out of habit and hand out a
-- point the rules do not have.
--
-- So season two gets its own table: the same positions and the same
-- fastest lap point, pole set to 0.
--
-- Season one keeps pointing at "F1 standard + pole + FL", which is
-- untouched and still has its pole point, because season one was raced
-- under it and its results have to stay as they were run.
-- ============================================================

INSERT INTO points_systems (name, points, pole_points, fastest_lap_points, finish_required_for_fl)
SELECT 'GTEC Feature',
       ps.points,
       0,                       -- no pole: the grid comes from the sprint
       ps.fastest_lap_points,   -- 1, and it does not require a finish
       ps.finish_required_for_fl
FROM   points_systems ps
WHERE  ps.name = 'F1 standard + pole + FL'
  AND  NOT EXISTS (SELECT 1 FROM points_systems WHERE name = 'GTEC Feature');
