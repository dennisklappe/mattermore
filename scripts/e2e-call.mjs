// Three people in one call, in a real headless browser. Exits non-zero unless
// the call widget really shows three participants. Run by scripts/e2e.sh.
import {chromium} from 'playwright';

const URL = process.env.MM_URL || 'http://localhost:8065';
const PW = process.env.MM_PASSWORD;
const TEAM = 'e2e';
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
    await p.waitForTimeout(4000);
    await p.goto(`${URL}/${TEAM}/channels/town`);
    await p.waitForTimeout(4000);
    await p.click("text=No thanks, I'll figure it out myself").catch(() => {});
    return p;
}

let failed = false;
try {
    const [a, b, c] = await Promise.all([user('e2eadmin'), user('e2e-a'), user('e2e-b')]);
    await a.click('text=Start call', {timeout: 30000});
    await a.waitForTimeout(6000);
    for (const [n, p] of [['e2e-a', b], ['e2e-b', c]]) {
        await p.locator('text=Join call').first().click({timeout: 30000})
            .catch((e) => { console.log(n, 'could not join:', e.message.slice(0, 120)); failed = true; });
        await p.waitForTimeout(5000);
    }
    await a.waitForTimeout(4000);
    const widget = await a.locator('#calls-widget').innerText().catch(() => '');
    const seen = await a.locator('#calls-widget .calls-widget-profiles > *').count().catch(() => 0);
    console.log('widget text:', JSON.stringify(widget.slice(0, 200)), 'profiles:', seen);
    if (seen < 3) failed = true;
    if (failed) await a.screenshot({path: 'call-failed.png'}).catch(() => {});
} catch (e) {
    console.log('call check crashed:', e.message);
    failed = true;
} finally {
    await browser.close();
}
process.exit(failed ? 1 : 0);
