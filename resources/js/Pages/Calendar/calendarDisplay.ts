import { DateObject } from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import {
    addDays, buildMonthGrid, jalaliDayNumber, jalaliFullDayTitle, jalaliMonthBounds,
    jalaliMonthTitle, jalaliParts, startOfJalaliWeek, toApiDate,
    type JalaliCell,
} from '../../Utils/jalaliCalendar';
import { gregorianToJalaliDisplay, toEnglishDigits } from '../../Utils/jalali';

export type CalendarDisplay = 'jalali' | 'gregorian' | 'both';
export type DateCalendar = Exclude<CalendarDisplay, 'both'>;
export type CalendarCell = Omit<JalaliCell, 'jalaliDay'>;

const gregorianMonth = new Intl.DateTimeFormat('fa-IR-u-ca-gregory-nu-latn', { year: 'numeric', month: 'long' });
const gregorianDay = new Intl.DateTimeFormat('fa-IR-u-ca-gregory-nu-latn', { dateStyle: 'full' });

export const CALENDAR_DISPLAY_OPTIONS = [
    { value: 'jalali', label: 'شمسی' },
    { value: 'gregorian', label: 'میلادی' },
    { value: 'both', label: 'هر دو' },
] satisfies { value: CalendarDisplay; label: string }[];

const displayKey = (userId: number) => `raga360.calendar.display.${userId}`;

export function loadCalendarDisplay(userId: number): CalendarDisplay {
    try {
        const value = localStorage.getItem(displayKey(userId));
        if (value === 'gregorian' || value === 'both') return value;
    } catch {
        // The default also applies when browser storage is unavailable.
    }
    return 'jalali';
}

export function saveCalendarDisplay(userId: number, value: CalendarDisplay): void {
    try {
        localStorage.setItem(displayKey(userId), value);
    } catch {
        // The current selection still applies until the next visit.
    }
}

export function calendarMonthBounds(date: Date, display: CalendarDisplay): { from: Date; to: Date } {
    if (display !== 'gregorian') return jalaliMonthBounds(date);
    const from = new Date(date.getFullYear(), date.getMonth(), 1);
    return { from, to: new Date(date.getFullYear(), date.getMonth() + 1, 0) };
}

export function moveCalendarMonth(date: Date, delta: number, display: CalendarDisplay): Date {
    if (display === 'gregorian') {
        const first = new Date(date.getFullYear(), date.getMonth() + delta, 1);
        const { to } = calendarMonthBounds(first, display);
        first.setDate(Math.min(date.getDate(), to.getDate()));
        return first;
    }
    const { year, month, day } = jalaliParts(date);
    const first = new DateObject({ calendar: persian, year, month, day: 1 }).add(delta, 'month');
    first.day = Math.min(day, first.month.length);
    return first.toDate();
}

export function calendarMonthCells(date: Date, display: CalendarDisplay, today = new Date()): CalendarCell[] {
    if (display !== 'gregorian') return buildMonthGrid(date, today);
    const { from, to } = calendarMonthBounds(date, display);
    const first = startOfJalaliWeek(from); // Keep the configured Iranian workweek in all modes.
    const todayKey = toApiDate(today);
    return Array.from({ length: 42 }, (_, index) => {
        const day = addDays(first, index);
        return { date: day, isCurrentMonth: day >= from && day <= to, isToday: toApiDate(day) === todayKey };
    });
}

export const calendarYear = (date: Date, display: CalendarDisplay) =>
    display === 'gregorian' ? date.getFullYear() : jalaliParts(date).year;

export const calendarDayNumber = (date: Date, display: CalendarDisplay) =>
    display === 'gregorian' ? date.getDate() : jalaliDayNumber(date);

export const calendarDayTitle = (date: Date, display: CalendarDisplay) =>
    display === 'gregorian' ? toEnglishDigits(gregorianDay.format(date)) : jalaliFullDayTitle(date);

export const calendarMonthTitle = (date: Date, display: CalendarDisplay) =>
    display === 'gregorian' ? toEnglishDigits(gregorianMonth.format(date)) : jalaliMonthTitle(date);

export function gregorianTitleForJalaliMonth(date: Date): string {
    const { from, to } = jalaliMonthBounds(date);
    return toEnglishDigits(gregorianMonth.formatRange(from, to));
}

export const calendarNumericDate = (date: Date, display: CalendarDisplay) =>
    display === 'gregorian' ? toApiDate(date).replaceAll('-', '/') : gregorianToJalaliDisplay(date);
