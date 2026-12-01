-- ============================================================
-- 234 The feature pays a point to the end of the field
--
-- The sprint pays 1 point from P10 all the way down to P24, so
-- everyone who gets classified scores. The feature stopped dead at
-- P10, which in a full sixteen car split left the bottom six with
-- nothing after an hour or more of racing. The long race should not
-- be the stingy one.
--
-- So the feature now carries the same tail as the sprint: the top ten
-- are untouched, and P11 to P24 get a point each.
--
-- Scope. Only the GTEC Feature points system changes. Season one's
-- events carry no points_system_id of their own, so they fall back to
-- their season's system, which is 'F1 standard + pole + FL' and is
-- not touched here. Season two's ten features point at GTEC Feature
-- explicitly and are the only races this reaches. None of them has a
-- result yet, so nothing is rescored by running this.
--
-- The new array is built from the existing one rather than retyped,
-- so the top ten cannot drift, and rerunning produces exactly the
-- same array.
-- ============================================================

UPDATE points_systems ps
SET    points = (
           SELECT jsonb_agg(
                      jsonb_build_object('position', t.pos, 'points', t.pts)
                      ORDER BY t.pos)
           FROM (
               -- The top ten, exactly as they are now.
               SELECT (elem->>'position')::int AS pos,
                      (elem->>'points')::int   AS pts
               FROM   jsonb_array_elements(ps.points) AS elem
               WHERE  (elem->>'position')::int <= 10
               UNION ALL
               -- The new tail, matching the sprint's reach.
               SELECT g, 1 FROM generate_series(11, 24) AS g
           ) t
       )
WHERE  ps.name = 'GTEC Feature';


-- ---------- check ----------
-- Both race types now pay to P24, and the feature's top ten is
-- unchanged: 25, 18, 15, 12, 10, 8, 6, 4, 2, 1.
SELECT ps.name,
       max((elem->>'position')::int) AS lowest_scoring_position,
       string_agg((elem->>'points'), ', '
                  ORDER BY (elem->>'position')::int) AS points_by_position
FROM   points_systems ps,
       LATERAL jsonb_array_elements(ps.points) AS elem
WHERE  ps.name IN ('GTEC Sprint', 'GTEC Feature')
GROUP  BY ps.name
ORDER  BY ps.name;

-- Season one is on its own system and did not move.
SELECT s.name AS season, ps.name AS points_system,
       (SELECT max((e2->>'position')::int)
        FROM   jsonb_array_elements(ps.points) e2) AS pays_down_to
FROM   seasons s
JOIN   points_systems ps ON ps.id = s.points_system_id
ORDER  BY s.name;

-- Nothing to rescore: no season two race has a result yet.
SELECT count(*) AS season_two_results_so_far
FROM   results r
JOIN   events  e ON e.id = r.event_id
JOIN   seasons s ON s.id = e.season_id
WHERE  s.is_active;
