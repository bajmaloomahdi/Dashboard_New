import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { test } from 'node:test';
import { transform } from 'esbuild';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';

const source = await readFile(new URL('../../resources/js/Visitor/OrderBreakdown.tsx', import.meta.url), 'utf8');
const { code } = await transform(source, { loader: 'tsx', jsx: 'automatic', format: 'cjs', target: 'node22' });
const compiled = { exports: {} };
new Function('require', 'module', 'exports', code)(createRequire(import.meta.url), compiled, compiled.exports);
const { OrderBreakdown, payableForAllBrands } = compiled.exports;
const render = order => renderToStaticMarkup(React.createElement(OrderBreakdown, { order, money: value => `${value} ریال` }));

test('historical segments display stored suppliers and tolerate missing fields', () => {
    const markup = render({ segments: [{ group: { BrandID: 1, BrandName: 'برند اول', SupplierName: 'تأمین‌کننده الف' } },
        { group: { BrandID: 2, SupplierName: 'تأمین‌کننده ب' }, summary: { PayableRial: '100' } }, {}] });
    assert.match(markup, /تأمین‌کننده الف/);
    assert.match(markup, /تأمین‌کننده ب/);
    assert.match(markup, /100 ریال/);
    assert.doesNotMatch(markup, /undefined ریال/);
});

test('displays the SQL Server discount on the correct brand-local line', () => {
    const markup = render({
        complete: true,
        lines: [
            { LineID: 2, ProductID: 11, UnitID: 8, Quantity: 2, UnitPrice: '300', ProductName: 'کالای اول', UnitName: 'بسته' },
            { LineID: 7, ProductID: 12, UnitID: 9, Quantity: 3, UnitPrice: '110', ProductName: 'کالای دوم', UnitName: 'عدد' },
        ],
        financial: [
            { LineID: 2, ProductID: 12, UnitID: 9, Gross: '330', LineDiscount: '35', NetRial: '295' },
            { LineID: 1, ProductID: 11, UnitID: 8, Gross: '600', LineDiscount: '0', NetRial: '600' },
        ],
        summary: { GrossRial: '930', LineDiscountRial: '35', OrderDiscountRial: '25', PayableRial: '870' },
        awards: [{ GiftQuantity: '1', GiftUnit: 'بسته', GiftProductName: 'کالای هدیه' }],
    });
    const [first, second] = [...markup.matchAll(/<li>(.*?)<\/li>/g)].map(result => result[1]);
    assert.match(first, /کالای اول.*600 ریال/);
    assert.doesNotMatch(first, /35 ریال/);
    assert.match(second, /کالای دوم.*330 ریال.*35 ریال.*295 ریال/);
    assert.match(markup, /تخفیف کل سفارش<\/dt><dd>25 ریال/);
    assert.match(markup, /مبلغ نهایی<\/dt><dd>870 ریال/);
    assert.match(markup, /کالای هدیه/);
    assert.doesNotMatch(markup, /<details[^>]*\bopen=/);
});

test('shows missing price and real gifts without inventing a payable amount', () => {
    const markup = render({
        complete: false,
        lines: [{ ProductID: 11, UnitID: 1, Quantity: 5, ProductName: 'کالای بدون قیمت', UnitName: 'عدد' }],
        awards: [{ GiftQuantity: '1', GiftUnit: 'عدد', GiftProductName: 'کالای هدیه' }],
        summary: null,
    });
    assert.match(markup, /قیمت معتبر موجود نیست/);
    assert.match(markup, /کالای هدیه/);
    assert.match(markup, /<details[^>]*\bopen=/);
    assert.doesNotMatch(markup, /مبلغ نهایی/);
});

test('only displays a combined payable when all brands have a complete server result', () => {
    const priced = { complete: true, summary: { PayableRial: '9007199254740993' } };
    const second = { complete: true, summary: { PayableRial: '25' } };
    assert.equal(payableForAllBrands([priced, second]), '9007199254741018');
    assert.equal(payableForAllBrands([priced, { complete: false, summary: null }]), undefined);
    assert.equal(payableForAllBrands([]), undefined);
});
