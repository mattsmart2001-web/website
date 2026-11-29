/* ------------------------------------------------------------------
   gtec-cars.js · which Gr.3 car a team or driver actually runs

   A manufacturer used to mean one car, so every page printed
   manufacturers.car_name next to the marque. From season two a team
   picks the Gr.3 car it runs and a solo driver picks their own, so the
   marque on its own no longer says what is on track.

   The pick is per season and lives on team_seasons, so this reads the
   season in play: the active one, or the most recent if none is. A
   driver in a team runs the team's car, so the team's pick wins over
   anything left on the driver from when they raced solo.

   Everything falls back to the manufacturer's nominated car, which is
   why a season raced before any of this still reads exactly as it did.

   Usage:
       await GTEC_CARS.load(sb);
       GTEC_CARS.forTeam(teamId, mfr.car_name)
       GTEC_CARS.forDriver(driverId, driver.current_team_id, mfr.car_name)
-------------------------------------------------------------------*/
window.GTEC_CARS = (function () {
    const carName   = new Map();   // car id      -> car name
    const teamCar   = new Map();   // team id     -> car id, this season
    const teamOwn   = new Map();   // team id     -> car id the team runs now
    const driverCar = new Map();   // driver id   -> car id
    let pending = null;

    async function load(sb) {
        if (pending) return pending;
        pending = (async () => {
            const [cars, seasons, solos, teamNow] = await Promise.all([
                sb.from('manufacturer_cars').select('id,name'),
                sb.from('seasons').select('id,is_active,starts_on')
                    .order('starts_on', { ascending: false, nullsFirst: false }),
                sb.from('drivers').select('id,car_id').not('car_id', 'is', null),
                sb.from('teams').select('id,car_id').not('car_id', 'is', null),
            ]);
            (cars.data  || []).forEach(c => carName.set(c.id, c.name));
            (solos.data || []).forEach(d => driverCar.set(d.id, d.car_id));
            (teamNow.data || []).forEach(t => teamOwn.set(t.id, t.car_id));

            const list   = seasons.data || [];
            const season = list.find(s => s.is_active) || list[0];
            if (!season) return;

            const { data: picks } = await sb.from('team_seasons')
                .select('team_id,car_id')
                .eq('season_id', season.id)
                .not('car_id', 'is', null);
            (picks || []).forEach(r => teamCar.set(r.team_id, r.car_id));
        })().catch(() => {});   // a page still reads fine on the nominated car
        return pending;
    }

    const name = id => (id && carName.get(id)) || null;

    // The team's own choice comes first, because the pages that call this
    // print it beside the team's CURRENT marque. A team that changed
    // marque in the off-season would otherwise be shown its new marque
    // next to the car it ran under the old one. The season registration
    // is the fallback, for a team that has never set one directly.
    function forTeam(teamId, nominated) {
        return name(teamOwn.get(teamId)) || name(teamCar.get(teamId)) || nominated || null;
    }

    function forDriver(driverId, teamId, nominated) {
        // A driver in a team runs the team's car, resolved exactly as
        // forTeam does it, so a driver's page and their team's page can
        // never disagree about what the team is in.
        if (teamId) return forTeam(teamId, nominated);
        return name(driverCar.get(driverId)) || nominated || null;
    }

    return { load, forTeam, forDriver };
})();
