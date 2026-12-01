-- ============================================================
-- 236 Two hidden badges a round of two races makes possible
--
--   Jekyll and Hyde        win one race of a round, fail to finish
--                          the other. Could not happen before season
--                          two, when a round held a single race.
--   Always the Bridesmaid  three second places and not one win.
--
-- The body is migration 62's, with the ev CTE taught the round so a
-- round's two races can be matched to each other, and the two new
-- checks appended. Nothing else has moved.
--
-- A note on what is deliberately NOT changed here. Comeback King
-- (gain ten places) and Last to First (start last in the split and
-- win) read qualifying_results, so they cannot fire on a paired
-- feature, which has no qualifying at all: its grid is the reversed
-- sprint. That looks like an oversight and is not one. Under a
-- reversed grid, places gained is not a comeback, it is arithmetic:
--
--     sprint P1 -> starts P16 -> finishes P1 = 15 places "gained"
--     sprint P2 -> starts P15 -> finishes P2 = 13
--     sprint P3 -> starts P14 -> finishes P3 = 11
--
-- so the top three would collect Comeback King every single round for
-- merely holding station, and Last to First would mean precisely the
-- same thing as The Double. Leaving both blind to the paired feature
-- keeps them rare and keeps them honest. The sprint still has real
-- qualifying, so both can still be won there, and all of season one
-- is untouched.
-- ============================================================


CREATE OR REPLACE FUNCTION driver_secret_badges(p_driver_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_giant_killer       bool := false;
    v_david_goliath      bool := false;
    v_giant_slayer       bool := false;
    v_unfinished_biz     bool := false;
    v_phoenix            bool := false;
    v_comeback_king      bool := false;
    v_last_to_first      bool := false;
    v_mr_consistent      bool := false;
    v_jekyll_and_hyde    bool := false;
    v_bridesmaid         bool := false;
BEGIN
    WITH ev AS (
        SELECT
            rd.driver_id,
            res.event_id,
            evt.season_id,
            evt.round,
            evt.starts_at,
            en.lobby_number,
            rd.finish_position,
            COALESCE(rd.status, 'classified') AS status,
            dr.rating_before,
            rd.result_id,
            res.entry_id
        FROM   result_drivers rd
        JOIN   results res ON res.id = rd.result_id
        JOIN   entries en  ON en.id  = res.entry_id
        JOIN   events  evt ON evt.id = res.event_id
        LEFT   JOIN driver_ratings dr ON dr.driver_id = rd.driver_id AND dr.event_id = res.event_id
        WHERE  rd.finish_position IS NOT NULL
    )
    SELECT
        /* Giant Killer */ EXISTS (
            SELECT 1
            FROM   ev me
            JOIN   ev them ON them.event_id   = me.event_id
                          AND them.lobby_number IS NOT DISTINCT FROM me.lobby_number
                          AND them.driver_id <> me.driver_id
            WHERE  me.driver_id = p_driver_id
              AND  me.status = 'classified'
              AND  me.finish_position < them.finish_position
              AND  me.rating_before IS NOT NULL
              AND  them.rating_before IS NOT NULL
              AND  them.rating_before >= me.rating_before + 300
        ),
        /* David vs Goliath */ EXISTS (
            SELECT 1
            FROM   ev me
            WHERE  me.driver_id = p_driver_id
              AND  me.status = 'classified'
              AND  me.finish_position = 1
              AND  me.rating_before IS NOT NULL
              AND  me.rating_before = (
                       SELECT MIN(o.rating_before)
                       FROM   ev o
                       WHERE  o.event_id = me.event_id
                         AND  o.lobby_number IS NOT DISTINCT FROM me.lobby_number
                         AND  o.rating_before IS NOT NULL
                   )
              AND  EXISTS (
                       SELECT 1 FROM ev o
                       WHERE o.event_id = me.event_id
                         AND o.lobby_number IS NOT DISTINCT FROM me.lobby_number
                         AND o.driver_id <> me.driver_id
                   )
        ),
        /* Giant Slayer */ EXISTS (
            SELECT 1
            FROM   ev me
            JOIN   ev them ON them.event_id   = me.event_id
                          AND them.lobby_number IS NOT DISTINCT FROM me.lobby_number
                          AND them.driver_id <> me.driver_id
            WHERE  me.driver_id = p_driver_id
              AND  me.status = 'classified'
              AND  me.finish_position < them.finish_position
              AND  them.driver_id = championship_leader_before(me.event_id)
        ),
        /* Unfinished Business — beat them this round; they beat you in
           the previous round you both raced in within the same season
           and the same split. */
        EXISTS (
            WITH me_ev AS (
                SELECT * FROM ev WHERE driver_id = p_driver_id AND status = 'classified'
            )
            SELECT 1
            FROM   me_ev me
            JOIN   ev them ON them.event_id   = me.event_id
                          AND them.lobby_number IS NOT DISTINCT FROM me.lobby_number
                          AND them.driver_id <> p_driver_id
                          AND me.finish_position < them.finish_position
            JOIN LATERAL (
                SELECT id, starts_at FROM events e
                WHERE e.season_id = me.season_id
                  AND e.starts_at < me.starts_at
                  AND EXISTS (SELECT 1 FROM ev x WHERE x.driver_id = p_driver_id AND x.event_id = e.id)
                ORDER BY e.starts_at DESC
                LIMIT 1
            ) prev_e ON true
            JOIN ev me_prev   ON me_prev.driver_id   = p_driver_id     AND me_prev.event_id   = prev_e.id
            JOIN ev them_prev ON them_prev.driver_id = them.driver_id  AND them_prev.event_id = prev_e.id
                             AND them_prev.lobby_number IS NOT DISTINCT FROM me_prev.lobby_number
            WHERE  them_prev.finish_position < me_prev.finish_position
        ),
        /* Phoenix — peak rating → dropped 1000+ → climbed back to peak.
           Uses rating_after values across the whole history. */
        EXISTS (
            SELECT 1
            FROM   driver_ratings peak
            WHERE  peak.driver_id = p_driver_id
              AND  EXISTS (
                  SELECT 1 FROM driver_ratings trough
                  WHERE  trough.driver_id  = p_driver_id
                    AND  trough.created_at > peak.created_at
                    AND  peak.rating_after - trough.rating_after >= 1000
                    AND  EXISTS (
                        SELECT 1 FROM driver_ratings recov
                        WHERE recov.driver_id  = p_driver_id
                          AND recov.created_at > trough.created_at
                          AND recov.rating_after >= peak.rating_after
                    )
              )
        ),
        /* Comeback King — qualifying_position - finish_position ≥ 10. */
        EXISTS (
            SELECT 1
            FROM   ev me
            JOIN   qualifying_results q ON q.event_id  = me.event_id
                                        AND q.entry_id = me.entry_id
                                        AND q.driver_id = me.driver_id
            WHERE  me.driver_id = p_driver_id
              AND  me.status = 'classified'
              AND  q.position IS NOT NULL
              AND  (q.position - me.finish_position) >= 10
        ),
        /* Last to First — qualified slowest in split, won the race. */
        EXISTS (
            SELECT 1
            FROM   ev me
            JOIN   qualifying_results q ON q.event_id  = me.event_id
                                        AND q.entry_id = me.entry_id
                                        AND q.driver_id = me.driver_id
            WHERE  me.driver_id = p_driver_id
              AND  me.status = 'classified'
              AND  me.finish_position = 1
              AND  q.position IS NOT NULL
              AND  q.position = (
                       SELECT MAX(q2.position)
                       FROM   qualifying_results q2
                       JOIN   entries en2 ON en2.id = q2.entry_id
                       WHERE  q2.event_id = me.event_id
                         AND  en2.lobby_number IS NOT DISTINCT FROM me.lobby_number
                         AND  q2.position IS NOT NULL
                   )
        ),
        /* Mr Consistent — 5 consecutive classified top-10 finishes in
           the driver's own race timeline (calendar gaps don't break
           the streak; only a worse-than-10 / DNF does). Classic
           gap-and-island trick: a contiguous run shares a constant
           (rn - hn) where hn is the row number within "hits". */
        EXISTS (
            WITH ordered AS (
                SELECT
                    ev.starts_at,
                    (me.finish_position BETWEEN 1 AND 10 AND me.status = 'classified') AS hit,
                    ROW_NUMBER() OVER (ORDER BY ev.starts_at) AS rn
                FROM   ev me
                JOIN   events ev ON ev.id = me.event_id
                WHERE  me.driver_id = p_driver_id
            ),
            hits AS (
                SELECT *,
                       ROW_NUMBER() OVER (ORDER BY starts_at) AS hn
                FROM   ordered
                WHERE  hit
            )
            SELECT 1
            FROM   hits
            GROUP  BY (rn - hn)
            HAVING COUNT(*) >= 5
        )
        ,
        /* Jekyll and Hyde — won one race of a round and did not finish
           the other. Needs a round to hold two races, so season one
           cannot produce it. A 'dns' is not failing to finish, it is
           not turning up, so only a retirement or a disconnect counts. */
        EXISTS (
            SELECT 1
            FROM   ev a
            JOIN   ev b ON b.driver_id = a.driver_id
                       AND b.season_id = a.season_id
                       AND b.round     = a.round
                       AND b.event_id <> a.event_id
            WHERE  a.driver_id = p_driver_id
              AND  a.status = 'classified'
              AND  a.finish_position = 1
              AND  b.status IN ('dnf', 'dc')
        ),
        /* Always the Bridesmaid — three second places and not one win.
           It un-earns itself the moment they finally win something,
           which is the joke. */
        (
            SELECT COUNT(*) FILTER (WHERE me.finish_position = 2 AND me.status = 'classified') >= 3
               AND COUNT(*) FILTER (WHERE me.finish_position = 1 AND me.status = 'classified') = 0
            FROM   ev me
            WHERE  me.driver_id = p_driver_id
        )
    INTO  v_giant_killer, v_david_goliath, v_giant_slayer,
          v_unfinished_biz, v_phoenix, v_comeback_king,
          v_last_to_first, v_mr_consistent,
          v_jekyll_and_hyde, v_bridesmaid;

    RETURN jsonb_build_object(
        'giant_killer',        v_giant_killer,
        'david_vs_goliath',    v_david_goliath,
        'giant_slayer',        v_giant_slayer,
        'unfinished_business', v_unfinished_biz,
        'phoenix',             v_phoenix,
        'comeback_king',       v_comeback_king,
        'last_to_first',       v_last_to_first,
        'mr_consistent',       v_mr_consistent,
        'jekyll_and_hyde',     v_jekyll_and_hyde,
        'bridesmaid',          v_bridesmaid
    );
END;
$$;

GRANT EXECUTE ON FUNCTION driver_secret_badges(uuid) TO anon, authenticated;


-- ---------- check ----------
-- How many drivers hold each secret badge across the league. The two
-- new ones should read 0 for now: season one could produce neither.
WITH d AS (SELECT DISTINCT driver_id FROM result_drivers),
     b AS (SELECT driver_secret_badges(driver_id) AS j FROM d)
SELECT key, count(*) FILTER (WHERE value::text = 'true') AS holders
FROM   b, LATERAL jsonb_each(b.j) AS kv(key, value)
GROUP  BY key ORDER BY holders DESC, key;
