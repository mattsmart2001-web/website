-- ============================================================
-- 248 A slug cannot be blank
--
-- A driver signed up with their name written in Japanese. The signup was
-- accepted, and their profile could not be opened from anywhere: not
-- from the team page, not from the driver card, not by anyone.
--
-- slugify turns every character outside a-z0-9 into a dash and strips the
-- dashes off both ends, so a name with no latin characters in it comes
-- out as the empty string. Japanese, Chinese, Korean, Greek, Cyrillic and
-- Arabic all do this. The driver card then links to ?slug= and the
-- profile page looks up WHERE slug = '' and finds nobody.
--
-- slug is NOT NULL UNIQUE on both drivers and teams, and '' satisfies NOT
-- NULL perfectly well. So the damage comes in two stages:
--
--   * the FIRST such signup is stored with a blank slug and has a profile
--     that nothing can reach
--   * the SECOND cannot be saved at all, because it collides with the
--     first on the unique index, and the error that comes back says
--     nothing about names or languages
--
-- The page code now falls back to the PSN id, which on GT7 is latin by
-- construction. This repairs what is already stored and then makes the
-- state unreachable, because a constraint is the only thing that stops
-- the next route into this table quietly reintroducing it.
--
-- Two passes per table. The PSN gives a readable slug where it can, and
-- anything left takes an id-derived one, which cannot collide. Nothing
-- with a usable slug is touched, so this is safe to run twice.
-- ============================================================


-- ---------- drivers: the readable repair ----------
UPDATE drivers d
SET    slug = cand.s
FROM  (
    SELECT id,
           NULLIF(btrim(regexp_replace(lower(COALESCE(psn_id, '')),
                                       '[^a-z0-9]+', '-', 'g'), '-'), '') AS s
    FROM   drivers
    WHERE  COALESCE(btrim(slug), '') = ''
) cand
WHERE  d.id = cand.id
  AND  cand.s IS NOT NULL
  AND  NOT EXISTS (SELECT 1 FROM drivers x WHERE x.slug = cand.s);

-- ---------- drivers: whatever is left ----------
-- No usable PSN, or the PSN slug was already taken. Derived from the id,
-- so it cannot collide with anything and cannot collide with itself.
UPDATE drivers
SET    slug = 'driver-' || left(replace(id::text, '-', ''), 8)
WHERE  COALESCE(btrim(slug), '') = '';


-- ---------- teams ----------
-- A team has no PSN to fall back on, so a blank one goes straight to the
-- id form. Admin can rename it to anything readable afterwards; the point
-- here is only that the page can be opened at all.
UPDATE teams
SET    slug = 'team-' || left(replace(id::text, '-', ''), 8)
WHERE  COALESCE(btrim(slug), '') = '';


-- ---------- and now it cannot come back ----------
-- The page code is fixed, but the page code is not the only thing that
-- can write these rows, and the next route in would reintroduce it in
-- silence. A blank slug is never correct for either table.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'drivers_slug_not_blank') THEN
        ALTER TABLE drivers ADD CONSTRAINT drivers_slug_not_blank
            CHECK (btrim(slug) <> '');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'teams_slug_not_blank') THEN
        ALTER TABLE teams ADD CONSTRAINT teams_slug_not_blank
            CHECK (btrim(slug) <> '');
    END IF;
END $$;


-- ---------- check ----------
-- Both should be empty. Anything here could not be repaired, which the
-- constraint above would have refused, so an empty result is the whole
-- test.
SELECT 'driver' AS kind, id, display_name, slug, psn_id
FROM   drivers WHERE COALESCE(btrim(slug), '') = ''
UNION ALL
SELECT 'team', id, name, slug, NULL
FROM   teams   WHERE COALESCE(btrim(slug), '') = '';

-- What the repair produced, so the new slugs can be eyeballed and
-- renamed to taste.
SELECT display_name, psn_id, slug
FROM   drivers
WHERE  slug LIKE 'driver-%' OR slug ~ '^[a-z0-9-]+$' AND display_name !~ '[a-zA-Z]'
ORDER  BY display_name;
