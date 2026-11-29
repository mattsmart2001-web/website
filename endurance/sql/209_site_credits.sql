-- ============================================================
-- 209 Site credits
--
-- The people who run GTEC, named on the site. A league is run by
-- volunteers giving up their evenings to steward races, cut highlights
-- and keep the numbers straight, and none of that was visible anywhere.
--
-- Deliberately NOT derived from user_roles, for two reasons. Roles are
-- not credits: a commentator, someone doing graphics or a stats keeper
-- deserves naming and may hold no admin login at all. And publishing
-- exactly who holds admin tells anyone minded to cause trouble who to
-- go at. This is a curated list an admin writes, not a dump of who can
-- log in.
--
-- display_name is whatever the person is known as in the league, not a
-- legal name. Ask before adding somebody: being named publicly as a
-- steward invites direct messages when a decision goes against a
-- driver, and that has to be their choice rather than a side effect of
-- helping out.
-- ============================================================

CREATE TABLE IF NOT EXISTS site_credits (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    display_name text NOT NULL,
    -- What they do, in the league's own words: Race Director, Steward,
    -- Commentator, Graphics. Free text rather than an enum, because the
    -- jobs will change faster than a migration can keep up.
    role_title   text NOT NULL,
    -- Optional link to their driver profile, for the many who also race.
    driver_slug  text,
    -- Anything worth saying in a line. Usually empty.
    note         text,
    sort_order   int  NOT NULL DEFAULT 100,
    -- Lets somebody be taken down without the row being lost, which
    -- matters when a person steps back for a season and returns.
    is_visible   boolean NOT NULL DEFAULT true,
    created_at   timestamptz NOT NULL DEFAULT now(),
    CHECK (length(btrim(display_name)) > 0),
    CHECK (length(btrim(role_title)) > 0)
);

CREATE INDEX IF NOT EXISTS site_credits_order_idx ON site_credits (sort_order, display_name);

ALTER TABLE site_credits ENABLE ROW LEVEL SECURITY;

-- Public read, but only the rows meant to be seen. Someone hidden is
-- hidden from everybody, not just from the homepage that happens to
-- filter them out: the filter belongs here, where it cannot be
-- forgotten by the next page that reads this table.
DROP POLICY IF EXISTS "public read visible credits" ON site_credits;
CREATE POLICY "public read visible credits" ON site_credits
    FOR SELECT USING (is_visible);

-- Admins manage the list, including the hidden rows.
DROP POLICY IF EXISTS "admin writes credits" ON site_credits;
CREATE POLICY "admin writes credits" ON site_credits
    FOR ALL TO authenticated
    USING (has_role('admin')) WITH CHECK (has_role('admin'));

GRANT SELECT ON site_credits TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON site_credits TO authenticated;
