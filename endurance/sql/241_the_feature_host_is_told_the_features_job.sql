-- ============================================================
-- 241 The feature host is told the feature's job
--
-- 235 made the feature brief its hosts and not its drivers, and its
-- own header says the host is told "they are already in the lobby
-- from the sprint and must set the reversed grid by hand". The
-- button in admin says the same. Neither was true. The flag it
-- added is used in exactly one place, to skip the driver messages,
-- and the host message was left byte for byte the sprint's.
--
-- So a feature host has been receiving, word for word:
--
--   1. Create a Custom Race lobby in GT7 before the race start time
--      ... they have been sitting in it for half an hour
--   2. Set the lobby settings below for qualifying, then update for
--      the race once qualifying is complete
--      ... there is no feature qualifying. 222 set its pole to zero
--      and 227 made its grid the reversed sprint result
--   3. Share the Lobby ID with your split's drivers
--      ... they did, before the sprint
--
-- and nowhere in it the one thing only the host can do, which is
-- set the reversed grid by hand. Round one would have found this
-- out the hard way.
--
-- The instructions are now chosen by what the race actually is.
-- Everything else about the message, the settings block, the grid
-- penalty note, the subject, is untouched, and a sprint or a
-- standalone feature reads exactly as it did.
--
-- One other thing, since this rewrites that string: it carried an
-- em dash, in an email, which is against the house style everywhere
-- else. It is a full stop now.
-- ============================================================


CREATE OR REPLACE FUNCTION notify_lobby_assignments(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    event_row events%ROWTYPE;
    prior_event_id uuid;
    inserted_count int;
    host_count int;
    event_when text;
    v_settings_text text;
    v_quali_text text;
    v_hosts_only boolean;
    v_steps      text;
    v_quali_block text;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = auth.uid() AND ur.role = 'admin'
    ) THEN
        RAISE EXCEPTION 'forbidden';
    END IF;

    SELECT * INTO event_row FROM public.events WHERE id = p_event_id;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('ok', false, 'error', 'Event not found.');
    END IF;

    -- Prior round in this season — the event with the largest round
    -- number that is still less than this one.
    SELECT id INTO prior_event_id
    FROM   public.events
    WHERE  season_id  = event_row.season_id
      AND  round      < event_row.round
    ORDER  BY round DESC
    LIMIT  1;

    -- A feature that sits with a sprint. Its field and splits are the
    -- sprint's, mirrored, so the drivers were told where they are when
    -- the sprint was notified. Only the hosts need anything from here.
    v_hosts_only := paired_sprint_event(p_event_id) IS NOT NULL;

    event_when := COALESCE(
        to_char(event_row.starts_at AT TIME ZONE 'UTC', 'FMDay FMDD FMMonth YYYY "at" HH24:MI "UTC"'),
        'TBC'
    );

    inserted_count := 0;

    IF NOT v_hosts_only THEN
        WITH prev_lobby AS (
            SELECT ed.driver_id, en.lobby_number AS prev_lobby_number
            FROM   public.entries en
            JOIN   public.entry_drivers ed ON ed.entry_id = en.id
            WHERE  en.event_id     = prior_event_id
              AND  en.lobby_number IS NOT NULL
        ),
        lobby_hosts AS (
            SELECT DISTINCT ON (en.lobby_number)
                en.lobby_number,
                d.display_name AS host_name
            FROM   public.entries en
            JOIN   public.drivers d ON d.id = en.host_driver_id
            WHERE  en.event_id = p_event_id
              AND  en.host_driver_id IS NOT NULL
        ),
        driver_lobby AS (
            SELECT DISTINCT
                ed.driver_id,
                en.lobby_number,
                en.car_number,
                t.name AS team_name,
                pl.prev_lobby_number,
                lh.host_name
            FROM   public.entries en
            JOIN   public.entry_drivers ed ON ed.entry_id = en.id
            LEFT   JOIN public.teams t     ON t.id = en.team_id
            LEFT   JOIN prev_lobby pl      ON pl.driver_id = ed.driver_id
            LEFT   JOIN lobby_hosts lh     ON lh.lobby_number = en.lobby_number
            WHERE  en.event_id     = p_event_id
              AND  en.lobby_number IS NOT NULL
              AND  en.status       = 'confirmed'
        )
        INSERT INTO public.driver_contact_messages
            (driver_id, user_id, subject, message, status, is_broadcast, broadcast_by, event_id)
        SELECT
            dl.driver_id,
            d.user_id,
            CASE
                WHEN dl.prev_lobby_number IS NULL THEN
                    'Split Assignment · ' || event_row.name
                WHEN dl.lobby_number < dl.prev_lobby_number THEN
                    'Promoted to Split ' || dl.lobby_number || ' · ' || event_row.name
                WHEN dl.lobby_number > dl.prev_lobby_number THEN
                    'Moved to Split ' || dl.lobby_number || ' · ' || event_row.name
                ELSE
                    'Staying in Split ' || dl.lobby_number || ' · ' || event_row.name
            END,
            format(
                E'%s%s\n\nRace: %s\nDate: %s%s%s%sRestart rule: if any driver disconnects within the first lap, a restart may be called.\n\nCheck your portal and Discord ahead of the race.',
                CASE
                    WHEN dl.prev_lobby_number IS NULL THEN
                        'You''ve been assigned to Split ' || dl.lobby_number || ' for ' || event_row.name || '.'
                    WHEN dl.lobby_number < dl.prev_lobby_number THEN
                        'Promoted. You''ve moved up from Split ' || dl.prev_lobby_number ||
                        ' to Split ' || dl.lobby_number || ' for ' || event_row.name ||
                        ' on the back of last round''s form. Tougher field, but you''ve earned it.'
                    WHEN dl.lobby_number > dl.prev_lobby_number THEN
                        'You''ve been moved from Split ' || dl.prev_lobby_number ||
                        ' to Split ' || dl.lobby_number || ' for ' || event_row.name ||
                        '. Fresh shot to rebuild and climb back up the order.'
                    ELSE
                        'You''re staying in Split ' || dl.lobby_number || ' for ' || event_row.name ||
                        '. Same field, same fight.'
                END,
                CASE WHEN dl.team_name IS NOT NULL
                     THEN E'\nTeam: ' || dl.team_name
                     ELSE '' END,
                event_row.name,
                event_when,
                CASE WHEN event_row.circuit_name IS NOT NULL
                     THEN E'\nCircuit: ' || event_row.circuit_name
                     ELSE '' END,
                CASE WHEN dl.host_name IS NOT NULL
                     THEN E'\nHost: ' || dl.host_name
                     ELSE '' END,
                public.driver_grid_penalty_note(dl.driver_id, p_event_id) || E'\n\n'
            ),
            'in_progress',
            true,
            auth.uid(),
            p_event_id
        FROM   driver_lobby dl
        JOIN   public.drivers d ON d.id = dl.driver_id;

        GET DIAGNOSTICS inserted_count = ROW_COUNT;
    END IF;

    -- Build the race-settings and qualifying blocks once for this event —
    -- same fields the host email already sends, formatted as plain text.
    SELECT COALESCE(string_agg(line, E'\n'), '') INTO v_settings_text
    FROM (
        SELECT 'Weather: ' || event_row.weather AS line WHERE event_row.weather IS NOT NULL
        UNION ALL SELECT 'Time of Day: ' || event_row.time_of_day WHERE event_row.time_of_day IS NOT NULL
        UNION ALL SELECT 'Tyre Wear: ' || event_row.tyre_wear WHERE event_row.tyre_wear IS NOT NULL
        UNION ALL SELECT 'Fuel Consumption: ' || event_row.fuel_consumption WHERE event_row.fuel_consumption IS NOT NULL
        UNION ALL SELECT 'Time Multiplier: ' || event_row.time_multiplier WHERE event_row.time_multiplier IS NOT NULL
        UNION ALL SELECT 'Damage: ' || initcap(event_row.damage_level) WHERE event_row.damage_level IS NOT NULL
        UNION ALL SELECT 'Slipstream: ' || initcap(event_row.slipstream) WHERE event_row.slipstream IS NOT NULL
        UNION ALL SELECT 'Grip Reduction Off Track: ' || initcap(event_row.grip_reduction_off_track) WHERE event_row.grip_reduction_off_track IS NOT NULL
        UNION ALL SELECT 'Nitrous: ' || initcap(event_row.nitrous) WHERE event_row.nitrous IS NOT NULL
        UNION ALL SELECT 'Engine Swap: ' || initcap(event_row.engine_swap) WHERE event_row.engine_swap IS NOT NULL
        UNION ALL SELECT 'Race Start: ' || CASE event_row.race_start
                              WHEN 'grid_start_fsc' THEN 'Grid Start with False Start Check'
                              WHEN 'grid_start'     THEN 'Grid Start'
                              WHEN 'rolling_start'  THEN 'Rolling Start'
                              ELSE initcap(event_row.race_start)
                          END WHERE event_row.race_start IS NOT NULL
        UNION ALL SELECT 'AutoDrive: ' || initcap(event_row.autodrive) WHERE event_row.autodrive IS NOT NULL
        UNION ALL SELECT 'Settings Allowed: ' || CASE event_row.settings_allowed
                              WHEN 'brake_balance_only' THEN 'Brake Balance Only'
                              WHEN 'none'               THEN 'None'
                              ELSE initcap(event_row.settings_allowed)
                          END WHERE event_row.settings_allowed IS NOT NULL
        UNION ALL SELECT 'Initial Fuel: ' || CASE event_row.initial_fuel
                              WHEN '50l' THEN '50L'
                              WHEN 'default' THEN 'Default'
                              ELSE initcap(event_row.initial_fuel)
                          END WHERE event_row.initial_fuel IS NOT NULL
        UNION ALL SELECT 'Balance of Performance: Enabled' WHERE event_row.bop_enabled IS TRUE
        UNION ALL SELECT 'Equal Conditions Mode: On' WHERE event_row.equal_conditions_mode IS TRUE
        UNION ALL SELECT 'Shortcut Penalty: On - Weak' WHERE event_row.shortcut_penalty IS TRUE
        UNION ALL SELECT 'Wall Collision Penalty: On - Weak' WHERE event_row.wall_collision_penalty IS TRUE
        UNION ALL SELECT 'Car Collision Penalty: On' WHERE event_row.car_collision_penalty IS TRUE
        UNION ALL SELECT 'Correct Vehicle Course: On' WHERE event_row.correct_vehicle_course IS TRUE
        UNION ALL SELECT 'Flag Rules: On' WHERE event_row.flag_rules IS TRUE
        UNION ALL SELECT 'Ghosting: On' WHERE event_row.ghosting IS TRUE
        UNION ALL SELECT 'Pit Lane Cutting Penalty: On' WHERE event_row.pit_lane_cutting_penalty IS TRUE
    ) s;

    v_quali_text := CASE
        WHEN event_row.quali_same_as_race IS NOT FALSE THEN
            'Qualifying uses the same lobby settings as the race. No changes needed between sessions.'
        WHEN event_row.quali_notes IS NOT NULL THEN
            event_row.quali_notes
        ELSE
            'Check the race calendar for qualifying-specific settings.'
    END;

    -- What the host is actually being asked to do, which is not the same
    -- job twice. Before this, a feature host got the sprint's instructions
    -- word for word: make a lobby they are already sitting in, set up a
    -- qualifying session that does not exist, share a Lobby ID everybody
    -- already has, and no mention anywhere of the reversed grid, which is
    -- the one thing only they can do.
    IF v_hosts_only THEN
        v_steps := E'You are already in the lobby from the sprint, so there is '
                || E'no new room to make and no Lobby ID to send out.\n\n'
                || E'What you need to do:\n'
                || E'1. Set the grid by hand, as the reverse of the sprint '
                || E'result in your split: whoever won the sprint starts last.\n'
                || E'2. Change the lobby settings to the ones below. They are '
                || E'the feature''s, not the sprint''s.\n'
                || E'3. There is no qualifying. Go when the grid is set and '
                || E'everyone is ready.\n'
                || E'4. If any driver disconnects within the first lap, a '
                || E'restart is allowed. Call it in the Discord channel and '
                || E'requeue everyone.';
        -- No qualifying on a paired feature, so no settings for one.
        v_quali_block := '';
    ELSE
        v_steps := E'What you need to do:\n'
                || E'1. Create a Custom Race lobby in GT7 before the race start time.\n'
                || E'2. Set the lobby settings below for qualifying, then update '
                || E'for the race once qualifying is complete.\n'
                || E'3. Share the Lobby ID with your split''s drivers: enter it in '
                || E'the Lobby ID box in your Drivers Portal and press Post Lobby '
                || E'ID. Everyone in your split can then see it in their own '
                || E'portal, whether or not they use Discord.\n'
                || E'4. Start the lobby on time. Aim to have everyone in the room '
                || E'15 minutes before the scheduled start.\n'
                || E'5. If any driver disconnects within the first lap, a restart '
                || E'is allowed. Call it in the Discord channel and requeue everyone.';
        v_quali_block := E'\n\nQualifying Settings:\n' || v_quali_text;
    END IF;

    WITH host_entries AS (
        SELECT en.host_driver_id AS driver_id, en.lobby_number, d.user_id
        FROM   public.entries en
        JOIN   public.drivers d ON d.id = en.host_driver_id
        WHERE  en.event_id = p_event_id
          AND  en.host_driver_id IS NOT NULL
    )
    INSERT INTO public.driver_contact_messages
        (driver_id, user_id, subject, message, status, is_broadcast, broadcast_by, event_id)
    SELECT
        he.driver_id,
        he.user_id,
        'Hosting Instructions · Split ' || he.lobby_number || ' · ' || event_row.name,
        format(
            E'You''re hosting Split %s for %s.\n\nRace: %s\nDate: %s%s\n\n%s%s\n\nRace Settings:\n%s%s\n\nIf you have any problems or cannot host, contact an admin as soon as possible so we can arrange a replacement host.',
            he.lobby_number,
            event_row.name,
            event_row.name,
            event_when,
            CASE WHEN event_row.circuit_name IS NOT NULL
                 THEN E'\nCircuit: ' || event_row.circuit_name
                 ELSE '' END,
            v_steps,
            public.grid_penalty_note(p_event_id, he.lobby_number),
            v_settings_text,
            v_quali_block
        ),
        'in_progress',
        true,
        auth.uid(),
        p_event_id
    FROM host_entries he;

    GET DIAGNOSTICS host_count = ROW_COUNT;

    -- The record that this race's splits have gone out. Added in 101 and
    -- lost in 105, which replaced this function from a copy that predated
    -- it; every version since has been missing it, which is why season one
    -- is stamped for rounds 2 to 5 and never again. Restored here because
    -- 233 closes the manufacturer and car window on it.
    UPDATE public.events SET splits_notified_at = now() WHERE id = p_event_id;

    RETURN jsonb_build_object('ok', true, 'count', inserted_count, 'host_count', host_count);
END;
$$;

-- ---------- check ----------
-- Round one's two races, and which brief each will send.
SELECT e.kind, e.name,
       paired_sprint_event(e.id) IS NOT NULL AS hosts_only,
       CASE WHEN paired_sprint_event(e.id) IS NOT NULL
            THEN 'reversed grid, no qualifying'
            ELSE 'make the lobby, run qualifying' END AS host_is_told
FROM   events e
JOIN   seasons s ON s.id = e.season_id
WHERE  s.is_active AND e.round = 1
ORDER  BY e.kind DESC;

-- Nothing already sent is altered; these are the messages that exist.
SELECT count(*) AS hosting_messages_already_sent
FROM   driver_contact_messages
WHERE  subject LIKE 'Hosting Instructions%';
