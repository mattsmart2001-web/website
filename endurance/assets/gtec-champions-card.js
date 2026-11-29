/* GTEC champions card — paints a 1080×1350 PNG of a season's two
   champions and hands it over for sharing or download. Same ground,
   fonts and furniture as the driver share card, so a season graphic
   looks like it came from the same place as everything else.

   Only API surface:

       window.gtecChampionsCard({
           season: { name: 'GTEC Championship Season 1' },
           driver: { display_name, career_number, photo_url, team_name,
                     manufacturer_name, manufacturer_color,
                     points, wins, podiums },
           team:   { name, manufacturer_name, manufacturer_color,
                     points, wins, podiums,
                     drivers: [{ display_name, points }] },
           buttonEl: <button> to show progress on,
       });

   Degrades the same way the other cards do: missing photo falls back to
   initials, missing fonts fall back to Impact and system sans, and no
   Web Share means a straight download. */
(function () {
    'use strict';

    // Read the palette at draw time, not at load time, so it does not
    // matter which script the page lists first and a future season's
    // colours are picked up without touching this file.
    function TH()   { return window.GTEC_THEME || {}; }
    function TBG()  { return TH().bg  || '#050608'; }
    function TBG1() { return TH().bg1 || '#0a0e15'; }
    function TBG2() { return TH().bg2 || '#11161f'; }
    function TA(which, a) {
        var t = TH();
        if (t.alpha) return t.alpha(which, a);
        var fb = { bg: '5,6,8', bg1: '10,14,21', bg2: '17,22,31' }[which] || '5,6,8';
        return 'rgba(' + fb + ',' + a + ')';
    }

    const W = 1080;
    const H = 1350;
    const GOLD  = '#ffd166';
    const MUTED = 'rgba(148,163,184,0.85)';
    const SITE  = 'sparkstheory.co.uk';

    async function ensureFonts() {
        if (!document.fonts || !document.fonts.load) return;
        try {
            await Promise.race([
                Promise.all([
                    document.fonts.load('400 96px "Anton"'),
                    document.fonts.load('800 26px "Orbitron"'),
                    document.fonts.load('700 24px "Inter"'),
                ]),
                new Promise(r => setTimeout(r, 1500)),
            ]);
        } catch (_) {/* ignore */}
    }

    function loadImage(url, crossOrigin = 'anonymous') {
        return new Promise(resolve => {
            if (!url) return resolve(null);
            const img = new Image();
            if (crossOrigin) img.crossOrigin = crossOrigin;
            img.onload  = () => resolve(img);
            img.onerror = () => resolve(null);
            img.src = url;
        });
    }

    function roundRect(ctx, x, y, w, h, r) {
        ctx.beginPath();
        ctx.moveTo(x + r, y);
        ctx.lineTo(x + w - r, y);
        ctx.quadraticCurveTo(x + w, y, x + w, y + r);
        ctx.lineTo(x + w, y + h - r);
        ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
        ctx.lineTo(x + r, y + h);
        ctx.quadraticCurveTo(x, y + h, x, y + h - r);
        ctx.lineTo(x, y + r);
        ctx.quadraticCurveTo(x, y, x + r, y);
        ctx.closePath();
    }

    // Shrinks a line until it fits, rather than letting a long team name
    // run off the card. Returns the size it settled on.
    function fitText(ctx, text, maxW, startPx, family, minPx) {
        let px = startPx;
        for (;;) {
            ctx.font = `${family.weight} ${px}px ${family.stack}`;
            if (ctx.measureText(text).width <= maxW || px <= (minPx || 24)) return px;
            px -= 2;
        }
    }

    const ANTON = { weight: '400', stack: '"Anton", Impact, sans-serif' };
    const ORBIT = { weight: '800', stack: '"Orbitron", system-ui, sans-serif' };

    function starfield(ctx) {
        // The same quiet scatter the site has behind its pages. Fixed
        // pseudo-random so a re-render produces an identical card.
        let seed = 20260801;
        const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff;
        for (let i = 0; i < 220; i++) {
            const x = rnd() * W, y = rnd() * H, r = rnd() * 1.4 + 0.3;
            ctx.fillStyle = `rgba(255,255,255,${(rnd() * 0.22 + 0.04).toFixed(3)})`;
            ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill();
        }
    }

    // A row of figures under a champion. Three is the right number: it
    // reads at a glance and still says something.
    function statRow(ctx, x, y, items) {
        const gap = 26, bh = 74, pad = 22;
        let cx = x;
        items.forEach(([label, value]) => {
            ctx.font = `800 18px ${ORBIT.stack}`;
            const lw = ctx.measureText(label).width;
            ctx.font = `400 42px ${ANTON.stack}`;
            const vw = ctx.measureText(String(value)).width;
            const bw = pad + Math.max(lw, vw) + pad;

            ctx.fillStyle = TA('bg2', 0.85);
            roundRect(ctx, cx, y, bw, bh, 10); ctx.fill();
            ctx.strokeStyle = 'rgba(255,255,255,0.07)'; ctx.lineWidth = 1.5;
            roundRect(ctx, cx, y, bw, bh, 10); ctx.stroke();

            ctx.textAlign = 'center';
            ctx.fillStyle = MUTED;
            ctx.font = `800 17px ${ORBIT.stack}`;
            ctx.fillText(label, cx + bw / 2, y + 26);
            ctx.fillStyle = GOLD;
            ctx.font = `400 40px ${ANTON.stack}`;
            ctx.fillText(String(value), cx + bw / 2, y + 62);
            ctx.textAlign = 'left';

            cx += bw + gap;
        });
        return cx;
    }

    async function drawCard(opts) {
        const { season = {}, driver = {}, team = {} } = opts;
        const canvas = document.createElement('canvas');
        canvas.width = W; canvas.height = H;
        const ctx = canvas.getContext('2d');
        const hasLS = ('letterSpacing' in ctx);
        const setLS = v => { if (hasLS) ctx.letterSpacing = v; };

        /* ---------- ground ---------- */
        ctx.fillStyle = TBG();
        ctx.fillRect(0, 0, W, H);
        const wash = ctx.createLinearGradient(0, 0, 0, H);
        wash.addColorStop(0, TA('bg1', 0.9));
        wash.addColorStop(0.5, TA('bg', 0.2));
        wash.addColorStop(1, TA('bg1', 0.75));
        ctx.fillStyle = wash; ctx.fillRect(0, 0, W, H);
        starfield(ctx);

        /* ---------- gold frame ---------- */
        ctx.strokeStyle = 'rgba(255,209,102,0.30)'; ctx.lineWidth = 2;
        roundRect(ctx, 24, 24, W - 48, H - 48, 20); ctx.stroke();

        /* ---------- masthead ---------- */
        const logo = await loadImage('/endurance/assets/gtec-logo.png');
        if (logo) {
            const lw = 230, lh = lw * (logo.height / logo.width);
            ctx.globalAlpha = 0.95;
            ctx.drawImage(logo, (W - lw) / 2, 74, lw, lh);
            ctx.globalAlpha = 1;
        } else {
            ctx.textAlign = 'center'; ctx.fillStyle = '#fff';
            ctx.font = `400 64px ${ANTON.stack}`;
            ctx.fillText('GTEC', W / 2, 130);
        }

        ctx.textAlign = 'center';
        setLS('6px');
        ctx.fillStyle = GOLD;
        ctx.font = `800 20px ${ORBIT.stack}`;
        ctx.fillText((season.name || 'Season').toUpperCase(), W / 2, 188);
        setLS('0px');

        ctx.fillStyle = '#ffffff';
        const champSize = fitText(ctx, 'CHAMPIONS', W - 200, 112, ANTON, 60);
        ctx.font = `400 ${champSize}px ${ANTON.stack}`;
        ctx.fillText('CHAMPIONS', W / 2, 322);

        // Hairline under the title, the site's own divider.
        ctx.strokeStyle = 'rgba(255,209,102,0.25)'; ctx.lineWidth = 1.5;
        ctx.beginPath(); ctx.moveTo(90, 356); ctx.lineTo(W - 90, 356); ctx.stroke();
        ctx.textAlign = 'left';

        /* ---------- drivers' champion ---------- */
        const PX = 60, PW = W - PX * 2;
        const dTop = 398, dH = 340;
        ctx.fillStyle = TA('bg1', 0.92);
        roundRect(ctx, PX, dTop, PW, dH, 16); ctx.fill();
        ctx.strokeStyle = 'rgba(255,255,255,0.08)'; ctx.lineWidth = 1.5;
        roundRect(ctx, PX, dTop, PW, dH, 16); ctx.stroke();

        // Manufacturer colour down the panel's leading edge.
        ctx.save();
        roundRect(ctx, PX, dTop, PW, dH, 16); ctx.clip();
        ctx.fillStyle = driver.manufacturer_color || GOLD;
        ctx.fillRect(PX, dTop, 7, dH);
        ctx.restore();

        // A ghost 1, the same device as the ghost race number.
        ctx.save();
        ctx.globalAlpha = 0.05; ctx.fillStyle = '#ffffff';
        ctx.font = `900 300px ${ORBIT.stack}`;
        ctx.textAlign = 'right'; ctx.textBaseline = 'middle';
        ctx.fillText('1', W - 100, dTop + dH / 2);
        ctx.restore();
        ctx.textAlign = 'left'; ctx.textBaseline = 'alphabetic';

        // Portrait, circular, with a gold ring.
        const pr = 86, pcx = PX + 56 + pr, pcy = dTop + dH / 2;
        const photo = await loadImage(driver.photo_url);
        ctx.save();
        ctx.beginPath(); ctx.arc(pcx, pcy, pr, 0, Math.PI * 2); ctx.clip();
        ctx.fillStyle = TBG2(); ctx.fillRect(pcx - pr, pcy - pr, pr * 2, pr * 2);
        if (photo) {
            const ar = photo.width / photo.height;
            let dw = pr * 2, dh = pr * 2;
            if (ar > 1) dw = dh * ar; else dh = dw / ar;
            ctx.drawImage(photo, pcx - dw / 2, pcy - dh / 2, dw, dh);
        } else {
            const ini = (driver.display_name || '?').replace(/[^A-Za-z ]/g, '')
                .split(/\s+/).filter(Boolean).slice(0, 2).map(s => s[0]).join('').toUpperCase();
            ctx.fillStyle = 'rgba(255,209,102,0.22)';
            ctx.font = `400 86px ${ANTON.stack}`;
            ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
            ctx.fillText(ini || '?', pcx, pcy + 4);
            ctx.textAlign = 'left'; ctx.textBaseline = 'alphabetic';
        }
        ctx.restore();
        ctx.strokeStyle = GOLD; ctx.lineWidth = 3;
        ctx.beginPath(); ctx.arc(pcx, pcy, pr, 0, Math.PI * 2); ctx.stroke();

        const tx = pcx + pr + 44;
        setLS('5px');
        ctx.fillStyle = GOLD; ctx.font = `800 19px ${ORBIT.stack}`;
        ctx.fillText("DRIVERS' CHAMPION", tx, dTop + 74);
        setLS('0px');

        const nameMax = PW - (tx - PX) - 56;
        const dName = (driver.display_name || '').toUpperCase();
        const dSize = fitText(ctx, dName, nameMax, 72, ANTON, 36);
        ctx.fillStyle = '#ffffff';
        ctx.font = `400 ${dSize}px ${ANTON.stack}`;
        ctx.fillText(dName, tx, dTop + 144);

        const sub = [
            driver.career_number != null ? '#' + driver.career_number : null,
            driver.team_name || 'Free agent',
            driver.manufacturer_name || null,
        ].filter(Boolean).join('  ·  ');
        ctx.fillStyle = MUTED;
        ctx.font = `600 24px "Inter", system-ui, sans-serif`;
        ctx.fillText(sub, tx, dTop + 184);

        statRow(ctx, tx, dTop + 212, [
            ['POINTS',  driver.points   ?? 0],
            ['WINS',    driver.wins     ?? 0],
            ['PODIUMS', driver.podiums  ?? 0],
        ]);

        /* ---------- teams' champion ---------- */
        const tTop = dTop + dH + 40, tH = 420;
        ctx.fillStyle = TA('bg1', 0.92);
        roundRect(ctx, PX, tTop, PW, tH, 16); ctx.fill();
        ctx.strokeStyle = 'rgba(255,255,255,0.08)'; ctx.lineWidth = 1.5;
        roundRect(ctx, PX, tTop, PW, tH, 16); ctx.stroke();

        ctx.save();
        roundRect(ctx, PX, tTop, PW, tH, 16); ctx.clip();
        ctx.fillStyle = team.manufacturer_color || GOLD;
        ctx.fillRect(PX, tTop, 7, tH);
        ctx.restore();

        ctx.save();
        ctx.globalAlpha = 0.05; ctx.fillStyle = '#ffffff';
        ctx.font = `900 300px ${ORBIT.stack}`;
        ctx.textAlign = 'right'; ctx.textBaseline = 'middle';
        ctx.fillText('1', W - 100, tTop + tH / 2);
        ctx.restore();
        ctx.textAlign = 'left'; ctx.textBaseline = 'alphabetic';

        setLS('5px');
        ctx.fillStyle = GOLD; ctx.font = `800 19px ${ORBIT.stack}`;
        ctx.fillText("TEAMS' CHAMPION", PX + 60, tTop + 72);
        setLS('0px');

        const tName = (team.name || '').toUpperCase();
        const tSize = fitText(ctx, tName, PW - 120, 72, ANTON, 34);
        ctx.fillStyle = '#ffffff';
        ctx.font = `400 ${tSize}px ${ANTON.stack}`;
        ctx.fillText(tName, PX + 60, tTop + 148);

        if (team.manufacturer_name) {
            ctx.fillStyle = MUTED;
            ctx.font = `600 24px "Inter", system-ui, sans-serif`;
            ctx.fillText(team.manufacturer_name, PX + 60, tTop + 190);
        }

        statRow(ctx, PX + 60, tTop + 220, [
            ['POINTS',  team.points  ?? 0],
            ['WINS',    team.wins    ?? 0],
            ['PODIUMS', team.podiums ?? 0],
        ]);

        // The drivers who won it. A team title is two people, and leaving
        // them off a champions graphic would be the one thing to get wrong.
        const roster = (team.drivers || []).filter(Boolean);
        if (roster.length) {
            setLS('4px');
            ctx.fillStyle = 'rgba(148,163,184,0.7)';
            ctx.font = `800 15px ${ORBIT.stack}`;
            ctx.fillText('WON BY', PX + 60, tTop + 340);
            setLS('0px');
            ctx.fillStyle = '#e8edf5';
            const line = roster.map(d => d.display_name
                + (d.points != null ? ' (' + d.points + ')' : '')).join('   ·   ');
            const rSize = fitText(ctx, line, PW - 120, 28, { weight: '700', stack: '"Inter", system-ui, sans-serif' }, 17);
            ctx.font = `700 ${rSize}px "Inter", system-ui, sans-serif`;
            ctx.fillText(line, PX + 60, tTop + 378);
        }

        /* ---------- footer ---------- */
        ctx.textAlign = 'center';
        setLS('4px');
        ctx.fillStyle = 'rgba(148,163,184,0.75)';
        ctx.font = `800 18px ${ORBIT.stack}`;
        ctx.fillText(SITE.toUpperCase(), W / 2, H - 62);
        setLS('0px');
        ctx.textAlign = 'left';

        return canvas;
    }

    function canvasToBlob(canvas) {
        return new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
    }

    window.gtecChampionsCard = async function (opts) {
        const btn = opts.buttonEl;
        const was = btn ? btn.textContent : null;
        if (btn) { btn.disabled = true; btn.textContent = 'Preparing…'; }
        try {
            await ensureFonts();
            const canvas = await drawCard(opts);
            const blob = await canvasToBlob(canvas);
            const slug = (opts.season?.name || 'season').toLowerCase()
                .replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
            const file = new File([blob], `gtec-${slug}-champions.png`, { type: 'image/png' });

            if (navigator.canShare && navigator.canShare({ files: [file] })) {
                await navigator.share({ files: [file], title: 'GTEC Champions' });
                if (btn) btn.textContent = 'Shared';
            } else {
                const url = URL.createObjectURL(blob);
                const a = document.createElement('a');
                a.href = url; a.download = file.name;
                document.body.appendChild(a); a.click(); a.remove();
                setTimeout(() => URL.revokeObjectURL(url), 1000);
                if (btn) btn.textContent = 'Downloaded';
            }
        } catch (err) {
            if (btn) btn.textContent = 'Could not make the card';
            throw err;
        } finally {
            if (btn) setTimeout(() => { btn.disabled = false; btn.textContent = was; }, 2200);
        }
    };
    /* ================================================================
       The final standings: top three drivers and top three teams, on
       one centred, symmetrical card.

           window.gtecPodiumCard({
               season:  { name },
               drivers: [ {display_name, career_number, photo_url,
                           team_name, manufacturer_name,
                           manufacturer_color, points, wins}, ... x3 ],
               teams:   [ {name, manufacturer_name, manufacturer_color,
                           points, wins, drivers:[{display_name}]}, ...x3 ],
               buttonEl,
           });

       Everything is measured and placed from the centre line rather
       than from a left margin, so a long team name grows outwards in
       both directions and the card stays balanced whatever the data
       happens to be.
       ================================================================ */

    const PW_ = 1080, PH_ = 1300;
    // Gold, silver, bronze. The second and third rings are what make the
    // order readable before a single word has been read.
    const PLACE = ['#ffd166', '#cbd5e1', '#cd8b5a'];

    // Draws a line made of several pieces as one centred group, instead
    // of centring each piece and watching them drift apart.
    function centredGroup(ctx, cy, pieces) {
        let total = 0;
        pieces.forEach(p => { ctx.font = p.font; p.w = ctx.measureText(p.text).width; total += p.w + (p.gap || 0); });
        let x = (PW_ - total) / 2;
        ctx.textAlign = 'left';
        pieces.forEach(p => {
            ctx.font = p.font; ctx.fillStyle = p.fill;
            ctx.fillText(p.text, x, cy);
            x += p.w + (p.gap || 0);
        });
    }

    async function drawPodiumColumn(ctx, cx, top, d, idx) {
        const big = idx === 0;
        const r   = big ? 82 : 62;
        const ring = PLACE[idx];
        const pcy = top + r;

        const photo = await loadImage(d.photo_url);
        ctx.save();
        ctx.beginPath(); ctx.arc(cx, pcy, r, 0, Math.PI * 2); ctx.clip();
        ctx.fillStyle = TBG2(); ctx.fillRect(cx - r, pcy - r, r * 2, r * 2);
        if (photo) {
            const ar = photo.width / photo.height;
            let dw = r * 2, dh = r * 2;
            if (ar > 1) dw = dh * ar; else dh = dw / ar;
            ctx.drawImage(photo, cx - dw / 2, pcy - dh / 2, dw, dh);
        } else {
            const ini = (d.display_name || '?').replace(/[^A-Za-z ]/g, '')
                .split(/\s+/).filter(Boolean).slice(0, 2).map(x => x[0]).join('').toUpperCase();
            ctx.fillStyle = 'rgba(255,209,102,0.22)';
            ctx.font = `400 ${big ? 84 : 62}px ${ANTON.stack}`;
            ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
            ctx.fillText(ini || '?', cx, pcy + 3);
            ctx.textBaseline = 'alphabetic';
        }
        ctx.restore();
        ctx.strokeStyle = ring; ctx.lineWidth = big ? 4 : 3;
        ctx.beginPath(); ctx.arc(cx, pcy, r, 0, Math.PI * 2); ctx.stroke();

        // Position chip, sitting on the bottom edge of the portrait.
        const chr = big ? 27 : 23;
        const chy = pcy + r;
        ctx.fillStyle = TBG();
        ctx.beginPath(); ctx.arc(cx, chy, chr + 4, 0, Math.PI * 2); ctx.fill();
        ctx.fillStyle = ring;
        ctx.beginPath(); ctx.arc(cx, chy, chr, 0, Math.PI * 2); ctx.fill();
        ctx.fillStyle = '#0a0e15';
        ctx.font = `400 ${big ? 36 : 31}px ${ANTON.stack}`;
        ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
        ctx.fillText(String(idx + 1), cx, chy + 2);
        ctx.textBaseline = 'alphabetic';

        const colW = big ? 330 : 300;
        let y = chy + chr + 50;

        const nm = (d.display_name || '').toUpperCase();
        const nmSize = fitText(ctx, nm, colW, big ? 44 : 36, ANTON, 20);
        ctx.fillStyle = '#ffffff';
        ctx.font = `400 ${nmSize}px ${ANTON.stack}`;
        ctx.fillText(nm, cx, y);

        y += 32;
        const sub = d.team_name || 'Free agent';
        const subSize = fitText(ctx, sub, colW, 19, { weight: '600', stack: '"Inter", system-ui, sans-serif' }, 13);
        ctx.fillStyle = MUTED;
        ctx.font = `600 ${subSize}px "Inter", system-ui, sans-serif`;
        ctx.fillText(sub, cx, y);

        // The slot is advanced whether or not there is a marque to put in
        // it, so a free agent's points stay on the same baseline as the
        // other two. Otherwise one column rides 24px high and the row
        // stops reading as a podium.
        y += 24;
        if (d.manufacturer_name) {
            ctx.fillStyle = 'rgba(148,163,184,0.72)';
            ctx.font = `800 13px ${ORBIT.stack}`;
            ctx.fillText(d.manufacturer_name.toUpperCase(), cx, y);
        }

        y += 44;
        ctx.fillStyle = ring;
        ctx.font = `400 ${big ? 50 : 42}px ${ANTON.stack}`;
        ctx.fillText(String(d.points ?? 0), cx, y);
        ctx.fillStyle = 'rgba(148,163,184,0.7)';
        ctx.font = `800 13px ${ORBIT.stack}`;
        ctx.fillText('POINTS', cx, y + 22);

        ctx.textAlign = 'left';
    }

    function drawTeamRow(ctx, cy, t, idx) {
        const ring = PLACE[idx];

        // Position chip and team name as one centred group.
        const chipD = 42;
        const name = (t.name || '').toUpperCase();
        let nmSize = fitText(ctx, name, PW_ - 300, 40, ANTON, 22);
        ctx.font = `400 ${nmSize}px ${ANTON.stack}`;
        const nmW = ctx.measureText(name).width;
        const total = chipD + 20 + nmW;
        let x = (PW_ - total) / 2;

        ctx.fillStyle = ring;
        roundRect(ctx, x, cy - chipD + 10, chipD, chipD, 9); ctx.fill();
        ctx.fillStyle = '#0a0e15';
        ctx.font = `400 30px ${ANTON.stack}`;
        ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
        ctx.fillText(String(idx + 1), x + chipD / 2, cy - chipD + 10 + chipD / 2 + 1);
        ctx.textBaseline = 'alphabetic'; ctx.textAlign = 'left';

        ctx.fillStyle = '#ffffff';
        ctx.font = `400 ${nmSize}px ${ANTON.stack}`;
        ctx.fillText(name, x + chipD + 20, cy);

        // One quiet line beneath: marque, points, and the drivers who
        // actually won it.
        const bits = [];
        if (t.manufacturer_name) bits.push(t.manufacturer_name);
        bits.push((t.points ?? 0) + ' pts');
        const who = (t.drivers || []).map(d => d.display_name).filter(Boolean);
        if (who.length) bits.push(who.join(' & '));
        const line = bits.join('   ·   ');
        const lsz = fitText(ctx, line, PW_ - 200, 19, { weight: '600', stack: '"Inter", system-ui, sans-serif' }, 13);
        ctx.textAlign = 'center';
        ctx.fillStyle = MUTED;
        ctx.font = `600 ${lsz}px "Inter", system-ui, sans-serif`;
        ctx.fillText(line, PW_ / 2, cy + 30);
        ctx.textAlign = 'left';
    }

    function sectionLabel(ctx, text, y) {
        const hasLS = ('letterSpacing' in ctx);
        if (hasLS) ctx.letterSpacing = '7px';
        ctx.textAlign = 'center';
        ctx.fillStyle = GOLD;
        ctx.font = `800 20px ${ORBIT.stack}`;
        ctx.fillText(text, PW_ / 2, y);
        if (hasLS) ctx.letterSpacing = '0px';

        // Short rules either side, so the label reads as a divider.
        ctx.font = `800 20px ${ORBIT.stack}`;
        const w = ctx.measureText(text).width + 90;
        ctx.strokeStyle = 'rgba(255,209,102,0.22)'; ctx.lineWidth = 1.5;
        ctx.beginPath();
        ctx.moveTo(90, y - 7); ctx.lineTo(PW_ / 2 - w / 2, y - 7);
        ctx.moveTo(PW_ / 2 + w / 2, y - 7); ctx.lineTo(PW_ - 90, y - 7);
        ctx.stroke();
        ctx.textAlign = 'left';
    }

    async function drawPodium(opts) {
        const { season = {}, drivers = [], teams = [] } = opts;
        const canvas = document.createElement('canvas');
        canvas.width = PW_; canvas.height = PH_;
        const ctx = canvas.getContext('2d');
        const hasLS = ('letterSpacing' in ctx);
        const setLS = v => { if (hasLS) ctx.letterSpacing = v; };

        ctx.fillStyle = TBG();
        ctx.fillRect(0, 0, PW_, PH_);
        const wash = ctx.createLinearGradient(0, 0, 0, PH_);
        wash.addColorStop(0, TA('bg1', 0.9));
        wash.addColorStop(0.5, TA('bg', 0.2));
        wash.addColorStop(1, TA('bg1', 0.8));
        ctx.fillStyle = wash; ctx.fillRect(0, 0, PW_, PH_);

        // Starfield, sized to this canvas.
        let seed = 20261128;
        const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff;
        for (let i = 0; i < 240; i++) {
            const x = rnd() * PW_, y = rnd() * PH_, r = rnd() * 1.4 + 0.3;
            ctx.fillStyle = `rgba(255,255,255,${(rnd() * 0.22 + 0.04).toFixed(3)})`;
            ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill();
        }

        ctx.strokeStyle = 'rgba(255,209,102,0.30)'; ctx.lineWidth = 2;
        roundRect(ctx, 24, 24, PW_ - 48, PH_ - 48, 20); ctx.stroke();

        const logo = await loadImage('/endurance/assets/gtec-logo.png');
        if (logo) {
            const lw = 210, lh = lw * (logo.height / logo.width);
            ctx.globalAlpha = 0.95;
            ctx.drawImage(logo, (PW_ - lw) / 2, 70, lw, lh);
            ctx.globalAlpha = 1;
        }

        ctx.textAlign = 'center';
        setLS('6px');
        ctx.fillStyle = GOLD;
        ctx.font = `800 19px ${ORBIT.stack}`;
        ctx.fillText((season.name || 'Season').toUpperCase(), PW_ / 2, 178);
        setLS('0px');

        ctx.fillStyle = '#ffffff';
        const tSize = fitText(ctx, 'FINAL STANDINGS', PW_ - 220, 96, ANTON, 54);
        ctx.font = `400 ${tSize}px ${ANTON.stack}`;
        ctx.fillText('FINAL STANDINGS', PW_ / 2, 268);
        ctx.textAlign = 'left';

        /* ---------- drivers ---------- */
        sectionLabel(ctx, 'DRIVERS', 330);

        // Second and third sit lower than the winner, the way a podium does.
        const cols = [
            { cx: PW_ / 2,       top: 366, d: drivers[0] },
            { cx: PW_ / 2 - 316, top: 404, d: drivers[1] },
            { cx: PW_ / 2 + 316, top: 404, d: drivers[2] },
        ];
        // Drawn outside in, so the winner's larger ring overlaps nothing.
        for (const c of [cols[1], cols[2], cols[0]]) {
            if (c.d) await drawPodiumColumn(ctx, c.cx, c.top, c.d, cols.indexOf(c));
        }

        /* ---------- teams ---------- */
        sectionLabel(ctx, 'TEAMS', 790);

        let ty = 862;
        (teams || []).slice(0, 3).forEach((t, i) => {
            if (i) {
                ctx.strokeStyle = 'rgba(255,255,255,0.06)'; ctx.lineWidth = 1;
                ctx.beginPath(); ctx.moveTo(170, ty - 72); ctx.lineTo(PW_ - 170, ty - 72); ctx.stroke();
            }
            drawTeamRow(ctx, ty, t, i);
            ty += 122;
        });

        ctx.textAlign = 'center';
        setLS('4px');
        ctx.fillStyle = 'rgba(148,163,184,0.75)';
        ctx.font = `800 18px ${ORBIT.stack}`;
        ctx.fillText(SITE.toUpperCase(), PW_ / 2, PH_ - 62);
        setLS('0px');
        ctx.textAlign = 'left';

        return canvas;
    }

    window.gtecPodiumCard = async function (opts) {
        const btn = opts.buttonEl;
        const was = btn ? btn.textContent : null;
        if (btn) { btn.disabled = true; btn.textContent = 'Preparing…'; }
        try {
            await ensureFonts();
            const canvas = await drawPodium(opts);
            const blob = await canvasToBlob(canvas);
            const slug = (opts.season?.name || 'season').toLowerCase()
                .replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
            const file = new File([blob], `gtec-${slug}-final-standings.png`, { type: 'image/png' });

            if (navigator.canShare && navigator.canShare({ files: [file] })) {
                await navigator.share({ files: [file], title: 'GTEC Final Standings' });
                if (btn) btn.textContent = 'Shared';
            } else {
                const url = URL.createObjectURL(blob);
                const a = document.createElement('a');
                a.href = url; a.download = file.name;
                document.body.appendChild(a); a.click(); a.remove();
                setTimeout(() => URL.revokeObjectURL(url), 1000);
                if (btn) btn.textContent = 'Downloaded';
            }
        } catch (err) {
            if (btn) btn.textContent = 'Could not make the card';
            throw err;
        } finally {
            if (btn) setTimeout(() => { btn.disabled = false; btn.textContent = was; }, 2200);
        }
    };
})();
