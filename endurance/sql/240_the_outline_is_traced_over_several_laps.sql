-- ============================================================
-- 240 The outline is traced over several laps
--
-- One lap of Spa came to 107 points, a point every 66 m, which is
-- enough for a flat map and visibly faceted as soon as the live map
-- tilts: Pouhon and the Bus Stop are drawn as a handful of straight
-- lines joined at angles.
--
-- The beacon cannot report faster. 1.5 s is the floor its own rate
-- limiter enforces, and at racing speed that is 60 to 90 m whatever
-- else changes. So the density has to come from more laps, which is
-- what live_track_path_max() has been sized for since 156: 2000
-- points, with the comment "several laps of any circuit". Nothing
-- ever used it. The trace threw lap one away, kept lap two and shut.
--
-- Five laps gives about 535 points, roughly 13 m apart. The beacon is
-- not synchronised to position, so each lap's samples fall between
-- the last lap's rather than on top of them, and the laps interleave
-- into one dense loop.
--
-- Interleaving them is the work. The points arrive in time order,
-- five times round, so they have to be sorted back into one lap
-- before anything can use them. live_track_merge does that by
-- projecting every point onto the first lap and sorting by how far
-- round that projection sits, which uses real geometry rather than
-- arc-length bookkeeping and so cannot drift: a lap that measures one
-- percent longer than another still lines up corner for corner.
--
-- It then resamples evenly and smooths once, lightly. Five racing
-- lines through the same corner differ by a couple of metres, and
-- without that the ribbon would wobble where the driver did.
--
-- Nothing here changes a circuit already traced. Existing paths keep
-- their points, keep their dist_m, and are only re-cut if somebody
-- traces them again.
-- ============================================================


-- Which lap each point came from, so the merge can tell them apart.
-- Null on every point traced before this, which is exactly right:
-- those are single-lap paths and the merge leaves them alone.
ALTER TABLE live_track_path ADD COLUMN IF NOT EXISTS lap int;

COMMENT ON COLUMN live_track_path.lap IS
    'The lap of the drawing car this point came from. Null for a path traced before 240, which is a single lap and needs no merging.';


-- How many laps a trace collects before it closes. Five at 1.5 s is
-- about 13 m at Spa, which is where a tilted ribbon stops showing its
-- corners. Raising it costs the drawer another lap and nothing else,
-- up to live_track_path_max().
CREATE OR REPLACE FUNCTION public.live_track_laps()
RETURNS int LANGUAGE sql IMMUTABLE AS $$ SELECT 5; $$;

GRANT EXECUTE ON FUNCTION public.live_track_laps() TO anon, authenticated;


-- ---------- folding the laps into one loop ----------
-- Every point is projected onto the first lap's polyline: the nearest
-- segment, and how far round the lap that projection sits. Sorting by
-- that distance puts five laps of samples into one lap's worth of
-- order, with each lap's points falling between the others'.
--
-- Projection, not arc-length bookkeeping, because the laps are not the
-- same length. Measuring each lap separately and lining them up by
-- distance travelled drifts by the difference, tens of metres by the
-- end of a lap at Spa, and smears every corner it passes through.
--
-- A point more than live_track_match_m() from the first lap is thrown
-- away. That is a pit entry, a spin across the grass, or a lap where
-- the drawer went somewhere else, and none of those belong in the
-- shape of the circuit.
CREATE OR REPLACE FUNCTION public.live_track_merge(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_ref        int;        -- the lap used as the reference
    v_laps       int;
    v_before     int;
    v_kept       int := 0;
    v_out        int := 0;
    v_n          int;
    v_len        double precision;
    v_step       double precision := 12.0;   -- metres between output points
    v_driver     uuid;
BEGIN
    SELECT count(*), count(DISTINCT lap), min(lap)
      INTO v_before, v_laps, v_ref
      FROM live_track_path WHERE event_id = p_event_id;

    -- A path from before 240, or one that only ever saw a single lap,
    -- has nothing to fold and is left exactly as it is.
    IF v_before = 0 OR v_laps IS NULL OR v_laps < 2 THEN
        RETURN jsonb_build_object('ok', true, 'merged', false,
                                  'points', v_before, 'laps', COALESCE(v_laps, 0));
    END IF;

    SELECT driver_id INTO v_driver
      FROM live_track_path WHERE event_id = p_event_id ORDER BY seq LIMIT 1;

    -- The reference lap, split into short segments.
    --
    -- Splitting matters. The raw lap has 66 m between points, and a
    -- point on the outside of a corner that long projects past the end
    -- of one segment and before the start of the next, so it clamps to
    -- the vertex. Every car round the outside of La Source then lands
    -- on the same distance-round-the-lap, and the resample puts several
    -- output points on top of each other at the apex. Cut to 5 m and
    -- the corner is enough segments that the projection spreads along
    -- it as it should.
    CREATE TEMP TABLE _ref ON COMMIT DROP AS
    WITH p AS (
        SELECT row_number() OVER (ORDER BY seq) AS i, x, z
          FROM live_track_path
         WHERE event_id = p_event_id AND lap = v_ref
    ),
    raw AS (
        SELECT a.i, a.x AS ax, a.z AS az, b.x AS bx, b.z AS bz,
               sqrt(power(b.x - a.x, 2) + power(b.z - a.z, 2)) AS len
          FROM p a JOIN p b ON b.i = a.i + 1
    ),
    cut AS (
        SELECT raw.i, g.k, n.n,
               raw.ax + (raw.bx - raw.ax) * (g.k::double precision / n.n)       AS ax,
               raw.az + (raw.bz - raw.az) * (g.k::double precision / n.n)       AS az,
               raw.ax + (raw.bx - raw.ax) * ((g.k + 1)::double precision / n.n) AS bx,
               raw.az + (raw.bz - raw.az) * ((g.k + 1)::double precision / n.n) AS bz,
               raw.len / n.n AS len
          FROM raw
          CROSS JOIN LATERAL (SELECT GREATEST(1, ceil(raw.len / 5.0)::int) AS n) n
          CROSS JOIN LATERAL generate_series(0, n.n - 1) AS g(k)
    ),
    ord AS (
        SELECT row_number() OVER (ORDER BY i, k) AS i, ax, az, bx, bz, len FROM cut
    )
    SELECT i, ax, az, bx, bz, len,
           COALESCE(SUM(len) OVER (ORDER BY i
                                   ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS s0
      FROM ord;

    SELECT COALESCE(SUM(len), 0) INTO v_len FROM _ref;
    IF v_len <= 0 THEN
        DROP TABLE IF EXISTS _ref;
        RETURN jsonb_build_object('ok', false, 'error', 'reference lap has no length');
    END IF;

    -- Every point, placed on the reference by its nearest segment.
    CREATE TEMP TABLE _proj ON COMMIT DROP AS
    SELECT DISTINCT ON (pt.seq)
           pt.seq,
           pt.y,
           -- how far round the lap the foot of the perpendicular sits
           r.s0 + r.len * GREATEST(0, LEAST(1, t.t)) AS s,
           -- and how far off the reference the point itself lies
           sqrt(power(pt.x - (r.ax + (r.bx - r.ax) * GREATEST(0, LEAST(1, t.t))), 2)
              + power(pt.z - (r.az + (r.bz - r.az) * GREATEST(0, LEAST(1, t.t))), 2)) AS off,
           pt.x, pt.z
      FROM live_track_path pt
      CROSS JOIN LATERAL (SELECT * FROM _ref) r
      CROSS JOIN LATERAL (
          SELECT CASE WHEN r.len = 0 THEN 0
                      ELSE ((pt.x - r.ax) * (r.bx - r.ax) + (pt.z - r.az) * (r.bz - r.az))
                           / (r.len * r.len) END AS t
      ) t
     WHERE pt.event_id = p_event_id
     ORDER BY pt.seq,
              sqrt(power(pt.x - (r.ax + (r.bx - r.ax) * GREATEST(0, LEAST(1, t.t))), 2)
                 + power(pt.z - (r.az + (r.bz - r.az) * GREATEST(0, LEAST(1, t.t))), 2));

    DELETE FROM _proj WHERE off > public.live_track_match_m();
    SELECT count(*) INTO v_kept FROM _proj;

    IF v_kept < public.live_track_min_shape_points() THEN
        DROP TABLE IF EXISTS _ref; DROP TABLE IF EXISTS _proj;
        RETURN jsonb_build_object('ok', false, 'error', 'too few points survived the merge',
                                  'kept', v_kept, 'points', v_before);
    END IF;

    -- Resampled at a fixed spacing, each output point the weighted mean
    -- of everything within a window of it. That is where the five
    -- racing lines become one: without it the ribbon wobbles by the
    -- couple of metres the driver did.
    --
    -- Resampled by walking the loop, not by averaging a neighbourhood.
    --
    -- Averaging was tried first and is wrong here. Five laps at random
    -- phases are not evenly spread: 522 points on a 6.8 km loop average
    -- 13 m apart but the largest natural gap is around 80 m, and a mean
    -- of whatever is nearest flips from the cluster before a gap to the
    -- cluster after it as the target moves across, which lands as a 48 m
    -- jump in the output. Exactly the faceting this exists to remove.
    --
    -- So each output point is interpolated between the two samples that
    -- bracket it, which follows the real line through a gap instead of
    -- guessing at its middle, and the wobble between racing lines is
    -- taken out afterwards by a short moving average over the even
    -- spacing. Two simple passes beat one clever one.
    --
    -- The samples are laid out three times, at s - L, s and s + L, so
    -- that bracketing near the start/finish line needs no special case
    -- and the loop closes as smoothly as it turns.
    CREATE TEMP TABLE _wrap ON COMMIT DROP AS
    SELECT s - v_len AS s, x, y, z FROM _proj
    UNION ALL SELECT s, x, y, z FROM _proj
    UNION ALL SELECT s + v_len, x, y, z FROM _proj;

    CREATE INDEX ON _wrap (s);

    CREATE TEMP TABLE _interp ON COMMIT DROP AS
    WITH grid AS (
        SELECT generate_series(0, GREATEST(1, floor(v_len / v_step)::int - 1)) AS k
    ),
    at AS (SELECT k, k * v_step AS s FROM grid)
    SELECT at.k,
           CASE WHEN nx.s > pv.s
                THEN pv.x + (nx.x - pv.x) * ((at.s - pv.s) / (nx.s - pv.s))
                ELSE pv.x END AS x,
           CASE WHEN nx.s > pv.s
                THEN pv.y + (nx.y - pv.y) * ((at.s - pv.s) / (nx.s - pv.s))
                ELSE pv.y END AS y,
           CASE WHEN nx.s > pv.s
                THEN pv.z + (nx.z - pv.z) * ((at.s - pv.s) / (nx.s - pv.s))
                ELSE pv.z END AS z
      FROM at
      CROSS JOIN LATERAL (
          SELECT w.s, w.x, w.y, w.z FROM _wrap w
           WHERE w.s <= at.s ORDER BY w.s DESC LIMIT 1
      ) pv
      CROSS JOIN LATERAL (
          SELECT w.s, w.x, w.y, w.z FROM _wrap w
           WHERE w.s > at.s ORDER BY w.s ASC LIMIT 1
      ) nx;

    -- The second pass. Five drivers' lines through one corner differ by
    -- a couple of metres, and at even spacing a short mean over the
    -- neighbours takes that out without touching the shape. Modulo, so
    -- the points either side of the line are smoothed with each other.
    --
    -- Three points, not five. Measured against the lap it was built
    -- from: three is out by 1.09 m on average and 6.6 m at worst, five
    -- by 1.19 m and 11.5 m, seven by 1.59 m and 14.4 m. The worst case
    -- is always La Source, and a wider mean rounds a 25 m hairpin off
    -- faster than it takes out a 2 m wobble. Three also keeps 6848 m of
    -- the real 6905, where seven loses 150.
    SELECT count(*) INTO v_n FROM _interp;

    CREATE TEMP TABLE _out ON COMMIT DROP AS
    SELECT a.k,
           avg(b.x) AS x, avg(b.y) AS y, avg(b.z) AS z
      FROM _interp a
      JOIN _interp b
        ON ((b.k - a.k + v_n) % v_n) IN (0, 1, v_n - 1)
     GROUP BY a.k
     ORDER BY a.k;

    SELECT count(*) INTO v_out FROM _out;
    IF v_out < public.live_track_min_shape_points() THEN
        DROP TABLE IF EXISTS _ref; DROP TABLE IF EXISTS _proj; DROP TABLE IF EXISTS _out;
        RETURN jsonb_build_object('ok', false, 'error', 'resampling produced too few points',
                                  'out', v_out, 'kept', v_kept);
    END IF;

    DELETE FROM live_track_path WHERE event_id = p_event_id;
    INSERT INTO live_track_path (event_id, seq, x, y, z, driver_id, lap)
    SELECT p_event_id, row_number() OVER (ORDER BY k), x, y, z, v_driver, NULL
      FROM _out;

    DROP TABLE IF EXISTS _ref; DROP TABLE IF EXISTS _proj; DROP TABLE IF EXISTS _out;

    RETURN jsonb_build_object('ok', true, 'merged', true,
                              'laps', v_laps, 'from', v_before,
                              'kept', v_kept, 'points', v_out,
                              'lap_m', round(v_len::numeric, 1),
                              'spacing_m', round((v_len / v_out)::numeric, 1));
END;
$$;

REVOKE ALL ON FUNCTION public.live_track_merge(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.live_track_merge(uuid) TO authenticated;


-- ---------- the beacon, from 204, collecting five laps ----------
-- 204's function with four changes: the lap is recorded on each
-- point, the close waits for live_track_laps() crossings instead of
-- one, and the merge runs before the measure. Nothing else moved.
CREATE OR REPLACE FUNCTION public.live_beacon(
    p_token        text,
    p_lap          int     DEFAULT NULL,
    p_lap_ms       int     DEFAULT NULL,
    p_last_lap_ms  int     DEFAULT NULL,
    p_best_lap_ms  int     DEFAULT NULL,
    p_x            real    DEFAULT NULL,
    p_z            real    DEFAULT NULL,
    p_speed_kph    int     DEFAULT NULL,
    p_on_track     boolean DEFAULT true,
    p_fuel_pct     real    DEFAULT NULL,
    p_laps_in_race int     DEFAULT NULL,
    p_y            real    DEFAULT NULL,
    p_client       text    DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    v_driver_id uuid;
    v_event_id  uuid;
    v_is_test   boolean;
    v_mode      text;
    v_prev_mode text;
    v_lobby     int;
    v_entered   boolean;
    v_last      timestamptz;
    v_shape     uuid;
    v_shape_ok  boolean;
    v_points    int;
    v_lastx     real; v_lastz real;
    v_step      double precision;
    v_near      double precision;
    v_closed    boolean := false;
    v_lap_from  int;
    v_armed     boolean;
    v_pinned    boolean;
    v_seq       int;
    v_prog      real;
    v_prev_lap  int;
    v_at_start  real;
    v_burn      real;
    v_used      real;
    v_drawn_by  uuid;
    v_elsewhere boolean := false;
    v_client    text;
    v_started   boolean;
    v_racing    boolean;
    v_restart   boolean;
    v_live_from timestamptz;
    v_settled   boolean;
    v_base_ok   boolean;
    v_watched   boolean;
    v_crossed   boolean;
    v_log_lap   boolean;
    v_near_m    double precision;
    v_on_line   boolean;
    v_off_line  boolean;
    v_near_n    int;
    v_far_n     int;
    v_raw_prev  int;      -- GT7's counter as last seen
    v_step_laps int;      -- how far it moved, forwards only
    v_restarted boolean;  -- it went backwards: a new session under the car
    v_lap_now   int;      -- this car's own lap count for the round
    v_lap_seq   int;      -- and which of their laps this round this one is
    v_live_car  boolean;  -- on track, so worth listening to at all
    v_here      boolean;
    v_at_line   boolean;  -- this beacon is within sight of the line
    v_saw_line  boolean;  -- we saw the line at the start of this lap
    v_from_line boolean;  -- ...so the lap now ending began there
    v_floor_ms  int;
BEGIN
    SELECT driver_id INTO v_driver_id
      FROM live_timing_tokens
     WHERE token = p_token AND revoked_at IS NULL;

    IF v_driver_id IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'error', 'Not paired.');
    END IF;

    v_client := public.live_client_slug(p_client);

    SELECT event_id, is_test, mode INTO v_event_id, v_is_test, v_mode FROM live_active_event();

    IF v_event_id IS NULL THEN
        RETURN jsonb_build_object('ok', true, 'reporting', false,
            'reason', 'No race in progress.',
            'next_ms', public.live_beacon_idle_ms());
    END IF;

    SELECT en.lobby_number INTO v_lobby
      FROM entries en
      JOIN entry_drivers ed ON ed.entry_id = en.id
     WHERE en.event_id = v_event_id AND ed.driver_id = v_driver_id
     LIMIT 1;
    v_entered := FOUND;

    IF NOT v_entered AND NOT COALESCE(v_is_test, false) THEN
        RETURN jsonb_build_object('ok', true, 'reporting', false,
            'reason', 'Not entered for this round.',
            'next_ms', public.live_beacon_idle_ms());
    END IF;

    SELECT live_session_mode, race_live_from
      INTO v_prev_mode, v_live_from
      FROM events WHERE id = v_event_id;
    IF v_prev_mode IS DISTINCT FROM v_mode THEN
        DELETE FROM live_positions WHERE event_id = v_event_id;
        UPDATE events SET live_session_mode = v_mode WHERE id = v_event_id;
    END IF;

    SELECT updated_at, lap, fuel_at_lap_start, burn_per_lap, race_started,
           fuel_base_ok, lap_watched, lap_near, lap_far, lap_from_line,
           -- The raw counter as last seen. A row written before this
           -- migration has none, and is treated as a car arriving: its lap
           -- count is kept, and the next crossing starts the log again.
           COALESCE(log_lap, lap)
      INTO v_last, v_prev_lap, v_at_start, v_burn, v_started, v_base_ok,
           v_watched, v_near_n, v_far_n, v_saw_line, v_raw_prev
      FROM live_positions
     WHERE event_id = v_event_id AND driver_id = v_driver_id;

    -- Clear out reporters that have stopped, in every session but the race.
    -- A car that loses its connection during a race is still in the race and
    -- its laps still count, so it stays on the timing screen flagged Offline
    -- until the race ends. Qualifying is not the race: somebody who closes
    -- their app between runs should leave the screen like anyone else.
    IF v_mode <> 'race' THEN
        DELETE FROM live_positions
         WHERE event_id = v_event_id
           AND updated_at < now() - interval '10 minutes';
    END IF;

    IF v_last IS NOT NULL AND now() - v_last < interval '1.2 seconds' THEN
        RETURN jsonb_build_object('ok', true, 'reporting', true, 'throttled', true);
    END IF;

    -- Where this car is in relation to the circuit being timed. One scan of
    -- the stored outline, at most 2,000 rows of three numbers, once per car
    -- per beacon, and it answers two questions at once: the nearest point is
    -- how far round the lap the car has got, and how far away that point is
    -- says whether this is the right circuit at all. The scan used to sit at
    -- the end of this function and was only ever used for the first of them.
    --
    -- Only once the outline is a finished lap: a part-traced line starts
    -- nowhere in particular, so a distance along it would mean nothing, and
    -- a car driving into track nobody has covered yet is not lost, it is
    -- first. Only while on track, because a car in its pit box or in the
    -- menus has no position on the circuit and keeps the last one it had.
    IF COALESCE(p_on_track, true) AND p_x IS NOT NULL AND p_z IS NOT NULL
       AND COALESCE((SELECT shape_closed FROM events WHERE id = v_event_id), false) THEN
        SELECT seq, dist_m, sqrt(power(x - p_x, 2) + power(z - p_z, 2))
          INTO v_seq, v_prog, v_near_m
          FROM live_track_path
         WHERE event_id = v_event_id
         ORDER BY power(x - p_x, 2) + power(z - p_z, 2)
         LIMIT 1;
    END IF;
    v_on_line  := v_near_m IS NOT NULL AND v_near_m <= public.live_track_near_m();
    v_off_line := v_near_m IS NOT NULL AND v_near_m >  public.live_track_near_m();

    -- Where the lap now ending began.
    --
    -- A lap is only a lap if it started at the line, and until now nothing
    -- asked. A car coming out of the pits does not pass the line: at the
    -- Sarthe the pit exit is the better part of a kilometre past it, so GT7
    -- hands back a time for the ninety per cent the driver actually drove
    -- and nothing in the packet says the other ten are missing. On a 3:30
    -- lap that is twenty seconds, which is not a suspicious number, it is a
    -- fastest lap. It then owns the column for the rest of the session,
    -- because a best only ever falls.
    --
    -- 184 asks a question that sounds like this one and is not: whether we
    -- were watching the car. We were, right through the stop, so it passes.
    -- This asks where the car was when the lap began.
    --
    -- The answer is already measured. dist_m runs from the first point of
    -- the traced outline, and that point is the line, because the driver
    -- tracing it drives a lap to get there and the lap after it is the one
    -- stored. So a beacon in the first few hundred metres of that distance
    -- is a beacon just after the line.
    v_at_line := v_prog IS NOT NULL AND v_prog <= public.live_lap_line_m();
    -- Not held against a driver when it cannot be asked: a round with no
    -- outline, or a lap with no positioned beacons behind it at all, is the
    -- 189 case and passes for the same reason.
    v_from_line := COALESCE(v_near_n, 0) + COALESCE(v_far_n, 0) = 0
                OR COALESCE(v_saw_line, false);

    -- Was the lap now ending driven here? From the tally kept across it,
    -- which is why this reads the stored counters and not the beacon in
    -- hand: that one is the crossing itself. A car with nothing measurable
    -- behind it is a round with no outline traced, and then the question
    -- cannot be asked and is not held against the driver.
    v_here := COALESCE(v_near_n, 0) + COALESCE(v_far_n, 0) = 0
           OR COALESCE(v_near_n, 0) >= (COALESCE(v_near_n, 0) + COALESCE(v_far_n, 0))
                                       * public.live_lap_on_line();
    -- Below this, a time coming back from GT7 is not a lap of this round.
    v_floor_ms := public.live_lap_floor_ms(v_event_id);

    -- How GT7's own counter has moved since the last beacon, which is the
    -- one question everything below is really asking.
    --
    -- Backwards means a session has restarted under this car: the green
    -- flag, or a driver who dropped out and rejoined the lobby. Forwards by
    -- one is a lap. Forwards by more than one is a reporter that was asleep
    -- while the car kept going, which happens when a phone locks, and those
    -- laps are real even though their times are lost.
    --
    -- And none of it is asked at all of a car that is not on track. What the
    -- game streams to a driver sitting in the menus belongs to wherever they
    -- are in the game, not to this session: a custom race somewhere else
    -- reports its own lap, and with a cumulative count every forward step of
    -- it would be added to a race distance here. 185 holds the position and
    -- the speed of a car that is away for the same reason; this is the rest
    -- of that rule.
    v_live_car  := COALESCE(p_on_track, true);
    -- Needed before the count below, which treats a race and everything
    -- else differently.
    v_racing    := v_mode = 'race';
    v_restarted := v_live_car AND p_lap IS NOT NULL AND v_raw_prev IS NOT NULL
               AND p_lap < v_raw_prev;
    v_step_laps := CASE WHEN NOT v_live_car OR p_lap IS NULL
                          OR v_raw_prev IS NULL THEN 0
                        ELSE GREATEST(0, p_lap - v_raw_prev) END;
    -- This car's own count for the round: it moves with the counter while
    -- the counter is going forwards, and holds while a session restarts
    -- under it, or while the driver is away. GREATEST used to do this job
    -- and could only do half of it, since a car that rejoined on lap one
    -- counted up from one again and never got back past the figure it had
    -- when it dropped.
    --
    -- With no raw counter recorded yet, GT7's number is taken at face value,
    -- because a car arriving has to start somewhere and that is the best
    -- thing we have. The first number believed is therefore the first one a
    -- car reports while actually on track, since nothing is recorded for a
    -- driver who is still in the menus.
    --
    -- A restart carries the count through a race and starts it again
    -- outside one. In a race the count is how far through the race this car
    -- is, and a driver who rejoins has still driven the laps they drove. In
    -- practice there is no race to be a distance through: a driver who comes
    -- out again two minutes later is on their first lap of the second run,
    -- and telling him he is on his twenty-ninth is just wrong. What his
    -- twenty-ninth lap of the round was is in the log either way.
    v_lap_now := CASE WHEN NOT v_live_car     THEN COALESCE(v_prev_lap, 0)
                      -- Laps of somewhere else are not laps of this round.
                      -- The log has refused their times since 189; the
                      -- count went up anyway, so a driver who spent a
                      -- practice window at another circuit came back to a
                      -- screen crediting him with laps of it. Held exactly
                      -- as it is held for a car in the menus: not reset,
                      -- because the laps he did drive here are still his.
                      --
                      -- Above the two branches that would otherwise take
                      -- GT7's own counter, so the other track's number
                      -- cannot seed this round's total either on a first
                      -- beacon or on a session restarting over there.
                      WHEN NOT v_here THEN COALESCE(v_prev_lap, 0)
                      WHEN v_raw_prev IS NULL THEN COALESCE(p_lap, v_prev_lap, 0)
                      WHEN v_restarted AND NOT v_racing THEN COALESCE(p_lap, 0)
                      ELSE v_prev_lap + v_step_laps END;

    -- A race starting, as the car itself reports it: its lap counter has
    -- gone backwards and it has not been seen racing yet. Only the first
    -- one counts, so a driver who drops out and rejoins mid-race keeps
    -- everything, which is what the lap count above is for.
    v_restart := v_racing
             AND NOT COALESCE(v_started, false)
             AND v_restarted;
    -- Whether enough time has passed since the button that every split must
    -- be racing by now. Until it has, a completed lap proves nothing: it
    -- looks identical whether it was driven in the race or in a qualifying
    -- session that another split has not finished yet.
    v_settled := v_racing
             AND (v_live_from IS NULL
                  OR now() > v_live_from + public.live_race_settle());

    -- Fuel burn, measured a lap at a time. Worked out here rather than from
    -- a single reading, because one reading says how much is left and
    -- nothing about how long it will last.
    --
    -- Only on a lap tick, and only from a full lap: the figure wanted is
    -- "what a lap costs", so an in-lap or an out-lap would both lie. A stop
    -- shows up as fuel going UP, which is not a burn rate and resets the
    -- baseline instead of recording a negative one.
    -- A line crossing, and whether the lap it ends is one we watched from
    -- the crossing before it. GT7 times a lap itself, so a reporter starting
    -- late cannot shorten one; what can is the DRIVER's session starting
    -- partway round, which is what happens every time somebody joins an open
    -- lobby mid-lap. GT7 then calls the run from there to the line a lap and
    -- reports its time, and a 6:53 appeared on a circuit where nobody breaks
    -- eight minutes. Nothing in the packet says that lap was a part lap. But
    -- we know whether we were watching for the whole of it, and we were not.
    --
    -- Measured against the RAW counter, not against this car's round total.
    -- Those two used to be the same number, and the day they stop agreeing
    -- is the day a driver rejoins: the round total is held where it was, so
    -- every beacon afterwards looked like a crossing and no beacon ever
    -- looked like an advance of exactly one.
    v_crossed := v_live_car AND p_lap IS NOT NULL AND v_raw_prev IS NOT NULL
             AND p_lap <> v_raw_prev;
    -- Worth writing down: a lap that ADVANCED by exactly one, that we
    -- watched from the crossing before it, and whose time is a lap time.
    --
    -- The "exactly one" matters more than it looks. v_crossed is true for
    -- any change, and a counter that has restarted would otherwise look
    -- like a crossing on every beacon, taking a row every second and a half
    -- for the rest of the race.
    --
    -- And that it was a lap of this circuit: driven here, in a time a lap of
    -- this length could be driven in. A driver who spends a practice window
    -- at another track is reporting perfectly good laps of somewhere else,
    -- and the round's log is not the place for them.
    v_log_lap := v_crossed
             AND COALESCE(v_watched, false)
             AND v_from_line
             AND v_step_laps = 1
             AND p_last_lap_ms IS NOT NULL
             AND p_last_lap_ms >= v_floor_ms
             AND v_here;
    IF v_restarted THEN
        -- A session has restarted under this car: the green flag, or a
        -- driver who has just rejoined the lobby. Either way the car in
        -- front of us is not the car we were measuring a moment ago. The
        -- fuel baseline goes, and so does the right to call the lap now in
        -- progress a watched one, since we did not see it begin.
        v_at_start := p_fuel_pct;
        v_base_ok  := false;
        -- The green flag is the exception: a race starts at the line, so the
        -- lap about to be driven is a whole one and we are watching it from
        -- the beginning.
        v_watched  := v_restart;
        -- The measured burn survives a rejoin, because it is a fact about
        -- this car at this circuit and the car has not changed. The green
        -- flag is different: whatever was measured was measured across the
        -- end of qualifying, and a tank topped up between the two makes it
        -- worse than useless.
        IF v_restart THEN v_burn := NULL; END IF;
    ELSIF p_fuel_pct IS NOT NULL AND p_lap IS NOT NULL THEN
        IF v_raw_prev IS NULL OR p_lap <> v_raw_prev THEN
            v_used := CASE WHEN v_at_start IS NULL THEN NULL
                           ELSE v_at_start - p_fuel_pct END;
            IF COALESCE(v_base_ok, false)
               AND v_used IS NOT NULL AND v_used > 0
               AND v_step_laps = 1
               AND v_used >= public.live_fuel_min_burn() THEN
                -- A third weight on the newest lap, so one unusual lap moves
                -- the figure without owning it. A race lap is a race lap:
                -- after three or four of them this settles.
                v_burn := CASE WHEN v_burn IS NULL OR v_burn <= 0 THEN v_used
                               ELSE v_burn * 2.0 / 3.0 + v_used / 3.0 END;
            END IF;
            -- This crossing is a proper baseline whatever happened before it,
            -- so the NEXT lap can be measured even when this one could not.
            -- Except on a reporter's very first beacon, which is not a
            -- crossing at all: it is wherever the car happened to be when
            -- the app was opened. Marking that good was what let the
            -- reported case through, and only the floor below caught it; an
            -- app opened three minutes before the line would have recorded a
            -- real-looking burn that was far too small and nothing would
            -- have noticed.
            v_at_start := p_fuel_pct;
            v_base_ok  := v_raw_prev IS NOT NULL;
        END IF;
        -- A car in its pit box or in the menus breaks the chain: the lap it
        -- comes back on is an out-lap, and the one it went in on was an
        -- in-lap. Neither costs what a lap costs, which is the figure wanted.
        IF NOT COALESCE(p_on_track, true) THEN
            v_base_ok := false;
        END IF;
    END IF;

    INSERT INTO live_positions AS lp (
        event_id, driver_id, lobby_number, lap, lap_ms, last_lap_ms,
        best_lap_ms, x, y, z, speed_kph, on_track, fuel_pct, laps_in_race,
        client, fuel_at_lap_start, burn_per_lap, race_started,
        fuel_base_ok, lap_watched, lap_near, lap_far, lap_from_line,
        log_lap, updated_at
    ) VALUES (
        v_event_id, v_driver_id, v_lobby, COALESCE(p_lap, 0), p_lap_ms,
        NULL,
        -- Even on a car's first beacon the game's own best-lap field is not
        -- consulted during a race, because that is the field that can still
        -- be holding a qualifying time. The lap it has just completed is
        -- taken at face value: the button is pressed once every split is
        -- racing, so that lap was driven in the race.
        -- and nor is the lap it is carrying, which we did not watch.
        NULL,
        -- Only from a car that is actually out there. A driver whose first
        -- beacon arrives while they are in the menus has no position: what
        -- the packet carries then is the lobby camera, and writing it here
        -- put a marker on the circuit for somebody who had never driven it.
        -- 185 holds the last position of a car that goes away, and held
        -- that one too, because holding is what it does.
        CASE WHEN v_live_car THEN p_x END,
        CASE WHEN v_live_car THEN p_y END,
        CASE WHEN v_live_car THEN p_z END,
        CASE WHEN v_live_car THEN p_speed_kph ELSE 0 END,
        COALESCE(p_on_track, true),
        p_fuel_pct, p_laps_in_race, v_client, v_at_start, v_burn,
        NOT v_racing, COALESCE(v_base_ok, false), false,
        CASE WHEN v_on_line THEN 1 ELSE 0 END,
        CASE WHEN v_off_line THEN 1 ELSE 0 END,
        COALESCE(v_at_line, false),
        CASE WHEN v_live_car THEN p_lap END, now()
    )
    ON CONFLICT (event_id, driver_id) DO UPDATE SET
        lobby_number = COALESCE(EXCLUDED.lobby_number, lp.lobby_number),
        -- The car's own lap count for this round, worked out above: it moves
        -- by however far GT7's counter moved forwards, and holds while a
        -- session restarts under it. A race starting takes the car's own
        -- number, because that is the point at which the count begins.
        lap          = CASE WHEN v_restart THEN COALESCE(p_lap, 0)
                            ELSE v_lap_now END,
        -- And what GT7 last said, which is the thing every judgement above
        -- is made against. Kept raw: it follows the counter down as well as
        -- up, which is the whole point of having it. Only from a car on
        -- track, so the baseline a returning driver is measured against is
        -- the last number they reported while actually driving.
        log_lap      = CASE WHEN COALESCE(EXCLUDED.on_track, true)
                            THEN COALESCE(p_lap, lp.log_lap)
                            ELSE lp.log_lap END,
        -- Seen racing: either the race just started under it, or it has
        -- completed a lap while we were watching and the mode was already
        -- race. Every SET here reads the row as it was, so the beacon that
        -- marks a car racing is itself still treated as before.
        -- A car is taken as racing when its lap counter drops, which is a
        -- race starting under it and is proof whenever it happens, or when
        -- it completes a lap once every split must be green. The second half
        -- used to apply from the moment the button was pressed, and with ten
        -- splits that was wrong: a split still qualifying would be marked
        -- racing by its next qualifying lap, inherit that time as its race
        -- best, and then have its own green flag ignored as a reconnection,
        -- running the whole race with its lap count inflated by however far
        -- into qualifying it had got.
        race_started = lp.race_started
                    OR v_restart
                    OR (v_settled AND COALESCE(EXCLUDED.lap, 0) > lp.lap),
        lap_ms       = EXCLUDED.lap_ms,
        -- The incoming values are read from the parameters here rather than
        -- from EXCLUDED, because the INSERT above deliberately writes NULL
        -- into these two for a brand new row in a race, and EXCLUDED is that
        -- row. Using it meant a completed lap never got to vote and the best
        -- lap stayed empty for the whole race, which the test caught.
        -- A lap time is only taken from a lap we watched end to end. The
        -- first one a car reports is whatever GT7 was timing when its
        -- session began, which may be a part lap, and there is no way to
        -- tell from the packet. The next one is a whole lap by construction.
        last_lap_ms  = CASE WHEN v_restart THEN NULL
                            -- Nor is a lap time from a car that is not out
                            -- there this car's last lap. It belongs to
                            -- whatever they are doing instead.
                            WHEN NOT COALESCE(EXCLUDED.on_track, true)
                                 THEN lp.last_lap_ms
                            -- A counter that has just restarted under a car
                            -- already racing is a driver who has rejoined,
                            -- and what the game reports on that beacon is
                            -- the lap they were on when they left or the
                            -- part of one they have driven since. Neither is
                            -- this car's last lap.
                            WHEN v_restarted AND NOT v_restart
                                 THEN lp.last_lap_ms
                            WHEN NOT COALESCE(lp.lap_watched, false)
                                 THEN lp.last_lap_ms
                            -- A lap driven at another circuit is a real lap
                            -- time of somewhere else, and belongs in this
                            -- column no more than it belongs in the log.
                            WHEN NOT v_here THEN lp.last_lap_ms
                            -- And a lap that began at the pit exit is a
                            -- real time for most of a lap of here, which
                            -- is not the same thing as a lap.
                            WHEN NOT v_from_line THEN lp.last_lap_ms
                            -- A lap of this circuit cannot be quicker than
                            -- the circuit is long, so a figure below the
                            -- floor is not a lap and does not replace the
                            -- one on screen. 177 applied a floor where a
                            -- completed lap votes for a best and nowhere
                            -- else, which left Last free to show a 1.2
                            -- second lap until the next one arrived.
                            WHEN p_last_lap_ms IS NOT NULL
                                 AND p_last_lap_ms < v_floor_ms THEN lp.last_lap_ms
                            ELSE COALESCE(p_last_lap_ms, lp.last_lap_ms) END,
        -- A lap that was actually driven is proof. GT7 reported a best of
        -- 8:07.307 in the same breath as a completed lap of 8:03.379, and the
        -- screen showed both, which cannot be true of anything. Whatever
        -- causes that in the game, a completed lap is better evidence than
        -- the game's own best field.
        --
        -- In a race it is now the only evidence. The game's best-lap field
        -- is not consulted at all, because it is the one thing that can
        -- still be holding a qualifying time after the lights go out, and
        -- there is no way from here to tell whether it is.
        --
        -- LEAST ignores nulls in Postgres, so a packet carrying no best, or
        -- no last, simply does not vote.
        --
        -- The floor is there because this would otherwise be poisoned for the
        -- rest of a session by one bogus short lap, where a bogus Last only
        -- shows until the next one. It is now the length of this circuit at
        -- 400 km/h rather than a flat twenty seconds, which is the same idea
        -- applied with the one fact about the round that is actually known:
        -- a minute is a plausible lap of somewhere, and an impossible lap of
        -- the Nordschleife.
        --
        -- A best is also refused outright while the car is not here. Laps of
        -- another circuit are quicker than laps of this one far more often
        -- than not, and this column only ever falls, so one of them would
        -- own the screen for the rest of the session.
        best_lap_ms  = CASE
            WHEN v_restart THEN NULL
            WHEN NOT COALESCE(EXCLUDED.on_track, true) THEN lp.best_lap_ms
            WHEN v_restarted AND NOT v_restart THEN lp.best_lap_ms
            WHEN NOT COALESCE(lp.lap_watched, false) THEN lp.best_lap_ms
            WHEN NOT v_here THEN lp.best_lap_ms
            WHEN NOT v_from_line THEN lp.best_lap_ms
            WHEN v_racing THEN LEAST(lp.best_lap_ms,
                                     CASE WHEN p_last_lap_ms >= v_floor_ms
                                          THEN p_last_lap_ms END)
            -- Outside a race the game's own best is trusted, which is
            -- what gives a practice screen a time straight away. It gets
            -- the same floor as everything else: 177 put the floor on the
            -- completed-lap vote only, so a bogus best from the game walked
            -- straight past it, and in practice it would then be pinned
            -- there for the session since this only ever falls.
            ELSE LEAST(COALESCE(CASE WHEN p_best_lap_ms >= v_floor_ms
                                     THEN p_best_lap_ms END, lp.best_lap_ms),
                       COALESCE(lp.best_lap_ms,
                                CASE WHEN p_best_lap_ms >= v_floor_ms
                                     THEN p_best_lap_ms END),
                       CASE WHEN p_last_lap_ms >= v_floor_ms
                            THEN p_last_lap_ms END) END,
        -- Only while the car is on track. GT7 keeps streaming a position
        -- after a driver leaves the session, and what it streams is not the
        -- car: in the lobby it follows the game's own camera, so the dot
        -- flew around a circuit the driver was not on. A car that is away
        -- keeps the last place it actually was, which is the same rule the
        -- distance round the lap has always had and for the same reason.
        x            = CASE WHEN COALESCE(EXCLUDED.on_track, true)
                            THEN EXCLUDED.x ELSE lp.x END,
        y            = CASE WHEN COALESCE(EXCLUDED.on_track, true)
                            THEN EXCLUDED.y ELSE lp.y END,
        z            = CASE WHEN COALESCE(EXCLUDED.on_track, true)
                            THEN EXCLUDED.z ELSE lp.z END,
        -- Same for the speed. A car in the menus reading 188 kph on the
        -- timing screen is the camera's speed, not the driver's.
        speed_kph    = CASE WHEN COALESCE(EXCLUDED.on_track, true)
                            THEN EXCLUDED.speed_kph ELSE 0 END,
        on_track     = EXCLUDED.on_track,
        fuel_pct     = COALESCE(EXCLUDED.fuel_pct, lp.fuel_pct),
        -- The other half of what was on screen, and from the same place: a
        -- driver in the menus with a 2 lap race set up made the timing
        -- screen read "lap 8 of 2".
        laps_in_race = CASE WHEN COALESCE(EXCLUDED.on_track, true)
                            THEN COALESCE(EXCLUDED.laps_in_race, lp.laps_in_race)
                            ELSE lp.laps_in_race END,
        client       = COALESCE(EXCLUDED.client, lp.client),
        fuel_at_lap_start = EXCLUDED.fuel_at_lap_start,
        burn_per_lap      = EXCLUDED.burn_per_lap,
        fuel_base_ok      = EXCLUDED.fuel_base_ok,
        -- From its first crossing on, this car's laps are whole ones.
        --
        -- The green flag keeps that, because a race starts at the line: the
        -- lap the car is about to drive begins where we are watching, so it
        -- is a whole lap and its time is the first time of the race. A
        -- rejoin is the opposite. The driver comes back somewhere out on the
        -- circuit, mid-lap, and GT7 will hand us a time for the part of it
        -- they drove, which is the 184 case exactly: we did not see that lap
        -- begin, so it does not count and nor does the next thing the game
        -- says about their best.
        lap_watched       = CASE WHEN v_restart   THEN true
                                 WHEN v_restarted THEN false
                                 ELSE lp.lap_watched OR v_crossed END,
        -- The tally for the lap now being driven. A crossing starts it again
        -- from nothing, so what these hold is always a statement about one
        -- lap, and this beacon counts towards the lap it belongs to.
        lap_near     = CASE WHEN v_crossed THEN 0 ELSE lp.lap_near END
                     + CASE WHEN v_on_line  THEN 1 ELSE 0 END,
        lap_far      = CASE WHEN v_crossed THEN 0 ELSE lp.lap_far END
                     + CASE WHEN v_off_line THEN 1 ELSE 0 END,
        -- Reset at each crossing like the two above, so what it holds is
        -- always a statement about the lap being driven now.
        lap_from_line = CASE WHEN v_crossed THEN COALESCE(v_at_line, false)
                             ELSE lp.lap_from_line OR COALESCE(v_at_line, false)
                        END,
        updated_at   = now();

    -- A race starting throws the car's distance round the lap away too. It
    -- was measured against qualifying, so leaving it would order the
    -- formation lap by where everybody happened to be when qualifying
    -- ended. This beacon's own figure is written back a few lines below.
    IF v_restart THEN
        UPDATE live_positions SET track_seq = NULL, progress_m = NULL
         WHERE event_id = v_event_id AND driver_id = v_driver_id;
    END IF;

    -- One row per lap, kept. Everything the live screen knows is otherwise
    -- overwritten by the next beacon and gone when the session ends: a six
    -- hour race across ten splits sends something like 2.3 million updates
    -- and used to leave 160 rows behind. This is about seven thousand rows a
    -- round, which is nothing, and it is what any stat about pace has to be
    -- built on.
    IF v_log_lap THEN
        -- Which of this driver's laps of the round this is. Counted from the
        -- log itself, so it carries across everything GT7's own numbering
        -- does afterwards: a driver who practises for five laps tonight and
        -- comes back tomorrow continues at six, where the game hands us a
        -- lap one again and a chart drawn against that would put tomorrow on
        -- top of tonight. One count per completed lap, so once every eight
        -- minutes per car, against an index on exactly these columns.
        SELECT count(*) + 1 INTO v_lap_seq
          FROM live_laps
         WHERE event_id = v_event_id AND driver_id = v_driver_id
           AND mode = v_mode;

        INSERT INTO live_laps (event_id, driver_id, lobby_number, lap, lap_ms,
                               fuel_pct, mode, session_from, seq)
        VALUES (v_event_id, v_driver_id, v_lobby,
                -- The car's own count for the round is the lap now being
                -- driven, so the lap that has just ended is the one before
                -- it. Taken from that rather than from GT7's counter, which
                -- after a rejoin is counting from one and says nothing about
                -- where in the race this lap happened.
                v_lap_now - 1, p_last_lap_ms, p_fuel_pct, v_mode, v_live_from,
                v_lap_seq);
    END IF;

    UPDATE live_timing_tokens SET last_used_at = now() WHERE token = p_token;

    -- How far round the lap this car is, which is what turns the number in
    -- the first column from a place in a list into a position. Found by the
    -- one scan at the top of this function, and written here, after the
    -- insert above and after a race start has cleared what qualifying left
    -- behind.
    IF v_seq IS NOT NULL THEN
        UPDATE live_positions
           SET track_seq = v_seq, progress_m = v_prog
         WHERE event_id = v_event_id AND driver_id = v_driver_id;
    END IF;

    IF COALESCE(p_on_track, true) AND p_x IS NOT NULL AND p_z IS NOT NULL THEN
        SELECT COUNT(*) INTO v_points FROM live_track_path WHERE event_id = v_event_id;
        SELECT shape_driver_id, shape_closed, shape_lap_from, shape_armed, shape_pinned
          INTO v_shape, v_closed, v_lap_from, v_armed, v_pinned
          FROM events WHERE id = v_event_id;

        IF NOT COALESCE(v_closed, false) THEN
            SELECT x, z INTO v_lastx, v_lastz
              FROM live_track_path WHERE event_id = v_event_id
             ORDER BY seq DESC LIMIT 1;
            v_step := CASE WHEN v_lastx IS NULL THEN NULL
                           ELSE sqrt(power(p_x - v_lastx, 2) + power(p_z - v_lastz, 2)) END;

            IF v_shape = v_driver_id THEN
                -- The lap this drawer started on. An admin naming a drawer
                -- cannot know what lap their game is on, so live_track_start
                -- leaves it empty and the drawer's first beacon fills it in.
                IF v_lap_from IS NULL AND p_lap IS NOT NULL THEN
                    UPDATE events SET shape_lap_from = p_lap WHERE id = v_event_id;
                    v_lap_from := p_lap;
                END IF;

                -- A race starting resets the drawer's lap baseline as well,
                -- for the same reason it resets everything else: the lap the
                -- trace was counting from belongs to the session before it.
                IF v_restart THEN
                    UPDATE events SET shape_lap_from = COALESCE(p_lap, 0)
                     WHERE id = v_event_id;
                    v_lap_from := COALESCE(p_lap, 0);
                END IF;

                IF v_step IS NOT NULL AND v_step > public.live_track_step_m() THEN
                    IF COALESCE(v_pinned, false) THEN
                        DELETE FROM live_track_path WHERE event_id = v_event_id;
                        UPDATE events SET shape_armed    = false,
                                          shape_lap_from = p_lap
                         WHERE id = v_event_id;
                        v_points    := 0;
                        v_step      := NULL;
                        v_armed     := false;
                        v_shape_ok  := true;
                    ELSE
                        UPDATE events SET shape_driver_id = NULL, shape_lap_from = NULL
                         WHERE id = v_event_id;
                        v_elsewhere := true;
                    END IF;
                ELSE
                    v_shape_ok := true;

                    IF v_lap_from IS NOT NULL
                       AND p_lap IS NOT NULL
                       AND p_lap > v_lap_from THEN
                        IF NOT COALESCE(v_armed, false) THEN
                            DELETE FROM live_track_path WHERE event_id = v_event_id;
                            UPDATE events
                               SET shape_lap_from = p_lap,
                                   shape_armed    = true
                             WHERE id = v_event_id;
                            v_points := 0;
                            v_step   := NULL;
                        ELSIF v_points >= public.live_track_min_shape_points()
                              AND COALESCE(p_lap - v_lap_from, 1) >= public.live_track_laps() THEN
                            INSERT INTO live_track_path (event_id, seq, x, y, z, driver_id, lap)
                            SELECT v_event_id,
                                   COALESCE((SELECT MAX(seq) FROM live_track_path
                                              WHERE event_id = v_event_id), 0) + 1,
                                   p_x, p_y, p_z, v_driver_id, p_lap;

                            UPDATE events SET shape_closed = true WHERE id = v_event_id;
                            v_closed := true;
                            -- Fold the laps into one dense loop before anything
                            -- measures it: dist_m along a path that goes round
                            -- five times is meaningless.
                            PERFORM public.live_track_merge(v_event_id);
                            PERFORM public.live_track_measure(v_event_id);
                        END IF;
                    END IF;
                END IF;

            ELSE
                IF v_points >= public.live_track_min_shape_points() THEN
                    v_near := public.live_track_distance(v_event_id, p_x, p_z);
                    v_elsewhere := COALESCE(v_near, 0) > public.live_track_match_m();
                END IF;

                IF NOT v_elsewhere AND NOT COALESCE(v_pinned, false)
                   AND (v_shape IS NULL OR NOT EXISTS (
                       SELECT 1 FROM live_positions
                        WHERE event_id = v_event_id AND driver_id = v_shape
                          AND updated_at > now() - interval '2 minutes'
                   )) THEN
                    SELECT driver_id INTO v_drawn_by
                      FROM live_track_path WHERE event_id = v_event_id
                     ORDER BY seq DESC LIMIT 1;

                    IF v_points > 0
                       AND COALESCE(v_drawn_by, v_shape) IS DISTINCT FROM v_driver_id THEN
                        DELETE FROM live_track_path WHERE event_id = v_event_id;
                        UPDATE events SET shape_armed = false WHERE id = v_event_id;
                        v_points := 0;
                        v_step   := NULL;
                        v_armed  := false;
                    END IF;

                    UPDATE events
                       SET shape_driver_id = v_driver_id,
                           shape_lap_from  = p_lap,
                           shape_pinned    = false
                     WHERE id = v_event_id;
                    v_shape_ok := true;
                END IF;
            END IF;

            IF v_shape_ok
               AND NOT COALESCE(v_closed, false)
               AND v_points < public.live_track_path_max()
               AND (v_step IS NULL OR v_step >= public.live_track_min_step_m()) THEN
                INSERT INTO live_track_path (event_id, seq, x, y, z, driver_id, lap)
                SELECT v_event_id,
                       COALESCE((SELECT MAX(seq) FROM live_track_path WHERE event_id = v_event_id), 0) + 1,
                       p_x, p_y, p_z, v_driver_id, p_lap;
            END IF;
        END IF;
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'reporting', true,
        'test', COALESCE(v_is_test, false),
        'mode', v_mode,
        'no_entry', NOT v_entered,
        'shaping', COALESCE(v_shape_ok, false),
        'outline_closed', COALESCE(v_closed, false),
        -- Reported back for whatever asks. It used to be answerable only
        -- while the outline was being drawn, since deciding who may draw it
        -- was all it was ever for; now that every beacon is measured against
        -- the finished line as well, it is true for as long as the car is
        -- somewhere else. The live screen works this out for itself from the
        -- positions it already has, which is why it has been flagging
        -- Another track all along while the server went on recording laps.
        'elsewhere', v_elsewhere OR v_off_line,
        'race_started', COALESCE(v_restart, false),
        'next_ms', public.live_beacon_interval_ms(p_on_track)
    );
END;
$$;

-- ---------- check ----------
-- What a trace will collect from here.
SELECT public.live_track_laps() AS laps_per_trace,
       public.live_track_path_max() AS point_cap,
       public.live_track_min_step_m() AS min_step_m;

-- Every circuit traced so far, and how coarse it is. Spa is the one
-- this is for; nothing here changes any of them until they are traced
-- again.
SELECT s.name AS season, e.round, e.name,
       count(p.seq) AS points,
       round(max(p.dist_m)::numeric, 0) AS lap_m,
       round((max(p.dist_m) / NULLIF(count(p.seq), 0))::numeric, 1) AS spacing_m,
       count(DISTINCT p.lap) AS laps_recorded
FROM   live_track_path p
JOIN   events  e ON e.id = p.event_id
JOIN   seasons s ON s.id = e.season_id
GROUP  BY s.name, e.round, e.name
ORDER  BY s.name, e.round;
