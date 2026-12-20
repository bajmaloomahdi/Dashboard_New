import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { captureInstallPrompt } from '../../resources/js/Visitor/installPrompt.ts';

function browser({ display = false, iOS = false } = {}) {
    return Object.assign(new EventTarget(), {
        matchMedia: () => ({ matches: display }),
        navigator: { standalone: iOS },
    });
}

function installEvent(prompt) {
    return Object.assign(new Event('beforeinstallprompt', { cancelable: true }), { prompt });
}

test('keeps the browser prompt until the user chooses installation and uses it once', async () => {
    const target = browser();
    const store = captureInstallPrompt(target);
    let promptCalls = 0;
    const event = installEvent(async () => { promptCalls++; });

    assert.equal(store.snapshot(), 'manual');
    target.dispatchEvent(event);
    assert.equal(event.defaultPrevented, true);
    assert.equal(store.snapshot(), 'available');
    assert.equal(promptCalls, 0);

    const attempts = [store.install(), store.install()];
    assert.equal(store.snapshot(), 'prompting');
    await Promise.all(attempts);
    assert.equal(promptCalls, 1);
    assert.equal(store.snapshot(), 'manual');
});

test('recognizes installation and both standalone signals', async () => {
    assert.equal(captureInstallPrompt(browser({ display: true })).snapshot(), 'installed');
    assert.equal(captureInstallPrompt(browser({ iOS: true })).snapshot(), 'installed');
    const target = browser();
    const store = captureInstallPrompt(target);
    target.dispatchEvent(installEvent(async () => target.dispatchEvent(new Event('appinstalled'))));
    await store.install();
    assert.equal(store.snapshot(), 'installed');
});

test('visitor manifest uses a distinct standalone scope and installed icon dimensions', async () => {
    const assets = new URL('../../public/visitor-assets/', import.meta.url);
    const manifest = JSON.parse(await readFile(new URL('manifest.webmanifest', assets), 'utf8'));
    assert.equal(manifest.display, 'standalone');
    assert.equal(manifest.scope, '/visitor/');
    assert.equal(manifest.id, '/visitor/app');
    assert.equal(manifest.name, 'اکو سیستم اقیانوس آبی');
    assert.equal(manifest.short_name, 'اکو سیستم اقیانوس آبی');
    assert.ok(manifest.start_url.startsWith(manifest.scope));
    for (const [file, size] of [['raga-192.png', 192], ['raga-512.png', 512]]) {
        assert.ok(manifest.icons.some(icon => icon.src === '/visitor-assets/' + file && icon.sizes === `${size}x${size}`));
        const image = await readFile(new URL(file, assets));
        assert.equal(image.readUInt32BE(16), size);
        assert.equal(image.readUInt32BE(20), size);
    }
});
