-- ============================================================
-- 231 How long qualifying is
--
-- An event can say that qualifying uses the same settings as the
-- race, and it can carry a free text note. What it cannot say is how
-- long the session is. Season two's sprint is ten minutes of
-- qualifying and then a thirty minute race, and there was nowhere on
-- the site, or in the lobby host email, that said the ten.
--
-- quali_minutes is that number. Null means nothing is stated, which
-- is every season one round: they are left exactly as they are and
-- nothing about them changes.
--
-- The season two sprints are set to 10 here, since that is agreed and
-- is the same for all ten rounds. Scoped to sprints that have not
-- been raced, so this cannot reach a result that already exists, and
-- season one has no sprints at all.
-- ============================================================

ALTER TABLE events ADD COLUMN IF NOT EXISTS quali_minutes int;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'events_quali_minutes_sane'
    ) THEN
        ALTER TABLE events ADD CONSTRAINT events_quali_minutes_sane
            CHECK (quali_minutes IS NULL OR (quali_minutes >= 0 AND quali_minutes <= 600));
    END IF;
END
$$;

COMMENT ON COLUMN events.quali_minutes IS
    'Length of the qualifying session in minutes. Null means not stated. 0 means there is no qualifying, which is a feature whose grid comes from the sprint.';


-- Every season two sprint runs ten minutes of qualifying.
UPDATE events e
SET    quali_minutes = 10
WHERE  e.kind = 'sprint'
  AND  e.quali_minutes IS NULL
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id);

-- A feature that sits with a sprint has no qualifying at all: its grid
-- is the reversed sprint result. Zero says that, where null would only
-- mean nobody had filled it in.
UPDATE events e
SET    quali_minutes = 0
WHERE  e.kind <> 'sprint'
  AND  e.quali_minutes IS NULL
  AND  paired_sprint_event(e.id) IS NOT NULL
  AND  NOT EXISTS (SELECT 1 FROM results r WHERE r.event_id = e.id);


-- ---------- check ----------
-- What each race now says. Season one should be null throughout.
SELECT s.name AS season, e.round, e.kind,
       COALESCE(e.quali_minutes::text, 'not stated') AS qualifying,
       CASE WHEN e.quali_minutes = 0 THEN 'grid comes from the sprint' ELSE '' END AS note
FROM   events e
JOIN   seasons s ON s.id = e.season_id
ORDER  BY s.name, e.round, e.kind;
