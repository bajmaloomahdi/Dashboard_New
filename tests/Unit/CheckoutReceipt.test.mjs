import assert from 'node:assert/strict';
import { test } from 'node:test';
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';
const result = await build({ absWorkingDir: fileURLToPath(new URL('../../', import.meta.url)), entryPoints: ['resources/js/Utils/checkoutReceipt.ts'], bundle: true, write: false, format: 'esm' });
const { validCheckoutReceipt } = await import('data:text/javascript;base64,' + Buffer.from(result.outputFiles[0].text).toString('base64'));
const receipt = { OrderID: '9007199254740993', PayableRial: '12345678901234567890', ItemCount: 2 };
test('only a complete nonempty receipt with unique order IDs can clear the cart', () => {
    assert.equal(validCheckoutReceipt([receipt]), true);
    assert.equal(validCheckoutReceipt([receipt, { ...receipt, OrderID: '9007199254740994' }]), true);
    for (const invalid of [undefined, null, [], {}, [receipt, receipt], [{ ...receipt, OrderID: '0' }], [{ ...receipt, PayableRial: '-1' }], [{ ...receipt, ItemCount: 0 }], [{ ...receipt, ItemCount: '' }]]) {
        assert.equal(validCheckoutReceipt(invalid), false);
    }
});
