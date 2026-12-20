import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const script = readFileSync(new URL('../../public/visitor-worker.js', import.meta.url), 'utf8');
const origin = 'http://localhost:8080';
const pushScript = readFileSync(new URL('../../public/push-sw.js', import.meta.url), 'utf8');

test('visitor push displays only for the recipient allowed by the current session', async () => {
    const listeners = new Map();
    const shown = [];
    let allowed = true;
    runInNewContext(pushScript, {
        fetch: async path => {
            assert.equal(path, '/visitor/push/receiver?recipient=42');
            return { ok: allowed, json: async () => ({ allowed }) };
        },
        self: { addEventListener: (name, handler) => listeners.set(name, handler), registration: {
            scope: origin + '/visitor/',
            showNotification: async (title, options) => shown.push({ title, options }),
        } },
    });
    const deliver = (recipient) => {
        let pending;
        listeners.get('push')({ data: { json: () => ({ recipient, body: 'Test', url: '/dashboard' }) },
            waitUntil: promise => { pending = promise; } });
        return pending;
    };
    await deliver(42);
    assert.equal(shown[0].title, 'اکو سیستم اقیانوس آبی');
    assert.equal(shown[0].options.data.url, '/visitor/app');
    allowed = false;
    await deliver(42);
    await deliver(undefined);
    assert.equal(shown.length, 1);
});

function worker(fetch) {
    const listeners = new Map();
    runInNewContext(script, {
        URL, Response, fetch,
        importScripts: path => assert.equal(path, '/push-sw.js'),
        self: { location: { origin }, addEventListener: (name, listener) => listeners.set(name, listener) },
    });
    return (path, method = 'GET', mode = 'navigate') => {
        let response;
        listeners.get('fetch')({
            request: { url: new URL(path, origin).href, method, mode },
            respondWith: value => { response = value; },
        });
        return response;
    };
}

test('visitor worker leaves main app, authenticated API requests, and checkout POSTs alone', () => {
    const navigate = worker(() => assert.fail('an unrelated request reached the worker network handler'));
    assert.equal(navigate('/dashboard'), undefined);
    assert.equal(navigate('/visitor/catalog', 'GET', 'cors'), undefined);
    assert.equal(navigate('/visitor/confirm', 'POST'), undefined);
    assert.equal(navigate('https://example.com/visitor/app'), undefined);
});

test('visitor navigation returns the original network response', async () => {
    const network = new Response('fresh page');
    const navigate = worker(() => Promise.resolve(network));
    assert.equal(await navigate('/visitor/app'), network);
});

test('offline navigation returns a non-cacheable fallback without account or order data', async () => {
    const navigate = worker(() => Promise.reject(new TypeError('offline')));
    const response = await navigate('/visitor/app');
    assert.equal(response.status, 503);
    assert.equal(response.headers.get('Cache-Control'), 'no-store');
    assert.match(await response.text(), /اینترنت قطع است/);
});
