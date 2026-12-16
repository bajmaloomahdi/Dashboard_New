import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createBarcodeDetector } from '../../resources/js/Visitor/barcodeDetector.ts';

test('uses the native detector for supported product barcode formats', async () => {
    class Native {
        static async getSupportedFormats() { return ['qr_code', 'ean_13']; }
        constructor({ formats }) { assert.deepEqual(formats, ['ean_13']); }
        async detect() { return [{ rawValue: '4006381333931' }]; }
    }
    globalThis.window = { BarcodeDetector: Native };
    try {
        const read = await createBarcodeDetector();
        assert.equal(await read({}), '4006381333931');
    } finally {
        delete globalThis.window;
    }
});

test('decodes an EAN-13 frame without native BarcodeDetector', async () => {
    // EAN-13 for 4006381333931 with leading and trailing quiet zones.
    const bars = '000000000000' + '101'
        + '0001101' + '0100111' + '0101111' + '0111101' + '0001001' + '0110011'
        + '01010'
        + '1000010' + '1000010' + '1000010' + '1110100' + '1000010' + '1100110'
        + '101' + '000000000000';
    const width = bars.length * 3;
    const height = 60;
    const frame = new Uint8ClampedArray(width * height * 4);
    for (let pixel = 0; pixel < width * height; pixel++) {
        const shade = bars[Math.floor((pixel % width) / 3)] === '1' ? 0 : 255;
        const offset = pixel * 4;
        frame.set([shade, shade, shade, 255], offset);
    }
    const context = { drawImage() {}, getImageData: () => ({ data: frame }) };
    globalThis.window = {};
    globalThis.document = { createElement: () => ({ width: 0, height: 0, getContext: () => context }) };
    try {
        const read = await createBarcodeDetector();
        assert.equal(await read({ videoWidth: 0, videoHeight: 0 }), undefined);
        assert.equal(await read({ videoWidth: width, videoHeight: height }), '4006381333931');
    } finally {
        delete globalThis.window;
        delete globalThis.document;
    }
});
