import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { test } from 'node:test';
import { build } from 'esbuild';
import ExcelJS from 'exceljs';

const compiled = await build({
    entryPoints: ['resources/js/Pages/Commerce/pricingExcel.ts'],
    bundle: true, packages: 'external', platform: 'node', format: 'cjs', write: false,
});
const module = { exports: {} };
new Function('require', 'module', 'exports', compiled.outputFiles[0].text)(
    createRequire(import.meta.url), module, module.exports,
);
const { readPricingExcel } = module.exports;
const headers = ['کد کالا', 'قیمت فروش', 'قیمت مصرف‌کننده'];

async function fileFor(rows, name = 'prices.xlsx', heading = headers) {
    const workbook = new ExcelJS.Workbook();
    const sheet = workbook.addWorksheet('قیمت پایه');
    sheet.addRow(heading);
    sheet.getColumn(1).numFmt = '@';
    sheet.addRows(rows);
    return new File([await workbook.xlsx.writeBuffer()], name);
}

test('reads 100, 500 and 1000 XLSX rows, preserving codes and amounts exactly', async () => {
    for (const count of [100, 500, 1000]) {
        const input = Array.from({ length: count }, (_, index) => [
            String(index + 1).padStart(6, '0'), index === 0 ? '۹٬۹۹۹٬۹۹۹٬۹۹۹٬۹۹۹٬۹۹۹٬۹۹۹' : '۲۵۰٬۰۰۰', '320,000',
        ]);
        const book = await fileFor(input);
        const start = performance.now();
        const result = await readPricingExcel(book);
        console.log(`P269 XLSX ${count} rows: parse ${(performance.now() - start).toFixed(0)} ms`);
        assert.equal(result.rows.length, count);
        assert.deepEqual(result.issues, []);
        assert.deepEqual(result.rows[0], { row: 2, code: '000001', sale: '9999999999999999999', consumer: '320000' });
        assert.equal(result.rows.at(-1).sale, '250000');
    }
});

test('rejects numeric codes, formulas, decimal and oversized numeric prices, preserving row locations', async () => {
    const actual = await readPricingExcel(await fileFor([
        [1, 200, 300],
        [],
        ['0002', { formula: '1+2', result: 3 }],
        ['0003', '٢٬٥٠٠', null],
        ['0004', '2.25', 500],
        ['0005', 1000000000000000, 500],
        ['0006', '1,00', 500],
        ['0007', '300', '500', 'extra'],
    ]));
    assert.deepEqual(actual.issues.map(issue => issue.row), [2, 4, 6, 7, 8, 9]);
    assert.deepEqual(actual.rows.find(row => row.code === '0003'), { row: 5, code: '0003', sale: '2500', consumer: null });
    assert.match(actual.issues[0].reason, /Text/);
    assert.match(actual.issues[1].reason, /فرمول/);
});

test('rejects an incorrect header, a legacy extension and excessive row counts', async () => {
    await assert.rejects(readPricingExcel(await fileFor([['1', 5]], 'prices.xlsx', ['کد', 'فروش', 'مصرف'])), /ستون/);
    await assert.rejects(readPricingExcel(await fileFor([['1', 5]], 'prices.xls')), /XLSX/);
    await assert.rejects(readPricingExcel(await fileFor(Array.from({ length: 1001 }, () => ['1', 5]))), /۱۰۰۰/);
});
