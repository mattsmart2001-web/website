/* ============================================================
   GTEC theme, for JavaScript.

   Canvas has no idea what a CSS variable is: ctx.fillStyle = 'var(--bg)'
   silently paints nothing. The share cards, trading cards, compare
   cards and the live map all draw to canvas, so they need real colour
   values.

   Rather than keep a second copy of the palette in script, this reads
   the tokens that gtec-theme.css has already set and hands them over.
   The stylesheet stays the only place a colour is written down.

   Load it after gtec-theme.css and before anything that draws:
       <link rel="stylesheet" href="/endurance/assets/gtec-theme.css">
       <script src="/endurance/assets/gtec-theme.js"></script>

   Use it as window.GTEC_THEME.bg, .gold and so on. The fallbacks below
   are the season 1 values and exist only so a page that somehow loads
   this without the stylesheet still draws something rather than
   nothing.
   ============================================================ */
(function () {
    'use strict';

    var css = getComputedStyle(document.documentElement);
    function token(name, fallback) {
        var v = css.getPropertyValue(name);
        v = v ? v.trim() : '';
        return v || fallback;
    }

    window.GTEC_THEME = {
        bg:       token('--bg',        '#050608'),
        bg1:      token('--bg-1',      '#0a0e15'),
        bg2:      token('--bg-2',      '#11161f'),
        bg3:      token('--bg-3',      '#171d27'),
        text:     token('--text',      '#f1f5f9'),
        muted:    token('--muted',     '#94a3b8'),
        border:   token('--border',    'rgba(255,255,255,0.10)'),
        gold:     token('--gold',      '#ffd166'),
        goldDeep: token('--gold-deep', '#c79a3a'),
        green:    token('--green',     '#22c55e'),
        red:      token('--red',       '#ef4444'),
        cyan:     token('--cyan',      '#0ea5e9'),
        silver:   token('--silver',    '#cbd5e1'),
        bronze:   token('--bronze',    '#cd7f32'),
    };

    /* The ground at partial opacity, for shadows and scrims on canvas.
       Takes the same triplet the stylesheet uses, so a season change
       moves both together. */
    var rgb = {
        bg:  token('--bg-rgb',   '5, 6, 8'),
        bg1: token('--bg-1-rgb', '10, 14, 21'),
        bg2: token('--bg-2-rgb', '17, 22, 31'),
    };
    window.GTEC_THEME.alpha = function (which, a) {
        return 'rgba(' + (rgb[which] || rgb.bg) + ', ' + a + ')';
    };
}());
