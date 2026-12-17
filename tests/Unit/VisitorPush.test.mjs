import assert from 'node:assert/strict';
import test from 'node:test';
import { enableVisitorPush, pushSupport, visitorPushStatus } from '../../resources/js/Components/Push/pushClient.ts';
import { dismissNotificationPrompt, wasNotificationPromptDismissed } from '../../resources/js/Visitor/notificationSession.ts';

test('later dismisses only the current authenticated session', () => {
    assert.equal(wasNotificationPromptDismissed('first'), false);
    dismissNotificationPrompt('first');
    assert.equal(wasNotificationPromptDismissed('first'), true);
    assert.equal(wasNotificationPromptDismissed('next-login'), false);
});

test('visitor checks the browser subscription and server ownership without prompting, and reports failed registration', async t => {
    const origin = 'https://example.test';
    const scope = origin + '/visitor/';
    let permission = 'granted';
    let permissionRequests = 0;
    let userAgent = 'Chrome';
    let standalone = false;
    let record = { active: true, registered: true };
    const subscription = {
        endpoint: 'https://fcm.googleapis.com/fcm/send/test',
        expirationTime: null,
        options: { applicationServerKey: new Uint8Array([0]).buffer },
        toJSON() { return { endpoint: this.endpoint, keys: { auth: 'test', p256dh: 'test' } }; },
        async unsubscribe() { return true; },
    };
    let browserSubscription = subscription;
    const registration = { scope, active: {}, pushManager: {
        getSubscription: async () => browserSubscription,
        subscribe: async () => subscription,
    } };
    const notification = {
        get permission() { return permission; },
        async requestPermission() { permissionRequests++; return permission; },
    };
    const browser = {
        get userAgent() { return userAgent; },
        serviceWorker: {
            getRegistration: async () => registration,
            register: async (script, options) => {
                assert.equal(script, '/visitor-worker.js');
                assert.equal(options.scope, '/visitor/');
                return registration;
            },
        },
    };
    t.mock.method(globalThis, 'fetch', async (path, request) => {
        if (path === '/push/config') return Response.json({ configured: true, publicKey: 'AA' });
        assert.equal(JSON.parse(request.body).account, 42);
        if (path === '/visitor/push/subscriptions/list') return Response.json({ current: record });
        assert.equal(path, '/visitor/push/subscriptions');
        return Response.json({ success: false }, { status: 422 });
    });
    const globals = {
        navigator: browser, location: { href: origin + '/visitor/app' }, Notification: notification,
        PushManager: {}, document: { cookie: '' },
        window: { isSecureContext: true, Notification: notification, PushManager: {},
            matchMedia: () => ({ matches: standalone }) },
    };
    for (const [name, value] of Object.entries(globals)) {
        const descriptor = Object.getOwnPropertyDescriptor(globalThis, name);
        Object.defineProperty(globalThis, name, { value, configurable: true });
        t.after(() => descriptor ? Object.defineProperty(globalThis, name, descriptor) : delete globalThis[name]);
    }

    assert.equal(await visitorPushStatus(42), true);
    record = { registered: false, active: false };
    assert.equal(await visitorPushStatus(42), false);
    browserSubscription = null;
    assert.equal(await visitorPushStatus(42), false);
    browserSubscription = subscription;
    permission = 'default';
    assert.equal(await visitorPushStatus(42), false);
    assert.equal(permissionRequests, 0);
    permission = 'denied';
    assert.equal((await enableVisitorPush(42)).code, 'denied');
    permission = 'granted';
    assert.equal((await enableVisitorPush(42)).code, 'server-rejected');
    userAgent = 'Android Chrome';
    assert.equal(pushSupport(), 'supported');
    userAgent = 'iPhone Safari';
    assert.equal(pushSupport(), 'ios-not-installed');
    standalone = true;
    assert.equal(pushSupport(), 'supported');
});
