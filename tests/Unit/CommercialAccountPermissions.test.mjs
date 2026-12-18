import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { build } from 'esbuild';

const result = await build({
    absWorkingDir: fileURLToPath(new URL('../../', import.meta.url)),
    entryPoints: ['resources/js/Pages/Crm/Parties/CommercialOperatorAccess.tsx'],
    bundle: true, write: false, platform: 'node', format: 'cjs', jsx: 'automatic', packages: 'external',
});
const compiled = { exports: {} };
new Function('require', 'module', 'exports', result.outputFiles[0].text)(
    createRequire(new URL('../../package.json', import.meta.url)), compiled, compiled.exports,
);
const { commercialAccountActions, noCommercialAccountPermissions } = compiled.exports;
const only = (...keys) => ({ ...noCommercialAccountPermissions, ...Object.fromEntries(keys.map(key => [key, true])) });

test('account management buttons reflect each independent permission', () => {
    assert.deepEqual(commercialAccountActions(only('view'), true, true), {
        canCreate: false, canToggle: false, canEditSettings: false, canSave: false, canReset: false, canView: true,
    });
    assert.equal(commercialAccountActions(only('create'), false, false).canSave, true);
    assert.equal(commercialAccountActions(only('create'), false, true).canToggle, false);
    assert.equal(commercialAccountActions(only('create'), true, true).canSave, false);
    assert.equal(commercialAccountActions(only('edit'), true, false).canEditSettings, true);
    assert.equal(commercialAccountActions(only('edit'), true, true).canToggle, false);
    assert.equal(commercialAccountActions(only('toggle'), true, false).canToggle, true);
    assert.equal(commercialAccountActions(only('toggle'), true, true).canEditSettings, false);
    assert.equal(commercialAccountActions(only('reset'), true, true).canReset, true);
    assert.equal(commercialAccountActions(only('reset'), true, true).canSave, false);
    assert.equal(commercialAccountActions(noCommercialAccountPermissions, true, true).canSave, false);
});

test('creating an active account with create and toggle permits initial setup only', () => {
    const permissions = only('create', 'toggle');
    assert.equal(commercialAccountActions(permissions, false, true).canCreate, true);
    assert.equal(commercialAccountActions(permissions, false, true).canEditSettings, true);
    assert.equal(commercialAccountActions(permissions, false, false).canEditSettings, false);
    assert.equal(commercialAccountActions(permissions, true, true).canEditSettings, false);
});
