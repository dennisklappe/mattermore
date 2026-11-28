// Calls in a real headless browser, run by scripts/e2e.sh.
//
//   MM_EXPECT=connect (default): three people join one call, and the call
//   widget must show three participants. Exits non-zero otherwise.
//   MM_EXPECT=refuse: nobody can start a call (no LiveKit is configured), so the
//   call widget must never appear. Exits non-zero if a call did start.
import {chromium} from 'playwright';

const URL = process.env.MM_URL || 'http://localhost:8065';
const PW = process.env.MM_PASSWORD;
const TEAM = 'e2e';
const EXPECT = process.env.MM_EXPECT || 'connect';
const browser = await chromium.launch({
    args: ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream'],
});

async function user(name) {
    const ctx = await browser.newContext({
        viewport: {width: 1400, height: 900},
        permissions: ['microphone', 'camera'],
    });
    await ctx.addInitScript(() => {
        try {
            localStorage.setItem('__landingPageSeen__', 'true');
            localStorage.setItem('BypassLandingPage', 'true');
        } catch (e) { /* storage unavailable */ }
    });
    const p = await ctx.newPage();
    p.on('pageerror', (e) => console.log(name, 'pageerror', e.message.slice(0, 150)));
    await p.goto(URL + '/login');
    await p.click('text=View in Browser').catch(() => {});
    await p.fill('#input_loginId', name);
    await p.fill('#input_password-input', PW);
    await p.click('#saveSetting');
    await p.waitForURL((u) => !u.pathname.startsWith('/login'), {timeout: 30000});
    await p.goto(`${URL}/${TEAM}/channels/town`);
    await p.locator('#channelHeaderTitle, .channel-header__title').first().waitFor({timeout: 30000});
    // The onboarding card (admins only) sits on top of the page until dismissed.
    await p.getByText(/No thanks/).click({timeout: 8000}).catch(() => {});
    return p;
}

// The header button reads "Start call" or "Join call" depending on the channel.
const headerButton = (p, label) => p.getByRole('button', {name: label}).or(p.getByText(label, {exact: true})).first();

let failed = false;
try {
    const [a, b, c] = await Promise.all([user('e2eadmin'), user('e2e-a'), user('e2e-b')]);
    await headerButton(a, /^Start call$/).click({timeout: 30000});

    if (EXPECT === 'refuse') {
        await a.waitForTimeout(15000);
        const widget = await a.locator('#calls-widget').count();
        console.log('call widget present:', widget);
        if (widget > 0) {
            console.log('a call started although LiveKit is not configured');
            failed = true;
        }
    } else {
        await a.locator('#calls-widget').waitFor({timeout: 30000});
        for (const [n, p] of [['e2e-a', b], ['e2e-b', c]]) {
            await headerButton(p, /^Join call$/).click({timeout: 30000})
                .catch((e) => { console.log(n, 'could not join:', e.message.slice(0, 120)); failed = true; });
            await p.locator('#calls-widget').waitFor({timeout: 30000})
                .catch(() => { console.log(n, 'has no call widget'); failed = true; });
        }
        // The widget's participants button carries the head count.
        const count = a.locator('#calls-widget-participants-button');
        let seen = '';
        for (let i = 0; i < 30; i++) {
            seen = (await count.innerText().catch(() => '')).trim();
            if (seen === '3') break;
            await a.waitForTimeout(1000);
        }
        console.log('participants shown in the call widget:', JSON.stringify(seen));
        if (seen !== '3') failed = true;
    }
    if (failed) await a.screenshot({path: `call-failed-${EXPECT}.png`}).catch(() => {});
} catch (e) {
    console.log('call check crashed:', e.message.split('\n')[0]);
    failed = true;
} finally {
    await browser.close();
}
process.exit(failed ? 1 : 0);
