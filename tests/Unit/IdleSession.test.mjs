import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { build } from 'esbuild';

const bundle = await build({
    absWorkingDir: fileURLToPath(new URL('../../', import.meta.url)),
    entryPoints: ['resources/js/Utils/idleSession.ts'], bundle: true, write: false,
    platform: 'node', format: 'cjs', packages: 'external',
});

function browser(t, visitor = false) {
    t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: new Date('2026-12-18T12:00:00Z') });
    const listeners = new Map();
    const windowListeners = new Map();
    const requests = [];
    const activityAges = [];
    const redirects = [];
    const token = 'a'.repeat(64);
    const seconds = () => Math.floor(Date.now() / 1000);
    let deadline = seconds() + 3600;
    const add = (map, event, callback) => map.set(event, callback);
    const state = () => ({ token, expiresAt: deadline, serverTime: seconds(), timeoutSeconds: 3600 });
    const original = Object.fromEntries(['window', 'document', 'localStorage'].map(key => [key, globalThis[key]]));
    globalThis.document = {
        visibilityState: 'visible', cookie: 'XSRF-TOKEN=token',
        addEventListener: (event, callback) => add(listeners, event, callback),
        removeEventListener: event => listeners.delete(event),
    };
    globalThis.localStorage = { setItem() {} };
    globalThis.window = {
        location: { href: 'http://localhost:8080/dashboard', origin: 'http://localhost:8080', replace: url => redirects.push(url) },
        setTimeout: (...args) => setTimeout(...args), clearTimeout: id => clearTimeout(id),
        addEventListener: (event, callback) => add(windowListeners, event, callback),
        removeEventListener: event => windowListeners.delete(event),
        fetch: async (url, options = {}) => {
            const method = options.method || 'GET';
            requests.push({ url, method });
            if (!String(url).endsWith('/session/activity')) return new Response('[]');
            if (seconds() >= deadline) return new Response('{}', { status: 401, headers: { 'X-Raga-Session-Expired': 'idle' } });
            if (method === 'POST') {
                const age = JSON.parse(options.body).activityAge;
                activityAges.push(age);
                deadline = Math.max(deadline, seconds() + 3600 - age);
            }
            return new Response(JSON.stringify(state()), { headers: { 'Content-Type': 'application/json' } });
        },
    };
    const compiled = { exports: {} };
    new Function('require', 'module', 'exports', bundle.outputFiles[0].text)(createRequire(new URL('../../package.json', import.meta.url)), compiled, compiled.exports);
    const { observeIdleSession } = compiled.exports;
    observeIdleSession(state(), visitor);
    t.after(() => {
        observeIdleSession(null);
        for (const [key, value] of Object.entries(original)) {
            if (value === undefined) delete globalThis[key]; else globalThis[key] = value;
        }
    });
    return { requests, activityAges, redirects, listeners, windowListeners, token, state, setDeadline: value => { deadline = value; } };
}

const drain = () => new Promise(resolve => setImmediate(resolve));

test('polling and synthetic browser events never send user activity; idle redirects to Raga login', async t => {
    const env = browser(t);
    await window.fetch('/calendar/reminders/due');
    env.listeners.get('pointerdown')({ isTrusted: false });
    t.mock.timers.tick(3599_000);
    assert.equal(env.requests.filter(r => r.method === 'POST').length, 0);
    assert.deepEqual(env.redirects, []);
    t.mock.timers.tick(1000);
    await drain();
    assert.deepEqual(env.redirects, ['/login?reason=idle']);
});

test('trusted activity renews the session and a deadline from another tab delays Visitor logout', async t => {
    const env = browser(t, true);
    t.mock.timers.tick(3540_000);
    env.listeners.get('keydown')({ isTrusted: true });
    await drain();
    assert.deepEqual(env.requests.filter(r => r.method === 'POST'), [{ url: '/visitor/session/activity', method: 'POST' }]);
    const previousDeadline = env.state().expiresAt;
    env.setDeadline(previousDeadline + 30);
    env.windowListeners.get('storage')({ key: 'raga.idle.sync', newValue: JSON.stringify({ token: env.token,
        deadline: Date.now() + 3630_000, expiresAt: previousDeadline + 30 }) });
    t.mock.timers.tick(3600_000);
    await drain();
    assert.deepEqual(env.redirects, []);
    t.mock.timers.tick(30_000);
    await drain();
    assert.deepEqual(env.redirects, ['/visitor/login?reason=idle']);
});


test('a delayed heartbeat reports activity older than fifteen minutes without extending from delivery time', async t => {
    const env = browser(t);
    env.listeners.get('keydown')({ isTrusted: true });
    await drain();
    const firstDeadline = env.state().expiresAt;
    t.mock.timers.tick(1000);
    env.listeners.get('pointerdown')({ isTrusted: true });
    // The browser suspended the scheduled heartbeat, but the original activity time is known.
    t.mock.timers.setTime(Date.now() + 1800_000);
    t.mock.timers.tick(0);
    await drain();
    assert.deepEqual(env.activityAges, [0, 1800]);
    assert.equal(env.state().expiresAt, firstDeadline + 1);
});
