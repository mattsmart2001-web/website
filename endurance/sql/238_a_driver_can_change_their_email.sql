-- ============================================================
-- 238 A driver can change their own email
--
-- There was nowhere to do it. Not in the portal, not in admin. A
-- driver could change their password and nothing else, and the only
-- way to move an address was by hand in Supabase.
--
-- There are two of them, which is the part that catches people out:
--
--   the login      auth.users.email, what they type to sign in
--   the contact    applications.email, which is where every league
--                  email actually goes. The host instructions, the
--                  claim link and the split announcements all read
--                  it, and none of them reads the login address
--
-- So for anyone who applied in season one, race mail has been going
-- to whatever they typed a year ago.
--
-- The login half needs nothing from the database: supabase.auth
-- .updateUser({ email }) sends a confirmation link and the address
-- does not move until it is clicked.
--
-- This is the contact half. It deliberately takes NO argument. It
-- writes auth.email(), the address out of the caller's own token,
-- which is only ever an address they have confirmed. So it cannot be
-- used to point someone else's race mail somewhere, and it cannot be
-- used to set an address nobody has proved they own. A typo in the
-- change form reaches nothing: the login does not move until the
-- link is clicked, and this only ever copies what the login already
-- says.
--
-- The portal calls it on load, so the contact address catches up by
-- itself the first time a driver opens their portal after
-- confirming. Running it when nothing has changed updates no rows.
--
-- Applications stay admin-only to read (141). This grants no read of
-- anybody's row, only a write of the caller's own address.
-- ============================================================

CREATE OR REPLACE FUNCTION public.sync_my_contact_email()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_email   text := auth.email();
    v_driver  uuid;
    v_updated int := 0;
BEGIN
    IF v_email IS NULL OR auth.uid() IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'error', 'Not signed in.');
    END IF;

    SELECT d.id INTO v_driver FROM drivers d WHERE d.user_id = auth.uid();
    IF v_driver IS NULL THEN
        -- Signed in but not linked to a driver yet. Nothing to keep in
        -- step, and not an error worth showing anybody.
        RETURN jsonb_build_object('ok', true, 'updated', 0);
    END IF;

    UPDATE applications a
    SET    email = v_email
    WHERE  a.linked_driver_id = v_driver
      AND  a.email IS DISTINCT FROM v_email;
    GET DIAGNOSTICS v_updated = ROW_COUNT;

    RETURN jsonb_build_object('ok', true, 'updated', v_updated);
END;
$$;

REVOKE ALL ON FUNCTION public.sync_my_contact_email() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.sync_my_contact_email() TO authenticated;


-- ---------- check ----------
-- Signed out it does nothing, which is what anon should see if it
-- ever got hold of it.
SELECT public.sync_my_contact_email() AS as_nobody;

-- How many drivers have a contact address that is not their login.
-- These are the ones whose race mail has been going to an old inbox,
-- and they fix themselves the next time each one opens their portal.
SELECT count(*) AS contact_differs_from_login
FROM   applications a
JOIN   drivers d  ON d.id = a.linked_driver_id
JOIN   auth.users u ON u.id = d.user_id
WHERE  a.email IS DISTINCT FROM u.email;

-- And how many linked drivers have no application row at all, whose
-- race mail therefore goes nowhere whatever they do here.
SELECT count(*) AS linked_drivers_with_no_application
FROM   drivers d
WHERE  d.user_id IS NOT NULL
  AND  NOT EXISTS (SELECT 1 FROM applications a WHERE a.linked_driver_id = d.id);
