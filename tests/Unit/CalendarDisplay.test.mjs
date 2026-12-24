import assert from 'node:assert/strict';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const { outputFiles } = await build({
    stdin: {
        contents: `
            export * from './resources/js/Pages/Calendar/calendarDisplay.ts';
            export { eventsForDay } from './resources/js/Pages/Calendar/calendarUtils.ts';
            export { parseJalaliString, parseServerDateTime } from './resources/js/Utils/jalali.ts';
            export { toApiDate, toApiDateTime } from './resources/js/Utils/jalaliCalendar.ts';
        `,
        resolveDir: fileURLToPath(new URL('../..', import.meta.url)),
    },
    bundle: true,
    format: 'esm',
    write: false,
});
const display = await import(`data:text/javascript;base64,${Buffer.from(outputFiles[0].contents).toString('base64')}`);
const { parseJalaliString, parseServerDateTime, toApiDate, toApiDateTime, eventsForDay } = display;

test('Jalali leap day and Nowruz map to the same calendar days as the Gregorian labels', () => {
    const leap = parseJalaliString('۱۴۰۳/۱۲/۳۰');
    const nowruz = parseJalaliString('۱۴۰۴/۰۱/۰۱');
    assert.equal(toApiDate(leap), '2025-03-20');
    assert.equal(toApiDate(nowruz), '2025-03-21');
    assert.equal(display.calendarNumericDate(leap, 'both'), '1403/12/30');
    assert.equal(display.calendarNumericDate(leap, 'gregorian'), '2025/03/20');
    assert.equal(display.calendarNumericDate(nowruz, 'jalali'), '1404/01/01');
});

test('month boundaries and navigation clamp leap days and month ends in each calendar', () => {
    const gregorian = parseServerDateTime('2024-01-31');
    assert.equal(toApiDate(display.moveCalendarMonth(gregorian, 1, 'gregorian')), '2024-02-29');
    assert.equal(toApiDate(display.moveCalendarMonth(gregorian, 13, 'gregorian')), '2025-02-28');
    assert.equal(toApiDate(display.moveCalendarMonth(parseServerDateTime('2025-12-31'), 1, 'gregorian')), '2026-01-31');

    const jalali = parseJalaliString('1403/12/30');
    assert.equal(display.calendarNumericDate(display.moveCalendarMonth(jalali, 12, 'both'), 'jalali'), '1404/12/29');
    assert.equal(display.calendarNumericDate(display.moveCalendarMonth(jalali, 1, 'jalali'), 'jalali'), '1404/01/30');

    for (const [mode, days] of [['gregorian', 29], ['jalali', 30], ['both', 30]]) {
        const reference = parseServerDateTime(mode === 'gregorian' ? '2024-02-20' : '2025-03-20');
        const cells = display.calendarMonthCells(reference, mode);
        const current = cells.filter(cell => cell.isCurrentMonth);
        const bounds = display.calendarMonthBounds(reference, mode);
        assert.equal(cells.length, 42);
        assert.equal(cells[0].date.getDay(), 6);
        assert.equal(current.length, days);
        assert.equal(toApiDate(current[0].date), toApiDate(bounds.from));
        assert.equal(toApiDate(current.at(-1).date), toApiDate(bounds.to));
    }
});

test('display changes keep the same timed dates and include a multi-day event in both month grids', () => {
    const starts = '2025-03-20 23:30:00';
    const ends = '2025-03-21 08:15:00';
    const event = { StartDateTime: starts, EndDateTime: ends, OccurrenceKey: 'fixture-1' };
    const start = parseServerDateTime(starts);
    for (const mode of ['jalali', 'gregorian', 'both']) {
        const cells = display.calendarMonthCells(start, mode);
        const visibleDays = cells.filter(cell => eventsForDay([event], cell.date).length).map(cell => toApiDate(cell.date));
        assert.deepEqual(visibleDays, ['2025-03-20', '2025-03-21']);
        assert.equal(toApiDateTime(start), starts);
        assert.equal(toApiDateTime(parseServerDateTime(ends)), ends);
    }
});

test('calendar preference is reloadable and isolated by the signed-in user', () => {
    const entries = new Map();
    const oldStorage = Object.getOwnPropertyDescriptor(globalThis, 'localStorage');
    Object.defineProperty(globalThis, 'localStorage', {
        configurable: true,
        value: { getItem: key => entries.get(key), setItem: (key, value) => entries.set(key, value) },
    });
    try {
        assert.equal(display.loadCalendarDisplay(10), 'jalali');
        display.saveCalendarDisplay(10, 'both');
        display.saveCalendarDisplay(11, 'gregorian');
        assert.equal(display.loadCalendarDisplay(10), 'both');
        assert.equal(display.loadCalendarDisplay(11), 'gregorian');
        assert.equal(display.loadCalendarDisplay(12), 'jalali');
    } finally {
        if (oldStorage) Object.defineProperty(globalThis, 'localStorage', oldStorage);
        else delete globalThis.localStorage;
    }
});
