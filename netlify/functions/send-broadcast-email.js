// ============================================================
// send-broadcast-email
// POST { subject, message, test_email? }
// Auth: Bearer <supabase access token> belonging to an admin.
//
// Emails a free-text message to every driver who has an email on
// record. The portal broadcast (broadcast_message_to_drivers) only
// writes to driver_contact_messages, which is the inbox a driver sees
// next time they sign in. That is the right home for an operational
// notice and the wrong one for anything time-bound: over a holiday,
// most of the grid will not sign in at all.
//
// Everything here is lifted from send-split-announcement-emails: the
// same admin check, the same house email shell, the same Resend batch
// endpoint at 100 messages a call, and the same way of resolving a
// driver's email through their most recent linked application. The
// only real difference is who it goes to and that the body is written
// by a person rather than built from an event.
//
// test_email sends one copy to that address and nothing else, so the
// thing can be read in a real inbox before two hundred people get it.
//
// Env vars required:
//   GTEC_SUPABASE_URL       (falls back to SUPABASE_URL if unset)
//   GTEC_SUPABASE_ANON_KEY  (falls back to SUPABASE_ANON_KEY if unset)
//   RESEND_API_KEY
//   GTEC_FROM_EMAIL
// ============================================================

const fetch = require('node-fetch');

const SITE_URL = 'https://sparkstheory.co.uk';
const RESEND_BATCH_SIZE = 100;

const SUPABASE_URL      = process.env.GTEC_SUPABASE_URL      || process.env.SUPABASE_URL;
const SUPABASE_ANON_KEY = process.env.GTEC_SUPABASE_ANON_KEY || process.env.SUPABASE_ANON_KEY;
const RESEND_API_KEY    = process.env.RESEND_API_KEY;
const FROM_EMAIL        = process.env.GTEC_FROM_EMAIL || 'GTEC <GTEC@sparkstheory.co.uk>';

function esc(s) {
    if (s == null) return '';
    return String(s)
        .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

// Same shell as the split announcement, so a broadcast looks like
// everything else that arrives from GTEC rather than a stray.
function shell(title, bodyHtml) {
    return `<!doctype html><html><body style="margin:0;padding:0;background:#050608;font-family:Helvetica,Arial,sans-serif;color:#f1f5f9">
    <table width="100%" cellpadding="0" cellspacing="0" style="background:#050608"><tr><td align="center" style="padding:40px 16px">
    <table width="560" cellpadding="0" cellspacing="0" style="max-width:560px;background:#0a0e15;border:1px solid rgba(255,255,255,0.08);border-radius:14px">
        <tr><td style="padding:32px 32px 8px">
            <div style="font-family:Impact,'Anton',sans-serif;font-size:14px;letter-spacing:0.32em;text-transform:uppercase;color:#f1f5f9">Gran Turismo <span style="color:#ffd166">Endurance Championship</span></div>
            <div style="font-family:'Courier New',monospace;font-size:11px;letter-spacing:0.35em;text-transform:uppercase;color:#94a3b8;margin-top:6px">${esc(title)}</div>
        </td></tr>
        <tr><td style="padding:24px 32px 32px;font-size:15px;line-height:1.65;color:#cbd5e1">
            ${bodyHtml}
        </td></tr>
        <tr><td style="padding:18px 32px;background:rgba(255,255,255,0.02);border-top:1px solid rgba(255,255,255,0.06);font-size:12px;color:#64748b;text-align:center">
            <a href="${SITE_URL}/endurance/" style="color:#ffd166;text-decoration:none">sparkstheory.co.uk/endurance</a>
        </td></tr>
    </table>
    </td></tr></table></body></html>`;
}

// Plain text as typed, turned into paragraphs. Escaped first, so the
// message is never a route for markup: a blank line starts a new
// paragraph and a single newline is a line break, which is what
// somebody typing into a textarea expects.
function bodyFromMessage(message) {
    return String(message || '')
        .replace(/\r\n/g, '\n')
        .split(/\n{2,}/)
        .map(p => p.trim())
        .filter(Boolean)
        .map(p => `<p style="margin:0 0 16px">${esc(p).replace(/\n/g, '<br>')}</p>`)
        .join('');
}

async function sendBatch(messages) {
    const res = await fetch('https://api.resend.com/emails/batch', {
        method: 'POST',
        headers: {
            Authorization: `Bearer ${RESEND_API_KEY}`,
            'Content-Type': 'application/json',
        },
        body: JSON.stringify(messages),
    });
    const body = await res.json().catch(() => null);
    return { ok: res.ok, status: res.status, body };
}

exports.handler = async (event) => {
    if (event.httpMethod !== 'POST') {
        return { statusCode: 405, body: 'Method not allowed' };
    }
    if (!SUPABASE_URL || !SUPABASE_ANON_KEY) {
        return { statusCode: 500, body: 'Server not configured (Supabase env vars missing).' };
    }
    if (!RESEND_API_KEY) {
        return { statusCode: 500, body: 'Server not configured (RESEND_API_KEY missing).' };
    }

    const auth = event.headers.authorization || event.headers.Authorization || '';
    if (!auth.startsWith('Bearer ')) {
        return { statusCode: 401, body: 'Missing bearer token' };
    }
    const userToken = auth.slice(7);

    let body;
    try { body = JSON.parse(event.body || '{}'); }
    catch { return { statusCode: 400, body: 'Invalid JSON body' }; }

    const { subject, message, test_email } = body;
    if (!message || !String(message).trim()) {
        return { statusCode: 400, body: 'message is required' };
    }

    const sbHeaders = { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${userToken}` };

    // Verify caller is admin
    const meRes = await fetch(`${SUPABASE_URL}/auth/v1/user`, { headers: sbHeaders });
    if (!meRes.ok) return { statusCode: 401, body: 'Invalid token' };
    const me = await meRes.json();

    const roleRes = await fetch(
        `${SUPABASE_URL}/rest/v1/user_roles?select=role&user_id=eq.${me.id}&role=eq.admin`,
        { headers: sbHeaders }
    );
    const roles = await roleRes.json();
    if (!Array.isArray(roles) || roles.length === 0) {
        return { statusCode: 403, body: 'Admin role required' };
    }

    const title   = subject && String(subject).trim() ? String(subject).trim() : 'A message from GTEC';
    const html    = shell(title, bodyFromMessage(message));

    // Test mode: one copy, to the address given, and no driver data is
    // read at all. Read it in a real inbox before the grid does.
    if (test_email) {
        const result = await sendBatch([{ from: FROM_EMAIL, to: test_email, subject: title, html }]);
        return {
            statusCode: result.ok ? 200 : 502,
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
                ok: result.ok, count: result.ok ? 1 : 0, test: true,
                error: result.ok ? undefined : (result.body?.message || `Resend error ${result.status}`),
            }),
        };
    }

    // Every driver on the books. Deliberately not scoped to an event:
    // a broadcast is for the whole grid, including somebody between
    // teams or sitting a round out.
    const driversRes = await fetch(
        `${SUPABASE_URL}/rest/v1/drivers?select=id,display_name`,
        { headers: sbHeaders }
    );
    const drivers = await driversRes.json();
    if (!Array.isArray(drivers) || !drivers.length) {
        return { statusCode: 200, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ok: true, count: 0, skipped: 0 }) };
    }

    // A driver's email lives on their most recent linked application,
    // the same lookup the split announcement uses. Chunked, because a
    // couple of hundred ids in one in.() makes for a long URL.
    const emailByDriver = new Map();
    const ids = drivers.map(d => d.id);
    for (let i = 0; i < ids.length; i += 100) {
        const idList = ids.slice(i, i + 100).join(',');
        const appsRes = await fetch(
            `${SUPABASE_URL}/rest/v1/applications?select=email,linked_driver_id,created_at&linked_driver_id=in.(${idList})&order=created_at.desc`,
            { headers: sbHeaders }
        );
        const apps = await appsRes.json();
        if (Array.isArray(apps)) {
            apps.forEach(a => {
                if (!emailByDriver.has(a.linked_driver_id) && a.email) emailByDriver.set(a.linked_driver_id, a.email);
            });
        }
    }

    // One message per address. A shared address across two driver
    // records would otherwise get the same thing twice.
    const messages = [];
    const seenAddresses = new Set();
    let skipped = 0;
    drivers.forEach(d => {
        const email = emailByDriver.get(d.id);
        if (!email) { skipped++; return; }
        const key = String(email).trim().toLowerCase();
        if (seenAddresses.has(key)) return;
        seenAddresses.add(key);
        messages.push({ from: FROM_EMAIL, to: email, subject: title, html });
    });

    let sent = 0;
    const errors = [];
    for (let i = 0; i < messages.length; i += RESEND_BATCH_SIZE) {
        const chunk = messages.slice(i, i + RESEND_BATCH_SIZE);
        const result = await sendBatch(chunk);
        if (result.ok) sent += chunk.length;
        else errors.push(result.body?.message || `Resend batch error ${result.status}`);
    }

    return {
        statusCode: errors.length && sent === 0 ? 502 : 200,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
            ok: sent > 0 || messages.length === 0,
            count: sent,
            skipped,
            errors: errors.length ? errors : undefined,
        }),
    };
};
