/* GTEC career / victory / circuit badges — shared helper used on the
   public driver profile and the My Profile portal. Categories are
   defined below; both renderers take a single
       { starts, wins, completedCircuits }
   stats object and the helper figures out who's earned what. */
(function () {
    'use strict';

    // Tier ladders. Highest threshold first so earnedFor() can pick
    // the top-most badge a driver has unlocked within a threshold-style
    // category. Circuit badges use type:'match' instead.
    const CATEGORIES = [
        {
            key: 'career',
            title: 'Career',
            type: 'threshold',
            stat: 'starts',
            statLabel: 'races',
            badges: [
                { key: 'living_legend',  name: 'Living Legend',         icon: '/endurance/assets/badges/living_legend.png',  threshold: 100, blurb: 'Complete 100 races' },
                { key: 'ironman',        name: 'Ironman',               icon: '/endurance/assets/badges/ironman.png',        threshold:  50, blurb: 'Complete 50 races'  },
                { key: 'endurance_spec', name: 'Endurance Specialist',  icon: '/endurance/assets/badges/endurance_spec.png', threshold:  20, blurb: 'Complete 20 races'  },
                { key: 'veteran',        name: 'Veteran',               icon: '/endurance/assets/badges/veteran.png',        threshold:  10, blurb: 'Complete 10 races'  },
                { key: 'regular',        name: 'Regular',               icon: '/endurance/assets/badges/regular.png',        threshold:   5, blurb: 'Complete 5 races'   },
                { key: 'debut',          name: 'Debut',                 icon: '/endurance/assets/badges/debut.png',          threshold:   1, blurb: 'Complete first race'},
            ],
        },
        {
            key: 'victories',
            title: 'Victories',
            type: 'threshold',
            stat: 'wins',
            statLabel: 'wins',
            badges: [
                { key: 'legend_of_gtec', name: 'Legend of GTEC', icon: '/endurance/assets/badges/legend_of_gtec.png', threshold: 50, blurb: 'Win 50 races' },
                { key: 'dominator',      name: 'Dominator',      icon: '/endurance/assets/badges/dominator.png',     threshold: 25, blurb: 'Win 25 races' },
                { key: 'elite_winner',   name: 'Elite Winner',   icon: '/endurance/assets/badges/elite_winner.png',  threshold: 10, blurb: 'Win 10 races' },
                { key: 'proven_winner',  name: 'Proven Winner',  icon: '/endurance/assets/badges/proven_winner.png', threshold:  5, blurb: 'Win 5 races'  },
                { key: 'race_winner',    name: 'Race Winner',    icon: '/endurance/assets/badges/race_winner.png',   threshold:  3, blurb: 'Win 3 races'  },
                { key: 'first_victory',  name: 'First Victory',  icon: '/endurance/assets/badges/first_victory.png', threshold:  1, blurb: 'Win your first race' },
            ],
        },
        {
            key: 'circuits',
            title: 'Circuits',
            type: 'match',
            stat: 'completedCircuits',  // array of lowercased circuit name strings
            // Each matcher is a case-insensitive substring tested against
            // every circuit the driver has classified-finished. First hit
            // unlocks the badge. Easy to extend — add a row, the public
            // strip + portal grid both pick it up automatically.
            badges: [
                { key: 'spa',          name: 'Spa Survivor',         icon: '/endurance/assets/badges/spa.png',         blurb: 'Complete a race at Spa-Francorchamps',         matchers: ['spa', 'francorchamp'] },
                { key: 'monza',        name: 'Temple Visitor',       icon: '/endurance/assets/badges/monza.png',       blurb: 'Complete a race at Monza',                       matchers: ['monza'] },
                { key: 'suzuka',       name: 'Suzuka Graduate',      icon: '/endurance/assets/badges/suzuka.png',      blurb: 'Complete a race at Suzuka',                      matchers: ['suzuka'] },
                { key: 'bathurst',     name: 'Mountain Survivor',    icon: '/endurance/assets/badges/bathurst.png',    blurb: 'Complete a race at Mount Panorama / Bathurst',   matchers: ['bathurst', 'mount panorama', 'panorama'] },
                { key: 'daytona',      name: 'Daytona Survivor',     icon: '/endurance/assets/badges/daytona.png',     blurb: 'Complete a race at Daytona',                     matchers: ['daytona'] },
                { key: 'interlagos',   name: 'Interlagos Survivor',  icon: '/endurance/assets/badges/interlagos.png',  blurb: 'Complete a race at Interlagos',                  matchers: ['interlagos'] },
                { key: 'nurburgring',  name: 'Green Hell Survivor',  icon: '/endurance/assets/badges/nurburgring.png', blurb: 'Complete a race at the Nürburgring Nordschleife', matchers: ['nürburgring', 'nurburgring', 'nordschleife', 'nords'] },
                { key: 'le_mans',      name: 'Le Mans Finisher',     icon: '/endurance/assets/badges/le_mans.png',     blurb: 'Complete a race at Circuit de la Sarthe / Le Mans', matchers: ['le mans', 'sarthe'] },
                // Season two's new circuits.
                { key: 'watkins_glen', name: 'Glen Survivor',        icon: '/endurance/assets/badges/watkins_glen.png', blurb: 'Complete a race at Watkins Glen',              matchers: ['watkins'] },
                { key: 'yas_marina',   name: 'Desert Runner',        icon: '/endurance/assets/badges/yas_marina.png',   blurb: 'Complete a race at Yas Marina',                matchers: ['yas marina'] },
                { key: 'dragon_trail', name: 'Dragon Slayer',        icon: '/endurance/assets/badges/dragon_trail.png', blurb: 'Complete a race at Dragon Trail',              matchers: ['dragon trail'] },
                { key: 'road_atlanta', name: 'Road Atlanta Survivor',icon: '/endurance/assets/badges/road_atlanta.png', blurb: 'Complete a race at Road Atlanta',              matchers: ['road atlanta'] },

                /* Two capstones, in tiers.
                 *
                 * Grand Tour is pinned to the eight circuits it has
                 * always meant. It used to be requiresAll, which read
                 * as "every badge in this category" and so moved every
                 * time a circuit was added: the seventeen drivers who
                 * hold it would have lost it the moment the four above
                 * were added, which is not how a trophy should behave.
                 * Pinned, it stays won. Season two does not visit
                 * Monza or Suzuka, so it is now a season one honour,
                 * which is what it in fact is.
                 *
                 * World Tour is the live one: every circuit the league
                 * has ever raced, so it grows with the calendar and a
                 * driver starting today can still chase it. */
                { key: 'grand_tour',   name: 'Grand Tour',           icon: '/endurance/assets/badges/grand_tour.png',  blurb: 'Race all eight circuits of the first championship',
                  requiresKeys: ['spa', 'monza', 'suzuka', 'bathurst', 'daytona', 'interlagos', 'nurburgring', 'le_mans'] },
                { key: 'world_tour',   name: 'World Tour',           icon: '/endurance/assets/badges/world_tour.png',  blurb: 'Race every circuit GTEC has ever visited',
                  requiresAll: true },
            ],
        },
        {
            // Sprint wins are their own ladder because they are not in
            // the Victories one: 228 settled that a profile's race wins
            // count features, with the sprint paying into the Sprint Cup
            // instead. Without this a driver could win every sprint of a
            // season and the cabinet would show nothing for it.
            key: 'sprints',
            title: 'Sprints',
            type: 'threshold',
            stat: 'sprintWins',
            statLabel: 'sprint wins',
            badges: [
                { key: 'sprint_master',     name: 'Sprint Master',     icon: '/endurance/assets/badges/sprint_master.png',     threshold: 10, blurb: 'Win 10 sprints' },
                { key: 'sprint_specialist', name: 'Sprint Specialist', icon: '/endurance/assets/badges/sprint_specialist.png', threshold:  3, blurb: 'Win 3 sprints'  },
                { key: 'sprint_winner',     name: 'Sprint Winner',     icon: '/endurance/assets/badges/sprint_winner.png',     threshold:  1, blurb: 'Win a sprint'    },
            ],
        },
        {
            /* One-off achievements. Not a ladder and not a set: each is
               its own thing, done or not done, so they get a type of
               their own rather than being bent into a threshold with an
               infinite target. */
            key: 'feats',
            title: 'Feats',
            type: 'feat',
            badges: [
                { key: 'perfect_round',   name: 'Perfect Round',       icon: '/endurance/assets/badges/perfect_round.png', blurb: 'Sprint pole, sprint win and feature win in the same round',
                  evalFn: s => (s.perfectRounds || 0) > 0 },
                { key: 'the_double',      name: 'The Double',          icon: '/endurance/assets/badges/the_double.png',    blurb: 'Win the sprint and the feature in the same round',
                  evalFn: s => (s.doubles || 0) > 0 },
                { key: 'hat_trick',       name: 'Hat Trick',           icon: '/endurance/assets/badges/hat_trick.png',     blurb: 'Pole, win and fastest lap in the same race',
                  evalFn: s => (s.hatTricks || 0) > 0 },
                { key: 'sprint_cup',      name: 'Sprint Cup Champion', icon: '/endurance/assets/badges/sprint_cup.png',    blurb: 'Finish a season top of the Sprint Cup',
                  evalFn: s => (s.sprintCupTitles || 0) > 0 },
                { key: 'sprint_pole',     name: 'Sprint Pole',         icon: '/endurance/assets/badges/sprint_pole.png',   blurb: 'Take pole for a sprint',
                  evalFn: s => (s.sprintPoles || 0) > 0 },
                { key: 'top_split',       name: 'Top Split',           icon: '/endurance/assets/badges/top_split.png',     blurb: 'Line up in Split 1',
                  evalFn: s => !!s.topSplit },
                { key: 'been_here_before',name: 'Been Here Before',    icon: '/endurance/assets/badges/been_here_before.png', blurb: 'Race the same circuit in two different seasons',
                  evalFn: s => !!s.repeatCircuit },
            ],
        },
        {
            key: 'titles',
            title: 'Titles',
            type: 'season',
            // Each badge is earned via its own evalFn — gives us count-
            // based "Win 2 championships" without bolting on yet another
            // category-type. stats.seasonFinishes is an array of finish
            // positions (1..N) across *completed* seasons only.
            badges: [
                { key: 'dynasty',          name: 'Dynasty',                 icon: '/endurance/assets/badges/dynasty.png',         blurb: 'Win 3 championships',
                  evalFn: s => (s.seasonFinishes || []).filter(p => p === 1).length >= 3 },
                { key: 'double_champion',  name: 'Double Champion',         icon: '/endurance/assets/badges/double_champion.png', blurb: 'Win 2 championships',
                  evalFn: s => (s.seasonFinishes || []).filter(p => p === 1).length >= 2 },
                { key: 'season_champion',  name: 'Season Champion',         icon: '/endurance/assets/badges/season_champion.png', blurb: 'Win a championship',
                  evalFn: s => (s.seasonFinishes || []).some(p => p === 1) },
                { key: 'vice_champion',    name: 'Vice Champion',           icon: '/endurance/assets/badges/vice_champion.png',   blurb: 'Finish P2 in a season',
                  evalFn: s => (s.seasonFinishes || []).some(p => p === 2) },
                { key: 'challenger',       name: 'Championship Challenger', icon: '/endurance/assets/badges/challenger.png',      blurb: 'Finish top 5 in a season',
                  evalFn: s => (s.seasonFinishes || []).some(p => p >= 1 && p <= 5) },
                { key: 'contender',        name: 'Championship Contender',  icon: '/endurance/assets/badges/contender.png',       blurb: 'Finish top 10 in a season',
                  evalFn: s => (s.seasonFinishes || []).some(p => p >= 1 && p <= 10) },
            ],
        },
        {
            key: 'secrets',
            title: 'Secrets',
            type: 'secret',
            // Hidden badges — locked tiles render as a "?" with no name
            // / blurb so drivers don't know what's possible until they
            // unlock one. evalFn pulls from stats.secretBadges, populated
            // by the driver_secret_badges RPC (mig 61).
            badges: [
                { key: 'giant_killer',     name: 'Giant Killer',     icon: '/endurance/assets/badges/giant_killer.png',     blurb: 'Beat a driver 300+ Elo above you',
                  evalFn: s => !!(s.secretBadges || {}).giant_killer },
                { key: 'david_vs_goliath', name: 'David vs Goliath', icon: '/endurance/assets/badges/david_vs_goliath.png', blurb: 'Win a race as the lowest-rated driver in your split',
                  evalFn: s => !!(s.secretBadges || {}).david_vs_goliath },
                { key: 'giant_slayer',        name: 'Giant Slayer',        icon: '/endurance/assets/badges/giant_slayer.png',        blurb: 'Beat the championship leader in a race',
                  evalFn: s => !!(s.secretBadges || {}).giant_slayer },
                { key: 'unfinished_business', name: 'Unfinished Business', icon: '/endurance/assets/badges/unfinished_business.png', blurb: 'Beat a driver who finished ahead of you in the previous round',
                  evalFn: s => !!(s.secretBadges || {}).unfinished_business },
                { key: 'phoenix',             name: 'Phoenix',             icon: '/endurance/assets/badges/phoenix.png',             blurb: 'Lose 1000 Elo, then climb all the way back',
                  evalFn: s => !!(s.secretBadges || {}).phoenix },
                { key: 'comeback_king',       name: 'Comeback King',       icon: '/endurance/assets/badges/comeback_king.png',       blurb: 'Gain 10 or more positions in a single race',
                  evalFn: s => !!(s.secretBadges || {}).comeback_king },
                { key: 'last_to_first',       name: 'Last to First',       icon: '/endurance/assets/badges/last_to_first.png',       blurb: 'Start dead last in your split and win the race',
                  evalFn: s => !!(s.secretBadges || {}).last_to_first },
                { key: 'mr_consistent',       name: 'Mr Consistent',       icon: '/endurance/assets/badges/mr_consistent.png',       blurb: 'Finish top 10 in 5 consecutive races',
                  evalFn: s => !!(s.secretBadges || {}).mr_consistent },
                { key: 'jekyll_and_hyde',     name: 'Jekyll and Hyde',     icon: '/endurance/assets/badges/jekyll_and_hyde.png',     blurb: 'Win one race of a round and fail to finish the other',
                  evalFn: s => !!(s.secretBadges || {}).jekyll_and_hyde },
                { key: 'bridesmaid',          name: 'Always the Bridesmaid', icon: '/endurance/assets/badges/bridesmaid.png',        blurb: 'Three second places and never a win',
                  evalFn: s => !!(s.secretBadges || {}).bridesmaid },
                { key: 'ghost',               name: 'Ghost',               icon: '/endurance/assets/badges/ghost.png',               blurb: 'Consistently absent from the grid',
                  evalFn: s => !!(s.secretBadges || {}).ghost },
            ],
        },
        {
            key: 'community',
            title: 'Community',
            type: 'threshold',
            stat: 'hostCount',
            statLabel: 'splits hosted',
            // These sit above the real host tiers. threshold: Infinity keeps
            // them inside the threshold-ladder machinery (progress-ring math
            // needs every badge in a 'threshold' category to have a numeric
            // threshold) while guaranteeing hostCount can never auto-earn
            // them. founding_member auto-awards to anyone who raced in
            // Season 1 (stats.foundingMember); content_creator auto-awards to
            // anyone who's posted a stream link from their portal
            // (stats.hasStreamLink) — both computed by each page. ambassador
            // and community_voice stay manual-grant only via manual_badges.
            // Declared before the real tiers so the "hardest first" ordering
            // the ladder renderer assumes still holds.
            badges: [
                { key: 'founding_member', name: 'Founding Member',  icon: '/endurance/assets/badges/founding_member.png', threshold: Infinity, evalFn: s => !!s.foundingMember, blurb: 'Part of the GTEC Season 1 grid' },
                { key: 'ambassador',      name: 'Ambassador',       icon: '/endurance/assets/badges/ambassador.png',      threshold: Infinity, blurb: 'Brought a new driver into GTEC' },
                { key: 'content_creator', name: 'Content Creator',  icon: '/endurance/assets/badges/content_creator.png', threshold: Infinity, evalFn: s => !!s.hasStreamLink, blurb: 'Streams, records, or shares GTEC content' },
                { key: 'community_voice', name: 'Community Voice', icon: '/endurance/assets/badges/community_voice.png', threshold: Infinity, blurb: 'A consistently helpful, active presence in the community' },
                { key: 'host_legend',  name: 'Host Legend',  icon: '/endurance/assets/badges/host_legend.png',  threshold: 15, blurb: 'Hosted 15 splits' },
                { key: 'trusted_host', name: 'Trusted Host', icon: '/endurance/assets/badges/trusted_host.png', threshold:  5, blurb: 'Hosted 5 splits'  },
                { key: 'lobby_host',   name: 'Lobby Host',   icon: '/endurance/assets/badges/lobby_host.png', threshold: 1, blurb: 'Hosted your first split' },
            ],
        },
    ];

    function badgeIsEarned(cat, badge, stats) {
        // Admin override — manual_badges on the driver row is a text[]
        // of badge keys an organiser has granted by hand to paper over
        // missed results / data-entry mishaps. Trumps every other rule.
        const manual = Array.isArray(stats.manualBadges) ? stats.manualBadges : [];
        if (manual.includes(badge.key)) return true;
        // Generic per-badge evaluator — used by Titles and ready for any
        // future "this is too bespoke for the threshold/match shape" badge.
        if (typeof badge.evalFn === 'function') {
            try { return !!badge.evalFn(stats); } catch (_) { return false; }
        }
        if (cat.type === 'threshold') {
            return (Number(stats[cat.stat]) || 0) >= badge.threshold;
        }
        if (cat.type === 'match') {
            // Capstone: earned when every other badge in the category is
            // earned. Lets us add a "complete-the-set" trophy without
            // hard-wiring which badges count toward it.
            if (badge.requiresAll) {
                return cat.badges
                    .filter(b => b.key !== badge.key && !isCapstone(b))
                    .every(b => badgeIsEarned(cat, b, stats));
            }
            // A named set instead of the whole category, so a capstone
            // stays pinned to the circuits it was won on and adding a
            // new track cannot take it back off anyone who holds it.
            if (badge.requiresKeys) {
                const want = new Set(badge.requiresKeys);
                return cat.badges
                    .filter(b => want.has(b.key))
                    .every(b => badgeIsEarned(cat, b, stats));
            }
            const completed = Array.isArray(stats[cat.stat]) ? stats[cat.stat] : [];
            if (!completed.length) return false;
            return (badge.matchers || []).some(m =>
                completed.some(c => c.toLowerCase().includes(m.toLowerCase()))
            );
        }
        return false;
    }

    // Returns the badges from `cat` that the driver has earned, in
    // ascending difficulty order for threshold ladders and in the
    // declaration order for match-style sets.
    function earnedFor(cat, stats) {
        // Use badgeIsEarned for every category so admin manual_badges
        // unlocks ripple into the public strip too.
        return cat.badges.filter(b => badgeIsEarned(cat, b, stats)).slice().reverse();
    }

    // For threshold ladders, returns the next unlock + how far away.
    // For match-style sets there's no ladder so returns null.
    function nextThreshold(cat, value) {
        if (cat.type !== 'threshold') return null;
        const n = Number(value) || 0;
        const remaining = cat.badges
            .filter(b => n < b.threshold)
            .sort((a, b) => a.threshold - b.threshold);
        return remaining[0] || null;
    }

    // Badge art can be a plain emoji string ("👑") or a path/URL to a PNG —
    // anything containing a "/" is treated as an image so badges can be
    // swapped from emoji to custom artwork one at a time, no data migration.
    function isImageIcon(icon) {
        return !!icon && icon.indexOf('/') !== -1;
    }

    function iconMarkup(icon) {
        // A badge row can land before its artwork does. Rather than a
        // broken image, fall back to a chequered flag and drop the img
        // so the tile still reads as a badge.
        return isImageIcon(icon)
            ? `<img src="${icon}" alt="" loading="lazy" onerror="this.replaceWith(document.createTextNode('\\u{1F3C1}'))">`
            : icon;
    }

    // A capstone is earned from the other badges in its category rather
    // than from a circuit of its own: requiresAll wants every one of
    // them, requiresKeys wants a named set.
    const isCapstone = b => !!(b.requiresAll || b.requiresKeys);

    function badgeIcon(b, opts = {}) {
        const locked   = !!opts.locked;
        const secret   = !!opts.secret;
        const progress = opts.progress;
        // Hidden tile — drivers see "?" with no name, no blurb, no
        // hover hint, until they unlock it.
        if (locked && secret) {
            return `
                <div class="gtec-badge gtec-badge-locked gtec-badge-secret" title="Hidden badge">
                    <span class="gtec-badge-icon" aria-hidden="true">?</span>
                    <span class="gtec-badge-lock">🔒</span>
                    <span class="gtec-badge-label">Hidden</span>
                </div>`;
        }
        // Custom artwork already comes with its own border/shading baked in,
        // so the circular ring + card chrome built for bare emoji would just
        // double up on it — drop both and let the art sit on its own.
        const artwork  = isImageIcon(b.icon);
        const cls      = 'gtec-badge' + (locked ? ' gtec-badge-locked' : '') + (artwork ? ' gtec-badge-artwork' : '');
        const iconCls  = 'gtec-badge-icon' + (artwork ? ' gtec-badge-artwork' : '');
        const title    = locked
            ? `${b.name}: ${b.blurb}${progress != null ? ` · ${Math.round(progress * 100)}%` : ''}`
            : `${b.name}: ${b.blurb}`;
        const ring = locked && progress != null && progress > 0
            ? `<span class="gtec-badge-progress" style="--p:${(progress * 100).toFixed(1)}"></span>`
            : '';
        return `
            <div class="${cls}" title="${title}">
                ${ring}
                <span class="${iconCls}" aria-hidden="true">${iconMarkup(b.icon)}</span>
                ${locked ? '<span class="gtec-badge-lock">🔒</span>' : ''}
                <span class="gtec-badge-label">${b.name}</span>
            </div>`;
    }

    // Role badges — only show when earned; no locked tiles (it's a role, not an aspiration).
    function renderRoleSection(cat, stats) {
        const earned = earnedFor(cat, stats);
        if (!earned.length) return '';
        return `
            <div class="gtec-badge-section">
                <div class="gtec-badge-section-title">${cat.title}</div>
                <div class="gtec-badge-grid">${earned.map(b => badgeIcon(b)).join('')}</div>
            </div>`;
    }

    // Portal-style full grid — every category, every badge, with locked
    // ones desaturated + a conic progress ring (threshold ladders only)
    // filling 0 → 100% as the driver approaches the next unlock. Each
    // category gets its own sub-heading and a footer line.
    function renderBadgeGrid(stats) {
        stats = stats || {};
        return CATEGORIES.map(cat => {
            if (cat.type === 'threshold') return renderThresholdSection(cat, stats);
            if (cat.type === 'match')     return renderMatchSection(cat, stats);
            if (cat.type === 'season')    return renderSeasonSection(cat, stats);
            if (cat.type === 'secret')    return renderSecretSection(cat, stats);
            if (cat.type === 'feat')      return renderFeatSection(cat, stats);
            if (cat.type === 'role')      return renderRoleSection(cat, stats);
            return '';
        }).join('');
    }

    /** One-off achievements: each is done or not, with no ladder to
     *  climb and no set to complete, so there is no progress ring and
     *  no "x to go" footer, only how many of them have been pulled off. */
    function renderFeatSection(cat, stats) {
        let earned = 0;
        const cards = cat.badges.map(b => {
            const won = badgeIsEarned(cat, b, stats);
            if (won) earned++;
            return won ? badgeIcon(b) : badgeIcon(b, { locked: true });
        }).join('');
        const total = cat.badges.length;
        const footer = earned === 0
            ? `<div class="gtec-badge-next">No feats yet. They are all one-offs, so any race could do it.</div>`
            : earned === total
                ? `<div class="gtec-badge-next">Every feat pulled off. Nothing left to prove.</div>`
                : `<div class="gtec-badge-next">🏁 <strong>${earned} / ${total}</strong> feats</div>`;
        return `
            <div class="gtec-badge-section">
                <div class="gtec-badge-section-title">${cat.title}</div>
                <div class="gtec-badge-grid">${cards}</div>
                ${footer}
            </div>`;
    }

    function renderSecretSection(cat, stats) {
        const ordered = cat.badges.slice();
        let earnedCount = 0;
        const cards = ordered.map(b => {
            if (badgeIsEarned(cat, b, stats)) {
                earnedCount++;
                return badgeIcon(b);
            }
            return badgeIcon(b, { locked: true, secret: true });
        }).join('');
        const total  = ordered.length;
        const footer = earnedCount === 0
            ? `<div class="gtec-badge-next">🔍 ${total} hidden badge${total === 1 ? '' : 's'} waiting to be discovered…</div>`
            : earnedCount === total
                ? `<div class="gtec-badge-next">Every secret uncovered. Few have done it.</div>`
                : `<div class="gtec-badge-next">🔍 <strong>${earnedCount} / ${total}</strong> secrets discovered</div>`;
        return `
            <div class="gtec-badge-section">
                <div class="gtec-badge-section-title">${cat.title}</div>
                <div class="gtec-badge-grid">${cards}</div>
                ${footer}
            </div>`;
    }

    function renderThresholdSection(cat, stats) {
        const n = Number(stats[cat.stat]) || 0;
        const ordered = cat.badges.slice().reverse(); // easiest first
        const cards = ordered.map(b => {
            const locked = !badgeIsEarned(cat, b, stats);
            if (!locked) return badgeIcon(b);
            const prev = b.threshold === ordered[0].threshold ? 0
                : cat.badges.find(x => x.threshold < b.threshold).threshold;
            const range = b.threshold - prev;
            const intoRange = Math.max(0, n - prev);
            const progress = Math.max(0, Math.min(1, intoRange / range));
            return badgeIcon(b, { locked: true, progress });
        }).join('');

        const next = nextThreshold(cat, n);
        const footer = next
            ? `<div class="gtec-badge-next">🏁 <strong>${n} / ${next.threshold}</strong> ${cat.statLabel} to <strong>${next.name}</strong></div>`
            : `<div class="gtec-badge-next">Every ${cat.title.toLowerCase()} badge earned.</div>`;

        return `
            <div class="gtec-badge-section">
                <div class="gtec-badge-section-title">${cat.title}</div>
                <div class="gtec-badge-grid">${cards}</div>
                ${footer}
            </div>`;
    }

    function renderMatchSection(cat, stats) {
        // Show declared order (Spa, Monza, Suzuka…) instead of the
        // reverse used for threshold ladders so the list feels like a
        // tour itinerary rather than a podium.
        const ordered = cat.badges.slice();
        let earnedCount = 0;
        const cards = ordered.map(b => {
            const won = badgeIsEarned(cat, b, stats);
            // The capstones are shown, but they are not circuits, so
            // they stay out of the "x of y circuits visited" tally.
            if (won && !isCapstone(b)) earnedCount++;
            return won ? badgeIcon(b) : badgeIcon(b, { locked: true });
        }).join('');

        const total  = ordered.filter(b => !isCapstone(b)).length;
        const footer = earnedCount === 0
            ? `<div class="gtec-badge-next">No circuit badges yet. Finish a race to claim your first.</div>`
            : earnedCount === total
                ? `<div class="gtec-badge-next">Every circuit conquered. Untouchable.</div>`
                : `<div class="gtec-badge-next">🏁 <strong>${earnedCount} / ${total}</strong> circuits visited</div>`;

        return `
            <div class="gtec-badge-section">
                <div class="gtec-badge-section-title">${cat.title}</div>
                <div class="gtec-badge-grid">${cards}</div>
                ${footer}
            </div>`;
    }

    function renderSeasonSection(cat, stats) {
        // Display easiest → hardest (Contender left, Dynasty right) so
        // the row reads as a climb instead of starting at the summit.
        const ordered = cat.badges.slice().reverse();
        let earnedCount = 0;
        const cards = ordered.map(b => {
            if (badgeIsEarned(cat, b, stats)) {
                earnedCount++;
                return badgeIcon(b);
            }
            return badgeIcon(b, { locked: true });
        }).join('');
        const total = ordered.length;
        const seasons = (stats.seasonFinishes || []).length;
        const titles  = (stats.seasonFinishes || []).filter(p => p === 1).length;
        const footer = seasons === 0
            ? `<div class="gtec-badge-next">Title badges unlock once a season has been completed.</div>`
            : earnedCount === total
                ? `<div class="gtec-badge-next">Every title earned. Untouchable.</div>`
                : `<div class="gtec-badge-next">🏁 <strong>${titles}</strong> championship${titles === 1 ? '' : 's'} · <strong>${seasons}</strong> season${seasons === 1 ? '' : 's'} finished</div>`;
        return `
            <div class="gtec-badge-section">
                <div class="gtec-badge-section-title">${cat.title}</div>
                <div class="gtec-badge-grid">${cards}</div>
                ${footer}
            </div>`;
    }

    // ---- Public profile cabinet -------------------------------------
    // The old public strip listed every badge ever earned, so it grew
    // without limit — and most of that growth was superseded rungs, with
    // Debut still sitting beside Endurance Specialist. The cabinet keeps
    // each ladder to the rung the driver is actually on, shows the
    // circuits as a set so the gaps are part of the story, and gives the
    // one-off honours room to stand on their own.

    // A rung is any badge with a finite threshold. The Infinity ones
    // (Founding Member, Ambassador…) sit in a threshold category beside
    // the host ladder but aren't rungs, so they never collapse.
    function isRung(b) { return Number.isFinite(b.threshold); }

    function cabLadder(cat, stats, label) {
        const rungs = cat.badges.filter(isRung).slice().sort((a, b) => a.threshold - b.threshold);
        if (!rungs.length) return '';
        let top = null, pos = 0;
        rungs.forEach((b, i) => { if (badgeIsEarned(cat, b, stats)) { top = b; pos = i + 1; } });
        if (!top) return '';
        const pips = rungs.map((b, i) => `<span class="gtec-cab-pip${i < pos ? ' on' : ''}"></span>`).join('');
        // The pips carry position on the ladder; the line underneath is
        // for what the driver has actually done and what it takes to move
        // up. A bare "1 of 6" reads as a score and hides the racing: three
        // races in, it said 1 while the number worth showing was 3.
        // Next rung comes off the badge shown rather than the raw stat, so
        // a hand-granted badge still points at the right target, and the
        // count never reads lower than the rung already reached.
        const nextRung = rungs.find(b => b.threshold > top.threshold) || null;
        const done = Math.max(Number(stats[cat.stat]) || 0, top.threshold);
        const note = nextRung
            ? `${done} / ${nextRung.threshold} ${cat.statLabel} to ${nextRung.name}`
            : 'Top of the ladder';
        return `
            <div class="gtec-cab-ladder" title="${top.name}: ${top.blurb || ''}">
                <span class="gtec-cab-ladder-icon">${iconMarkup(top.icon)}</span>
                <span class="gtec-cab-ladder-body">
                    <span class="gtec-cab-ladder-cat">${label}</span>
                    <span class="gtec-cab-ladder-name">${top.name}</span>
                    <span class="gtec-cab-pips">${pips}</span>
                    <span class="gtec-cab-note">${note}</span>
                </span>
            </div>`;
    }

    function cabTile(b) {
        return `
            <div class="gtec-cab-tile" title="${b.name}: ${b.blurb || ''}">
                <span class="gtec-cab-tile-icon">${iconMarkup(b.icon)}</span>
                <span class="gtec-cab-tile-name">${b.name}</span>
            </div>`;
    }

    function cabShelf(title, meta, body) {
        if (!body) return '';
        return `
            <div class="gtec-cab-shelf">
                <div class="gtec-cab-head">
                    <span class="gtec-cab-title">${title}</span>
                    ${meta ? `<span class="gtec-cab-meta">${meta}</span>` : ''}
                </div>
                ${body}
            </div>`;
    }

    function renderBadgeCabinet(stats) {
        stats = stats || {};
        const byKey    = k => CATEGORIES.find(c => c.key === k);
        const career   = byKey('career');
        const wins     = byKey('victories');
        const community = byKey('community');
        const circuits = byKey('circuits');
        const titles   = byKey('titles');
        const secrets  = byKey('secrets');
        const sprints  = byKey('sprints');
        const feats    = byKey('feats');

        const ladders = [
            career    ? cabLadder(career, stats, 'Career')       : '',
            wins      ? cabLadder(wins, stats, 'Victories')      : '',
            sprints   ? cabLadder(sprints, stats, 'Sprints')     : '',
            community ? cabLadder(community, stats, 'Hosting')   : '',
        ].filter(Boolean).join('');

        let circuitBody = '', circuitMeta = '', capstone = '', circuitsDone = 0;
        if (circuits) {
            const tracks = circuits.badges.filter(b => !isCapstone(b));
            const done   = tracks.filter(b => badgeIsEarned(circuits, b, stats));
            circuitsDone = done.length;
            circuitMeta  = `${done.length} of ${tracks.length}`;
            circuitBody  = `<div class="gtec-cab-set">${tracks.map(b => {
                const on = badgeIsEarned(circuits, b, stats);
                return `<div class="gtec-cab-track${on ? '' : ' locked'}" title="${on ? b.name : b.name + ', not yet raced'}">
                    <span class="gtec-cab-track-icon">${iconMarkup(b.icon)}</span>
                    <span class="gtec-cab-track-name">${b.name}</span>
                </div>`;
            }).join('')}</div>`;
            // Both capstones can be held at once, and World Tour implies
            // nothing about Grand Tour now they cover different sets, so
            // the shelf shows whichever have been won.
            const caps = circuits.badges.filter(b => isCapstone(b) && badgeIsEarned(circuits, b, stats));
            if (caps.length) {
                capstone = `<div class="gtec-cab-tiles gtec-cab-capstone">${caps.map(cabTile).join('')}</div>`;
            }
        }

        const honours    = community ? community.badges.filter(b => !isRung(b) && badgeIsEarned(community, b, stats)) : [];
        // Titles are a ladder too, just one built from finishing
        // positions rather than a threshold: winning the championship
        // also satisfies top-5 and top-10, so a champion would otherwise
        // display Season Champion, Challenger and Contender for the same
        // season. Declaration order runs hardest first, so the first
        // earned badge is the best one.
        const bestTitle  = titles    ? titles.badges.find(b => badgeIsEarned(titles, b, stats))     : null;
        const titleList  = bestTitle ? [bestTitle] : [];
        const secretList = secrets   ? secrets.badges.filter(b => badgeIsEarned(secrets, b, stats)) : [];
        const featList   = feats     ? feats.badges.filter(b => badgeIsEarned(feats, b, stats))     : [];

        // A driver who has earned nothing yet gets no cabinet at all,
        // rather than a case of empty shelves.
        if (!ladders && !circuitsDone && !honours.length && !titleList.length
            && !secretList.length && !featList.length) return '';

        const tiles = list => `<div class="gtec-cab-tiles">${list.map(cabTile).join('')}</div>`;
        const shelves =
            cabShelf('Progress', '', ladders ? `<div class="gtec-cab-ladders">${ladders}</div>` : '') +
            cabShelf('Circuits', circuitMeta, circuitBody + capstone) +
            cabShelf('Feats', featList.length ? String(featList.length) : '', featList.length ? tiles(featList) : '') +
            cabShelf('Titles', '', titleList.length ? tiles(titleList) : '') +
            cabShelf('Honours', '', honours.length ? tiles(honours) : '') +
            cabShelf('Rare finds', secretList.length ? String(secretList.length) : '', secretList.length ? tiles(secretList) : '');

        return `<div class="gtec-cabinet">${shelves}</div>`;
    }

    // Inject CSS once.
    if (!document.getElementById('gtec-badge-styles')) {
        const style = document.createElement('style');
        style.id = 'gtec-badge-styles';
        style.textContent = `
            /* ---- public profile cabinet ---- */
            .gtec-cabinet {
                background: rgba(var(--bg-1-rgb), 0.55);
                border: 1px solid rgba(255, 255, 255, 0.08);
                border-radius: 14px;
                overflow: hidden;
            }
            .gtec-cab-shelf { padding: 1.15rem 1.25rem; border-bottom: 1px solid rgba(255,255,255,0.05); }
            .gtec-cab-shelf:last-child { border-bottom: 0; }
            .gtec-cab-head { display: flex; align-items: baseline; justify-content: space-between; gap: 1rem; margin-bottom: 0.8rem; }
            .gtec-cab-title {
                font-family: 'Orbitron', sans-serif; font-size: 0.56rem; font-weight: 700;
                letter-spacing: 0.24em; text-transform: uppercase; color: var(--muted, #94a3b8);
            }
            .gtec-cab-meta {
                font-family: 'Orbitron', sans-serif; font-size: 0.56rem; font-weight: 700;
                letter-spacing: 0.12em; color: var(--gold-deep, #c79a3a); font-variant-numeric: tabular-nums;
            }
            .gtec-cab-ladders { display: grid; grid-template-columns: repeat(auto-fit, minmax(215px, 1fr)); gap: 0.75rem; }
            .gtec-cab-ladder {
                display: flex; align-items: center; gap: 0.75rem;
                background: rgba(255,255,255,0.03); border: 1px solid rgba(255,255,255,0.07);
                border-radius: 12px; padding: 0.7rem 0.85rem;
            }
            .gtec-cab-ladder-icon { flex: 0 0 auto; width: 42px; height: 42px; display: flex; align-items: center; justify-content: center; font-size: 1.4rem; }
            .gtec-cab-ladder-icon img { width: 42px; height: 42px; object-fit: contain; display: block; }
            .gtec-cab-ladder-body { min-width: 0; display: flex; flex-direction: column; }
            .gtec-cab-ladder-cat {
                font-family: 'Orbitron', sans-serif; font-size: 0.46rem; font-weight: 700;
                letter-spacing: 0.2em; text-transform: uppercase; color: var(--gold-deep, #c79a3a);
            }
            .gtec-cab-ladder-name {
                font-family: 'Anton', sans-serif; font-size: 0.95rem; letter-spacing: 0.02em;
                text-transform: uppercase; line-height: 1.15; margin-top: 0.1rem; color: var(--text, #f1f5f9);
            }
            .gtec-cab-pips { display: flex; align-items: center; gap: 0.25rem; margin-top: 0.35rem; }
            .gtec-cab-pip { width: 12px; height: 3.5px; border-radius: 2px; background: rgba(255,255,255,0.14); }
            .gtec-cab-pip.on { background: var(--gold, #ffd166); }
            .gtec-cab-note {
                font-family: 'Orbitron', sans-serif; font-size: 0.48rem; font-weight: 700;
                letter-spacing: 0.08em; text-transform: uppercase; color: var(--muted, #94a3b8);
                margin-top: 0.3rem; font-variant-numeric: tabular-nums; line-height: 1.35;
            }
            .gtec-cab-set { display: flex; flex-wrap: wrap; gap: 0.5rem; }
            .gtec-cab-track { width: 64px; display: flex; flex-direction: column; align-items: center; gap: 0.28rem; text-align: center; }
            .gtec-cab-track-icon { font-size: 1.3rem; }
            .gtec-cab-track-icon img { width: 38px; height: 38px; object-fit: contain; display: block; }
            .gtec-cab-track-name {
                font-family: 'Orbitron', sans-serif; font-size: 0.43rem; font-weight: 700;
                letter-spacing: 0.06em; text-transform: uppercase; color: var(--muted, #94a3b8); line-height: 1.2;
            }
            .gtec-cab-track.locked .gtec-cab-track-icon img { filter: grayscale(1) brightness(0.45); opacity: 0.5; }
            .gtec-cab-track.locked .gtec-cab-track-name { color: rgba(148,163,184,0.4); }
            .gtec-cab-tiles { display: flex; flex-wrap: wrap; gap: 0.8rem 0.5rem; }
            .gtec-cab-capstone { margin-top: 0.9rem; }
            .gtec-cab-tile { width: 74px; display: flex; flex-direction: column; align-items: center; gap: 0.3rem; text-align: center; }
            .gtec-cab-tile-icon { font-size: 1.5rem; }
            .gtec-cab-tile-icon img { width: 46px; height: 46px; object-fit: contain; display: block; }
            .gtec-cab-tile-name {
                font-family: 'Orbitron', sans-serif; font-size: 0.45rem; font-weight: 700;
                letter-spacing: 0.07em; text-transform: uppercase; color: var(--muted, #94a3b8); line-height: 1.25;
            }
            @media (max-width: 560px) {
                .gtec-cab-shelf { padding: 1rem; }
                .gtec-cab-tile { width: 66px; }
            }
            .gtec-badge-section + .gtec-badge-section { margin-top: 1.5rem; }
            .gtec-badge-section-title {
                font-family: 'Orbitron', sans-serif;
                font-size: 0.62rem;
                font-weight: 700;
                letter-spacing: 0.3em;
                text-transform: uppercase;
                color: var(--gold, #ffd166);
                margin-bottom: 0.5rem;
            }
            .gtec-badge-grid {
                display: grid;
                grid-template-columns: repeat(auto-fill, minmax(110px, 1fr));
                gap: 0.85rem 0.65rem;
                margin: 0.25rem 0 0.4rem;
            }
            .gtec-badge {
                position: relative;
                display: flex;
                flex-direction: column;
                align-items: center;
                gap: 0.35rem;
                padding: 0.6rem 0.45rem 0.5rem;
                background: linear-gradient(160deg, rgba(255,209,102,0.14), rgba(255,209,102,0.04));
                border: 1px solid rgba(255,209,102,0.4);
                border-radius: 10px;
                min-width: 84px;
                transition: transform 0.15s ease, box-shadow 0.15s ease;
            }
            .gtec-badge:hover { transform: translateY(-2px); box-shadow: 0 6px 20px rgba(255,209,102,0.18); }
            .gtec-badge.gtec-badge-artwork {
                background: none;
                border: none;
                box-shadow: none;
            }
            .gtec-badge.gtec-badge-artwork:hover { box-shadow: none; }
            .gtec-badge-locked {
                background: linear-gradient(160deg, rgba(255,255,255,0.04), rgba(255,255,255,0.02));
                border-color: rgba(255,255,255,0.1);
                opacity: 0.75;
            }
            .gtec-badge-locked .gtec-badge-label { color: rgba(148,163,184,0.55); }
            .gtec-badge-secret {
                background: linear-gradient(160deg, rgba(255,255,255,0.03), rgba(255,255,255,0.01)) !important;
                border-style: dashed !important;
                border-color: rgba(255,255,255,0.18) !important;
                opacity: 0.6;
            }
            .gtec-badge-secret .gtec-badge-icon {
                background: radial-gradient(circle at 30% 25%, rgba(255,255,255,0.05), rgba(0,0,0,0.5) 75%) !important;
                border-color: rgba(255,255,255,0.18) !important;
                box-shadow: none !important;
                color: rgba(148,163,184,0.6);
                font-family: 'Anton', sans-serif !important;
                font-weight: 900;
                filter: none !important;
            }
            .gtec-badge-secret .gtec-badge-label {
                color: rgba(148,163,184,0.45) !important;
                letter-spacing: 0.3em;
            }
            .gtec-badge-locked:hover { transform: none; box-shadow: none; }
            .gtec-badge-icon {
                font-size: 1.5rem;
                line-height: 1;
                width: 46px; height: 46px;
                display: flex; align-items: center; justify-content: center;
                border-radius: 50%;
                background: radial-gradient(circle at 30% 25%, rgba(255,255,255,0.25), rgba(0,0,0,0.5) 75%);
                border: 2px solid rgba(255,209,102,0.55);
                box-shadow: inset 0 0 12px rgba(255,209,102,0.18);
                font-family: 'Apple Color Emoji', 'Segoe UI Emoji', 'Noto Color Emoji', sans-serif;
                overflow: hidden;
            }
            .gtec-badge-icon img {
                width: 100%; height: 100%;
                object-fit: cover;
                border-radius: 50%;
            }
            .gtec-badge-locked .gtec-badge-icon {
                background: radial-gradient(circle at 30% 25%, rgba(255,255,255,0.05), rgba(0,0,0,0.4) 75%);
                border-color: rgba(255,255,255,0.15);
                box-shadow: none;
                filter: grayscale(1) brightness(0.65);
            }
            .gtec-badge-icon.gtec-badge-artwork {
                background: none;
                border: none;
                box-shadow: none;
                border-radius: 0;
            }
            .gtec-badge-icon.gtec-badge-artwork img {
                border-radius: 0;
                object-fit: contain;
            }
            .gtec-badge-locked .gtec-badge-icon.gtec-badge-artwork {
                background: none;
                border: none;
                box-shadow: none;
            }
            .gtec-badge-label {
                font-family: 'Orbitron', sans-serif;
                font-size: 0.55rem;
                font-weight: 700;
                letter-spacing: 0.18em;
                text-transform: uppercase;
                color: var(--gold, #ffd166);
                text-align: center;
                line-height: 1.2;
            }
            .gtec-badge-lock {
                position: absolute;
                top: 0.35rem; right: 0.4rem;
                font-size: 0.65rem;
                opacity: 0.6;
            }
            .gtec-badge-progress {
                position: absolute;
                top: 0.4rem; left: 50%;
                transform: translateX(-50%);
                width: 50px; height: 50px;
                border-radius: 50%;
                background: conic-gradient(rgba(255,209,102,0.55) calc(var(--p) * 1%), transparent 0);
                mask: radial-gradient(transparent 21px, #000 22px, #000 24px, transparent 25px);
                -webkit-mask: radial-gradient(transparent 21px, #000 22px, #000 24px, transparent 25px);
                pointer-events: none;
            }
            .gtec-badge-next {
                font-family: 'Orbitron', sans-serif;
                font-size: 0.7rem;
                letter-spacing: 0.15em;
                text-transform: uppercase;
                color: rgba(148,163,184,0.75);
                margin-top: 0.85rem;
                text-align: center;
            }
            .gtec-badge-next strong { color: var(--gold, #ffd166); font-weight: 700; }
        `;
        document.head.appendChild(style);
    }

    window.BADGE_CATEGORIES   = CATEGORIES;
    window.renderBadgeCabinet = renderBadgeCabinet;
    window.renderBadgeGrid    = renderBadgeGrid;
    // Shared with other pages that render their own compact badge chips
    // (driver cards, admin's manual-badge picker) so a badge's icon — emoji
    // or custom PNG — never has to be interpreted more than once.
    window.gtecBadgeIsImage     = isImageIcon;
    window.gtecBadgeIconMarkup  = iconMarkup;
})();
