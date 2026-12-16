import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';
import { orderIdsFromHash, ordersFromReceipt, receiptOrdersHash } from '../../resources/js/Visitor/orderNavigation.ts';

const source = fileURLToPath(new URL('../../resources/js/Visitor/orderHistory.ts', import.meta.url));
const compiled = { exports: {} };
const { outputFiles } = await build({ entryPoints: [source], bundle: true, write: false, platform: 'node', format: 'cjs', packages: 'external' });
new Function('require', 'module', 'exports', outputFiles[0].text)(createRequire(import.meta.url), compiled, compiled.exports);
const { filterOrderHistory, orderDateLabel } = compiled.exports;
const orders = [
    { OrderID: '124', BrandName: 'BlueOcean', CustomerName: 'مشتری اول', CreatedAt: '2026-03-19 23:59:59' },
    { OrderID: '123', BrandName: 'BlueOcean', CustomerName: 'مشتری دوم', CreatedAt: '2026-03-20 00:01:00.001' },
    { OrderID: '125', BrandName: 'Other', CustomerName: 'مشتری دوم', CreatedAt: '2026-03-21 23:59:59.9999999' },
    { OrderID: '126', BrandName: 'Other', CustomerName: 'مشتری سوم', CreatedAt: '2026-03-22 00:00:00' },
];

test('filters inclusively by the stored order day across the end of the Persian year', () => {
    assert.deepEqual(filterOrderHistory(orders, '', '2026-03-20', '2026-03-21').map(order => order.OrderID), ['123', '125']);
    assert.deepEqual(filterOrderHistory(orders, '', '2026-03-22', null).map(order => order.OrderID), ['126']);
    assert.notEqual(orderDateLabel(orders[1].CreatedAt), orderDateLabel(orders[2].CreatedAt));
    assert.match(orderDateLabel(orders[2].CreatedAt), /^۱۴۰۵\/۰۱\/۰۱$/);
});

test('accepts Persian order numbers and combines search and a date range', () => {
    assert.deepEqual(filterOrderHistory(orders, ' ۱۲۳ ', null, null).map(order => order.OrderID), ['123']);
    assert.deepEqual(filterOrderHistory(orders, 'blueocean', '2026-03-21', '2026-03-22'), []);
    assert.deepEqual(filterOrderHistory(orders, 'مشتری دوم', '2026-03-21', '2026-03-22').map(order => order.OrderID), ['125']);
});

test('links a multi-brand receipt to exactly its orders in the authorized history', () => {
    const identifier = '9223372036854775807';
    const hash = receiptOrdersHash(['123', identifier, '123', '126x']);
    assert.equal(hash, '#orders?receipt=123,9223372036854775807');
    const ids = orderIdsFromHash(hash);
    assert.deepEqual(ids, ['123', identifier]);
    assert.deepEqual(ordersFromReceipt(orders, ids).map(order => order.OrderID), ['123']);
    assert.deepEqual(orderIdsFromHash('#products?receipt=123'), []);
    assert.deepEqual(orderIdsFromHash('#orders?receipt=123%2Cnot-an-id'), ['123']);
    assert.equal(receiptOrdersHash([]), '#orders');
});
