import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Alert, Badge, Button, Card, Col, Drawer, FloatButton, Grid, Input, Popover, Row, Segmented, Select, Space, Spin, Tooltip, message } from 'antd';
import {
    MailOutlined,
    CalendarOutlined,
    CloseOutlined,
    EyeOutlined,
    FilterOutlined,
    LeftOutlined,
    MenuFoldOutlined,
    MenuUnfoldOutlined,
    PlusOutlined,
    RightOutlined,
    SearchOutlined,
} from '@ant-design/icons';
import { usePage } from '@inertiajs/react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import { GridThemeBoundary, GridThemeButton } from '../../Components/GridTheme';
import CalendarGrid from './CalendarGrid';
import AgendaView from './AgendaView';
import CalendarSidebar from './CalendarSidebar';
import EventFormModal from './EventFormModal';
import EventDetailsModal from './EventDetailsModal';
import InvitationsDrawer, { fetchPendingInvitations } from './InvitationsDrawer';
import ShareCalendarModal from './ShareCalendarModal';
import type { CalendarEvent, CalendarPermission, ReminderOption } from '../../Types';
import {
    addDays,
    buildWeekDays,
    toApiDate,
} from '../../Utils/jalaliCalendar';
import CalendarDateLabel from './CalendarDateLabel';
import {
    CALENDAR_DISPLAY_OPTIONS, calendarDayTitle, calendarMonthBounds, calendarMonthCells,
    calendarMonthTitle, calendarYear, gregorianTitleForJalaliMonth, loadCalendarDisplay,
    moveCalendarMonth, saveCalendarDisplay, type CalendarDisplay,
} from './calendarDisplay';
import { toEnglishDigits } from '../../Utils/jalali';
import AgendaFilters from './AgendaFilters';
import { NOTIFY_DURATION_SECONDS, NOTIFY_HOOK_CONFIG } from '../../Utils/notify';
import { STYLES, THEME } from '../../theme';
import {
    EMPTY_FILTERS,
    VIEW_OPTIONS,
    activeFilterCount,
    applyFilters,
    dayKey,
    dragBlockReason,
    jalaliWeekIndex,
    loadView,
    loadWorkWeek,
    parseDT,
    saveView,
    saveWorkWeek,
    matchesSearch,
    startOfDay,
    toServerDateTime,
    type CalendarFilterState,
    type ViewMode,
    type WorkWeekSettings,
    loadSelectedSources,
    saveSelectedSources,
    sharedKey,
    sourceColor,
    unitKey,
    type CalendarSources,
} from './calendarUtils';

interface UserOption {
    UserID: number;
    FullName: string;
}

/** بازهٔ دستورکار نسبت به ماهِ انتخابی (ماه) */
const AGENDA_PAST_MONTHS = 12;
const AGENDA_FUTURE_MONTHS = 12;

/** بازهٔ جست‌وجو: شش ماهِ گذشته تا یک سالِ آینده */
const SEARCH_PAST_DAYS = 180;
const SEARCH_FUTURE_DAYS = 365;
const yearOptions = (firstYear: number) => Array.from({ length: 202 }, (_, index) => {
    const year = firstYear + index;
    return { value: year, label: String(year) };
});
const JALALI_YEAR_OPTIONS = yearOptions(1300).slice(0, 201);
const GREGORIAN_YEAR_OPTIONS = yearOptions(1921);

function computeRange(view: ViewMode, referenceDate: Date, workWeek: WorkWeekSettings, agendaFrom: string | null, display: CalendarDisplay): { from: Date; to: Date } {
    if (view === 'month') {
        const cells = calendarMonthCells(referenceDate, display);
        return { from: cells[0].date, to: cells[cells.length - 1].date };
    }
    if (view === 'agenda') {
        // «از تاریخ»: از همان روز تا یک سال بعد
        if (agendaFrom) {
            const start = startOfDay(new Date(`${agendaFrom}T00:00:00`));
            return { from: start, to: calendarMonthBounds(moveCalendarMonth(start, AGENDA_FUTURE_MONTHS, display), display).to };
        }
        // بدونِ فیلتر: همهٔ رویدادها (حتی گذشته) از ابتدا — یک سالِ قبل تا یک سالِ بعد از ماهِ انتخابی
        return {
            from: calendarMonthBounds(moveCalendarMonth(referenceDate, -AGENDA_PAST_MONTHS, display), display).from,
            to: calendarMonthBounds(moveCalendarMonth(referenceDate, AGENDA_FUTURE_MONTHS, display), display).to,
        };
    }
    if (view === 'workweek') {
        let cells = buildWeekDays(referenceDate);
        if (view === 'workweek') {
            const work = cells.filter((c) => workWeek.days.includes(jalaliWeekIndex(c.date)));
            if (work.length) cells = work;
        }
        return { from: cells[0].date, to: cells[cells.length - 1].date };
    }
    return { from: startOfDay(referenceDate), to: startOfDay(referenceDate) };
}

function xsrf(): string {
    const m = document.cookie.match(/(?:^|;\s*)XSRF-TOKEN=([^;]+)/);
    return m ? decodeURIComponent(m[1]) : '';
}

/** رویدادهایِ یک تقویم؛ access = سطحِ دسترسیِ سرور (OWNER | ADMIN | READ | FREEBUSY) */
async function fetchCalendar(url: string): Promise<{ events: CalendarEvent[]; access: string | null }> {
    const res = await fetch(url, {
        headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' },
        credentials: 'same-origin',
    });
    if (!res.ok) return { events: [], access: null };
    const data = await res.json();
    return { events: data.events || [], access: data.access ?? null };
}

const rangeQuery = (from: Date, to: Date) => `from=${toApiDate(from)}&to=${toApiDate(to)}`;

async function fetchEvents(from: Date, to: Date, userId: number): Promise<CalendarEvent[]> {
    return (await fetchCalendar(`/calendar/events?${rangeQuery(from, to)}&userId=${userId}`)).events;
}

/**
 * جست‌وجو در «توضیحات»ِ رویدادها: موضوع و متن در مرورگر جست‌وجو می‌شوند؛ رویدادهایی که فقط با توضیحاتشان پیدا می‌شوند
 * را سرور برمی‌گرداند (از میانِ همان رویدادهایِ قابلِ دیدن، با دسترسیِ دیدنِ توضیحات).
 */
function useCommentMatches(query: string, candidates: CalendarEvent[] | null, colorNames: Record<string, string>): Set<number> {
    const [hits, setHits] = useState<Set<number>>(() => new Set());
    const q = query.trim();
    const ids = useMemo(
        () => (q && candidates ? Array.from(new Set(candidates.filter((ev) => !matchesSearch(ev, q, colorNames)).map((ev) => Number(ev.EventID)))).slice(0, 3000) : []),
        [q, candidates, colorNames],
    );
    const idsKey = ids.join(',');
    useEffect(() => {
        if (!q || !ids.length) {
            setHits(new Set());
            return;
        }
        let cancelled = false;
        const t = window.setTimeout(async () => {
            try {
                const res = await fetch('/calendar/search-comments', {
                    method: 'POST',
                    headers: { 'X-XSRF-TOKEN': xsrf(), 'X-Requested-With': 'XMLHttpRequest', 'Content-Type': 'application/json', Accept: 'application/json' },
                    credentials: 'same-origin',
                    body: JSON.stringify({ q, ids }),
                });
                const data = res.ok ? await res.json() : { ids: [] };
                if (!cancelled) setHits(new Set((data.ids || []).map(Number)));
            } catch {
                if (!cancelled) setHits(new Set());
            }
        }, 300);
        return () => {
            cancelled = true;
            window.clearTimeout(t);
        };
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [q, idsKey]);
    return hits;
}

async function moveEventApi(eventId: number, start: Date, end: Date): Promise<{ ok: boolean; message: string }> {
    try {
        const res = await fetch(`/calendar/events/${eventId}/move`, {
            method: 'POST',
            headers: {
                'X-XSRF-TOKEN': xsrf(),
                'X-Requested-With': 'XMLHttpRequest',
                'Content-Type': 'application/json',
                Accept: 'application/json',
            },
            credentials: 'same-origin',
            body: JSON.stringify({ StartDateTime: toServerDateTime(start), EndDateTime: toServerDateTime(end) }),
        });
        const data = await res.json().catch(() => ({}));
        const msg = data.message || (data.errors ? Object.values(data.errors).flat().join(' ') : '') || (res.status === 419 ? 'نشست منقضی شده؛ صفحه را تازه کنید.' : 'خطا در ارتباط با سرور');
        return { ok: res.ok && !!data.success, message: msg };
    } catch {
        return { ok: false, message: 'ارتباط با سرور برقرار نشد.' };
    }
}

/** وضعیت‌هایِ انتخاب‌شدهٔ دستورکار (در همین مرورگر) */
const AGENDA_STATUSES_KEY = 'raga360.calendar.agendaStatuses';
/** پنلِ کناریِ تقویم (دسکتاپ) جمع شده است؟ (در همین مرورگر) */
const SIDE_COLLAPSED_KEY = 'raga360.calendar.sideCollapsed';

export default function CalendarIndex() {
    const props = usePage().props as unknown as {
        initialEvents: CalendarEvent[];
        users: UserOption[];
        reminderOptions: ReminderOption[];
        permissions: CalendarPermission[];
        viewingUserId: number;
        viewingUserName: string | null;
        isReadOnly: boolean;
        viewableUsers: UserOption[];
        currentUserId: number;
        viewingAccess?: string;
        canLinkCrm?: boolean;
        newEventProject?: number | null;
        colorPalette?: { customColors?: string[]; colorNames?: Record<string, string> };
    };
    const { initialEvents, users, reminderOptions, permissions, viewableUsers, currentUserId, canLinkCrm = false } = props;
    const [displaySelection, setDisplaySelection] = useState(() => ({ userId: currentUserId, mode: loadCalendarDisplay(currentUserId) }));
    const calendarDisplay = displaySelection.userId === currentUserId ? displaySelection.mode : loadCalendarDisplay(currentUserId);
    const changeCalendarDisplay = (mode: CalendarDisplay) => {
        saveCalendarDisplay(currentUserId, mode);
        setDisplaySelection({ userId: currentUserId, mode });
    };
    const [colorNames, setColorNames] = useState(props.colorPalette?.colorNames ?? {});
    const can = (p: CalendarPermission) => permissions.includes(p);

    const screens = Grid.useBreakpoint();
    const isMobile = screens.lg === false;
    const [msgApi, msgHolder] = message.useMessage(NOTIFY_HOOK_CONFIG);

    const [view, setViewState] = useState<ViewMode>(() =>
        loadView(typeof window !== 'undefined' && window.matchMedia('(max-width: 991px)').matches ? 'agenda' : 'month'),
    );
    const setView = (v: ViewMode) => {
        setViewState(v);
        saveView(v);
    };
    const [referenceDate, setReferenceDate] = useState<Date>(startOfDay(new Date()));
    const [events, setEvents] = useState<CalendarEvent[]>(initialEvents || []);
    const [loading, setLoading] = useState(false);
    const [workWeek, setWorkWeekState] = useState<WorkWeekSettings>(loadWorkWeek);
    const setWorkWeek = (w: WorkWeekSettings) => {
        setWorkWeekState(w);
        saveWorkWeek(w);
    };

    const [viewingUserId, setViewingUserId] = useState<number>(props.viewingUserId || currentUserId);
    const isReadOnly = viewingUserId !== currentUserId;
    const viewingUserName = viewableUsers.find((u) => u.UserID === viewingUserId)?.FullName ?? props.viewingUserName;

    const [filters, setFilters] = useState<CalendarFilterState>(EMPTY_FILTERS);
    const [searchInput, setSearchInput] = useState('');
    const [query, setQuery] = useState('');
    const [searchEvents, setSearchEvents] = useState<CalendarEvent[] | null>(null);
    const [searchLoading, setSearchLoading] = useState(false);
    const [sideOpen, setSideOpen] = useState(false);
    // دسکتاپ: پنلِ کناری مثلِ منو جمع/باز می‌شود تا جدولِ تقویم پهن‌تر شود
    const [sideCollapsed, setSideCollapsedState] = useState<boolean>(() => {
        try {
            return localStorage.getItem(SIDE_COLLAPSED_KEY) === '1';
        } catch {
            return false;
        }
    });
    const setSideCollapsed = (v: boolean) => {
        setSideCollapsedState(v);
        try {
            localStorage.setItem(SIDE_COLLAPSED_KEY, v ? '1' : '0');
        } catch {
            /* بی‌اهمیت */
        }
    };

    const [formOpen, setFormOpen] = useState(false);
    const [editOccurrence, setEditOccurrence] = useState<{ start: string; end: string } | null>(null);
    const [editingEventId, setEditingEventId] = useState<number | null>(null);
    const [defaultSlotDate, setDefaultSlotDate] = useState<Date | null>(null);
    const [detailsOpen, setDetailsOpen] = useState(false);
    const [detailsEventId, setDetailsEventId] = useState<number | null>(null);
    const [detailsOccurrence, setDetailsOccurrence] = useState<{ start: string; end: string } | null>(null);

    // دعوت‌هایِ در انتظار: پنلِ مستقلِ «دعوت‌ها» (لینکِ Push: /calendar?invites=1)
    const [invitesOpen, setInvitesOpen] = useState(() => typeof window !== 'undefined' && new URLSearchParams(window.location.search).get('invites') === '1');
    const [invitesCount, setInvitesCount] = useState(0);
    // Inertia هنگامِ رفتن به همین صفحه (اعلانِ داخلِ برنامه → /calendar?invites=1) کامپوننت را دوباره نمی‌سازد؛ با تغییرِ URL باز شود
    const pageUrl = usePage().url;
    const canEditEvents = can('CALENDAR_EDIT') || can('CALENDAR_EDIT_CONTENT');
    const handleEditFromDetails = useCallback((eventId: number, occurrence: { start: string; end: string } | null = null) => {
        setEditOccurrence(occurrence);
        setDetailsOpen(false);
        setEditingEventId(eventId);
        setDefaultSlotDate(null);
        setFormOpen(true);
    }, []);

    useEffect(() => {
        const url = new URL(pageUrl, window.location.origin);
        const editEventId = url.searchParams.get('editEventId');
        if (!canEditEvents || !editEventId || !/^[1-9]\d*$/.test(editEventId)) return;
        const eventId = Number(editEventId);
        const start = url.searchParams.get('occurrenceStart');
        const end = url.searchParams.get('occurrenceEnd');
        if (Number.isSafeInteger(eventId)) handleEditFromDetails(eventId, start && end ? { start, end } : null);
    }, [pageUrl, canEditEvents, handleEditFromDetails]);

    useEffect(() => {
        if (new URLSearchParams(pageUrl.split('?')[1] || '').get('invites') === '1') setInvitesOpen(true);
    }, [pageUrl]);
    const closeInvites = () => {
        setInvitesOpen(false);
        // پارامتر حذف شود تا با تازه‌سازیِ صفحه پنل دوباره باز نشود (state ِ Inertia حفظ می‌شود)
        try {
            const u = new URL(window.location.href);
            if (u.searchParams.has('invites')) {
                u.searchParams.delete('invites');
                window.history.replaceState(window.history.state, '', u.pathname + u.search + u.hash);
            }
        } catch {
            /* بی‌اهمیت */
        }
    };
    const refreshInvitesCount = useCallback(async () => {
        const list = await fetchPendingInvitations();
        if (list) setInvitesCount(list.length);
    }, []);
    useEffect(() => {
        if (can('CALENDAR_VIEW')) refreshInvitesCount();
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [refreshInvitesCount]);
    // تابعِ پایدار (پنل با هر رندر دوباره بارگذاری نکند)؛ بارگذاریِ رویدادهایِ بازهٔ فعلی از طریقِ ref
    const reloadEventsRef = useRef<() => void>(() => {});
    const handleInvitesChanged = useCallback((remaining: number) => {
        setInvitesCount(remaining);
        reloadEventsRef.current();
    }, []);

    // ---------- تقویم‌هایِ هم‌زمان: اشتراک‌گذاشته‌شده با من + واحدهایِ من ----------
    const [sources, setSources] = useState<CalendarSources | null>(null);
    const [savedSelection, setSavedSelection] = useState<string[] | null>(() => loadSelectedSources(currentUserId));
    const [shareOpen, setShareOpen] = useState(false);
    const [viewingAccess, setViewingAccess] = useState<string | null>(props.viewingAccess ?? null);

    useEffect(() => {
        if (!can('CALENDAR_VIEW')) return;
        fetch('/calendar/sources', { headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' }, credentials: 'same-origin' })
            .then((r) => (r.ok ? r.json() : null))
            .then((d) => {
                if (!d) return;
                setSources({
                    shared: (d.shared || []).map((x: any) => ({ ...x, OwnerUserID: Number(x.OwnerUserID), CalendarShareID: Number(x.CalendarShareID) })),
                    units: (d.units || []).map((x: any) => ({ ...x, UnitID: Number(x.UnitID) })),
                    canShare: !!d.canShare,
                });
            })
            .catch(() => undefined);
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, []);

    const allSourceKeys = useMemo(() => (sources ? [...sources.shared.map((s) => sharedKey(s.OwnerUserID)), ...sources.units.map((u) => unitKey(u.UnitID))] : []), [sources]);
    // انتخابِ ذخیره‌نشده = همه؛ کلیدهایِ منبعی که دیگر وجود ندارد نادیده گرفته می‌شوند
    const selectedSources = useMemo(() => (savedSelection ?? allSourceKeys).filter((k) => allSourceKeys.includes(k)), [savedSelection, allSourceKeys]);
    const sourceColors = useMemo(() => Object.fromEntries(allSourceKeys.map((k, i) => [k, sourceColor(i)])), [allSourceKeys]);
    const toggleSource = (key: string, checked: boolean) => {
        const next = checked ? [...new Set([...selectedSources, key])] : selectedSources.filter((k) => k !== key);
        setSavedSelection(next);
        saveSelectedSources(currentUserId, next);
    };

    // دستورکار: «از تاریخ» و جست‌وجو در موضوع و متن
    const [agendaFrom, setAgendaFrom] = useState<string | null>(null);
    const [yearPickerOpen, setYearPickerOpen] = useState(false);
    const [agendaQuery, setAgendaQuery] = useState('');
    const rangeCalendar = calendarDisplay === 'gregorian' && (view === 'month' || view === 'agenda') ? 'gregorian' : 'jalali';
    const range = useMemo(() => computeRange(view, referenceDate, workWeek, agendaFrom, rangeCalendar), [view, referenceDate, workWeek, agendaFrom, rangeCalendar]);
    const requestSeq = useRef(0);

    /**
     * تقویمِ اصلی + تقویم‌هایِ هم‌زمانِ انتخاب‌شده (فقط وقتی تقویمِ خودم را می‌بینم). رویدادی که در تقویمِ من هم هست
     * تکرار نمی‌شود (نسخهٔ خودم می‌ماند)؛ رنگِ هر تقویمِ هم‌زمان جداست. سطحِ دسترسی و پنهان‌سازی تماماً سمتِ سرور است.
     */
    const loadEvents = useCallback(async () => {
        const seq = ++requestSeq.current;
        setLoading(true);
        try {
            const q = rangeQuery(range.from, range.to);
            const overlays = !isReadOnly && sources
                ? [
                      ...sources.shared
                          .filter((s) => selectedSources.includes(sharedKey(s.OwnerUserID)))
                          .map((s) => ({ key: sharedKey(s.OwnerUserID), label: `تقویمِ ${s.OwnerName}`, url: `/calendar/events?${q}&userId=${s.OwnerUserID}` })),
                      ...sources.units
                          .filter((u) => selectedSources.includes(unitKey(u.UnitID)))
                          .map((u) => ({ key: unitKey(u.UnitID), label: `تقویمِ واحد: ${u.UnitName}`, url: `/calendar/units/${u.UnitID}/events?${q}` })),
                  ]
                : [];
            const [primary, ...extra] = await Promise.all([
                fetchCalendar(`/calendar/events?${q}&userId=${viewingUserId}`),
                ...overlays.map((o) => fetchCalendar(o.url)),
            ]);
            const merged: CalendarEvent[] = [...primary.events];
            // تکراری = همان رویداد در همان زمان (هر وقوعِ رویدادِ تکرارشونده جدا)؛ «مشغول»ها شناسه ندارند و جدا می‌مانند
            const occurrenceId = (e: CalendarEvent) => `${Number(e.EventID)}|${e.StartDateTime}`;
            const seen = new Set(primary.events.filter((e) => !e.IsBusyOnly).map(occurrenceId));
            extra.forEach((res, i) => {
                const o = overlays[i];
                res.events.forEach((ev) => {
                    if (!ev.IsBusyOnly) {
                        if (seen.has(occurrenceId(ev))) return;
                        seen.add(occurrenceId(ev));
                    }
                    merged.push({ ...ev, OccurrenceKey: `${o.key}|${ev.OccurrenceKey}`, SourceKey: o.key, SourceLabel: o.label, Color: sourceColors[o.key] ?? ev.Color });
                });
            });
            if (seq === requestSeq.current) {
                setEvents(merged);
                setViewingAccess(primary.access);
            }
        } catch {
            /* بی‌صدا */
        } finally {
            if (seq === requestSeq.current) setLoading(false);
        }
    }, [range, viewingUserId, isReadOnly, sources, selectedSources, sourceColors]);

    useEffect(() => {
        loadEvents();
    }, [loadEvents]);
    reloadEventsRef.current = loadEvents;

    // جست‌وجو: با تأخیرِ کوتاه؛ رویدادهایِ بازهٔ وسیع یک‌بار بارگذاری و سپس در مرورگر فیلتر می‌شوند
    useEffect(() => {
        const t = window.setTimeout(() => setQuery(searchInput.trim()), 250);
        return () => window.clearTimeout(t);
    }, [searchInput]);

    const searchRange = useMemo(() => {
        const anchor = startOfDay(referenceDate);
        return { from: addDays(anchor, -SEARCH_PAST_DAYS), to: addDays(anchor, SEARCH_FUTURE_DAYS) };
    }, [referenceDate]);

    const loadSearchEvents = useCallback(async () => {
        setSearchLoading(true);
        try {
            setSearchEvents(await fetchEvents(searchRange.from, searchRange.to, viewingUserId));
        } catch {
            setSearchEvents([]);
        } finally {
            setSearchLoading(false);
        }
    }, [searchRange, viewingUserId]);

    useEffect(() => {
        if (query && searchEvents === null) loadSearchEvents();
    }, [query, searchEvents, loadSearchEvents]);

    useEffect(() => {
        setSearchEvents(null); // تغییرِ تقویمِ کاربر → نتایجِ جست‌وجو دوباره بارگذاری شود
    }, [viewingUserId]);

    const searching = query !== '';
    // دستورکار جست‌وجویِ خودش را دارد (کنارِ «از تاریخ»)؛ جست‌وجویِ سراسری با رفتن به دستورکار پاک می‌شود
    useEffect(() => {
        if (view === 'agenda' && searchInput) setSearchInput('');
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [view]);
    const visibleEvents = useMemo(() => applyFilters(events, filters, ''), [events, filters]);

    // وضعیت‌هایِ دستورکار (چک‌باکس بالایِ فهرست) — پیش‌فرض «ثبت شده»؛ انتخاب در همین مرورگر می‌ماند
    const [agendaStatuses, setAgendaStatuses] = useState<string[]>(() => {
        try {
            const saved = JSON.parse(localStorage.getItem(AGENDA_STATUSES_KEY) || 'null');
            if (Array.isArray(saved)) return saved;
        } catch {
            /* پیش‌فرض */
        }
        return ['CONFIRMED'];
    });
    const changeAgendaStatuses = (v: string[]) => {
        setAgendaStatuses(v);
        try {
            localStorage.setItem(AGENDA_STATUSES_KEY, JSON.stringify(v));
        } catch {
            /* بی‌اهمیت */
        }
    };
    // «موقت» (دادهٔ قدیمی) هم‌ردهٔ «ثبت شده»
    const agendaByStatus = useMemo(
        () => visibleEvents.filter((ev) => agendaStatuses.includes(ev.Status === 'TENTATIVE' ? 'CONFIRMED' : ev.Status)),
        [visibleEvents, agendaStatuses],
    );
    // جست‌وجو در موضوع، متن و توضیحاتِ رویداد (توضیحات از سرور)
    const agendaCommentHits = useCommentMatches(view === 'agenda' ? agendaQuery : '', agendaByStatus, colorNames);
    const agendaEvents = useMemo(
        () => agendaByStatus.filter((ev) => matchesSearch(ev, agendaQuery, colorNames) || agendaCommentHits.has(Number(ev.EventID))),
        [agendaByStatus, agendaQuery, agendaCommentHits, colorNames],
    );
    const searchPool = useMemo(() => (searching && searchEvents ? applyFilters(searchEvents, filters, '') : null), [searching, searchEvents, filters]);
    const searchCommentHits = useCommentMatches(searching ? query : '', searchPool, colorNames);
    const searchResults = useMemo(
        () => (searchPool ? searchPool.filter((ev) => matchesSearch(ev, query, colorNames) || searchCommentHits.has(Number(ev.EventID))) : []),
        [searchPool, query, searchCommentHits, colorNames],
    );

    const eventDays = useMemo(() => {
        const set = new Set<string>();
        visibleEvents.forEach((ev) => {
            let d = startOfDay(parseDT(ev.StartDateTime));
            const end = parseDT(ev.EndDateTime);
            for (let i = 0; d <= end && i < 62; i++, d = addDays(d, 1)) set.add(dayKey(d));
        });
        return set;
    }, [visibleEvents]);

    const refreshAll = () => {
        loadEvents();
        if (searchEvents !== null) setSearchEvents(null);
        if (can('CALENDAR_VIEW')) refreshInvitesCount(); // پاسخ از پنجرهٔ جزئیات هم شمارهٔ دعوت‌ها را به‌روز کند
    };

    const goPrev = () => {
        if (view === 'month' || view === 'agenda') setReferenceDate((d) => moveCalendarMonth(d, -1, calendarDisplay));
        else if (view === 'workweek') setReferenceDate((d) => addDays(d, -7));
        else setReferenceDate((d) => addDays(d, -1));
    };
    const goNext = () => {
        if (view === 'month' || view === 'agenda') setReferenceDate((d) => moveCalendarMonth(d, 1, calendarDisplay));
        else if (view === 'workweek') setReferenceDate((d) => addDays(d, 7));
        else setReferenceDate((d) => addDays(d, 1));
    };
    const goToday = () => setReferenceDate(startOfDay(new Date()));

    const canCreate = can('CALENDAR_CREATE') && !isReadOnly;
    const [defaultProjectId, setDefaultProjectId] = useState<number | null>(null);

    useEffect(() => {
        if (!canCreate || !props.newEventProject) return;
        const url = new URL(window.location.href);
        if (!url.searchParams.has('newEventProject')) return;
        url.searchParams.delete('newEventProject');
        window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
        setEditingEventId(null);
        setDefaultSlotDate(new Date());
        setDefaultProjectId(props.newEventProject);
        setFormOpen(true);
    }, [canCreate, props.newEventProject]);

    const handleCreate = () => {
        setEditingEventId(null);
        setDefaultSlotDate(new Date());
        setFormOpen(true);
    };
    const handleSelectSlot = (date: Date) => {
        if (!canCreate) return;
        setEditingEventId(null);
        setDefaultSlotDate(date);
        setFormOpen(true);
    };
    const handleSelectEvent = (event: CalendarEvent) => {
        if (event.IsBusyOnly) {
            msgApi.info('از این تقویم فقط وضعیتِ «مشغول» قابلِ مشاهده است.');
            return;
        }
        setDetailsEventId(event.EventID);
        setDetailsOccurrence({ start: event.OriginalOccurrenceStart ?? event.StartDateTime, end: event.EndDateTime });
        setDetailsOpen(true);
    };
    const handleOpenDay = (date: Date) => {
        setReferenceDate(startOfDay(date));
        setView('day');
    };
    const handleFormClose = (changed: boolean) => {
        setFormOpen(false);
        setEditingEventId(null);
        setDefaultSlotDate(null);
        setDefaultProjectId(null);
        const url = new URL(window.location.href);
        if (url.searchParams.has('editEventId')) {
            url.searchParams.delete('editEventId');
            url.searchParams.delete('occurrenceStart');
            url.searchParams.delete('occurrenceEnd');
            window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
        }
        if (changed) refreshAll();
    };

    const blockReason = useCallback((ev: CalendarEvent) => dragBlockReason(ev, permissions, isReadOnly), [permissions, isReadOnly]);

    /** جابه‌جایی/تغییرِ مدت: نمایشِ فوری، سپس ثبت در سرور؛ خطا = بازگشت؛ موفق = امکانِ «بازگرداندن» */
    const handleMoveEvent = async (ev: CalendarEvent, start: Date, end: Date, isUndo = false) => {
        const original = { start: parseDT(ev.StartDateTime), end: parseDT(ev.EndDateTime) };
        const snapshot = events;
        setEvents((list) =>
            list.map((e) => (e.EventID === ev.EventID ? { ...e, StartDateTime: toServerDateTime(start), EndDateTime: toServerDateTime(end) } : e)),
        );
        const r = await moveEventApi(ev.EventID, start, end);
        if (!r.ok) {
            setEvents(snapshot);
            msgApi.error(r.message);
            return;
        }
        if (isUndo) {
            msgApi.success('زمانِ قبلی برگردانده شد.');
        } else {
            const key = `cal-move-${ev.EventID}-${Date.now()}`;
            msgApi.open({
                key,
                type: 'success',
                duration: NOTIFY_DURATION_SECONDS,
                content: (
                    <span>
                        {r.message}{' '}
                        <a
                            onClick={() => {
                                msgApi.destroy(key);
                                handleMoveEvent({ ...ev, StartDateTime: toServerDateTime(start), EndDateTime: toServerDateTime(end) }, original.start, original.end, true);
                            }}
                        >
                            بازگرداندن
                        </a>
                    </span>
                ),
            });
        }
        refreshAll();
    };

    const monthBased = view === 'month' || view === 'agenda';
    const dateRangeTitle = (display: CalendarDisplay) => view === 'day'
        ? calendarDayTitle(referenceDate, display)
        : `${calendarDayTitle(range.from, display)} — ${calendarDayTitle(range.to, display)}`;
    const rangeTitle = monthBased ? calendarMonthTitle(referenceDate, calendarDisplay) : dateRangeTitle(calendarDisplay);
    const secondaryTitle = calendarDisplay === 'both'
        ? monthBased ? gregorianTitleForJalaliMonth(referenceDate) : dateRangeTitle('gregorian')
        : undefined;
    const referenceYear = calendarYear(referenceDate, calendarDisplay);
    const filterCount = activeFilterCount(filters);

    const sidebar = (
        <CalendarSidebar
            calendarDisplay={calendarDisplay}
            referenceDate={referenceDate}
            onPickDate={(d) => {
                setReferenceDate(startOfDay(d));
                if (isMobile) setSideOpen(false);
            }}
            eventDays={eventDays}
            viewableUsers={viewableUsers}
            canViewOthers={can('CALENDAR_VIEW_OTHERS')}
            viewingUserId={viewingUserId}
            currentUserId={currentUserId}
            onChangeUser={setViewingUserId}
            filters={filters}
            onChangeFilters={setFilters}
            workWeek={workWeek}
            onChangeWorkWeek={setWorkWeek}
            sources={sources}
            selectedSources={selectedSources}
            onToggleSource={toggleSource}
            sourceColors={sourceColors}
            onOpenShare={sources?.canShare && !isReadOnly ? () => setShareOpen(true) : undefined}
        />
    );

    const searchBox = (
        <Input
            allowClear
            value={searchInput}
            onChange={(e) => setSearchInput(e.target.value)}
            prefix={<SearchOutlined style={{ color: THEME.textLight }} />}
            placeholder="جست‌وجو در موضوع، متن و توضیحات"
            style={{ width: isMobile ? '100%' : 230 }}
        />
    );

    return (
        <MainLayout>
            <GridThemeBoundary>
            {msgHolder}
            <PageHeader
                icon={<CalendarOutlined />}
                title="تقویم و یادآوری‌ها"
                subtitle="مدیریت رویدادها، جلسات و یادآوری‌های شخصی و گروهی"
                stats={[{ icon: <CalendarOutlined />, label: searching ? 'نتایجِ جست‌وجو' : 'رویدادهای این بازه', value: `${searching ? searchResults.length : visibleEvents.length} رویداد` }]}
                actions={
                    <Space>
                        <Badge count={invitesCount} size="small" offset={[-4, 4]}>
                            <Button icon={<MailOutlined />} size="large" onClick={() => setInvitesOpen(true)}>
                                دعوت‌ها
                            </Button>
                        </Badge>
                        {canCreate && !isMobile && (
                            <Button type="primary" icon={<PlusOutlined />} size="large" style={STYLES.primaryButton} onClick={handleCreate}>
                                رویداد جدید
                            </Button>
                        )}
                    </Space>
                }
            />

            {isReadOnly && (
                <Alert
                    type="info"
                    showIcon
                    icon={<EyeOutlined />}
                    style={{ marginBottom: 16, borderRadius: 8 }}
                    message={`نمای فقط‌خواندنی: تقویم «${viewingUserName ?? ''}»`}
                    description={
                        viewingAccess === 'FREEBUSY'
                            ? 'این تقویم فقط در سطحِ «آزاد/مشغول» با شما به اشتراک گذاشته شده؛ عنوان و جزئیاتِ رویدادها نمایش داده نمی‌شود.'
                            : 'در این حالت امکان ایجاد، ویرایش، جابه‌جایی یا حذف رویداد وجود ندارد.'
                    }
                />
            )}

            <Row gutter={16} wrap={false}>
                {!isMobile && (
                    <Col flex={sideCollapsed ? '52px' : '264px'} style={{ transition: 'flex-basis 0.2s ease' }}>
                        {sideCollapsed ? (
                            // جمع‌شده: فقط دکمهٔ باز کردن و نشانِ فیلترهایِ فعال
                            <Card style={{ ...STYLES.card, position: 'sticky', top: 16 }} styles={{ body: { padding: 8, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 10 } }}>
                                <Tooltip title="باز کردنِ پنل" placement="left">
                                    <Button type="text" icon={<MenuUnfoldOutlined />} onClick={() => setSideCollapsed(false)} aria-label="باز کردنِ پنل" />
                                </Tooltip>
                                <Tooltip title="فیلترها" placement="left">
                                    <Badge count={filterCount} size="small">
                                        <Button type="text" icon={<FilterOutlined />} onClick={() => setSideCollapsed(false)} aria-label="فیلترها" />
                                    </Badge>
                                </Tooltip>
                            </Card>
                        ) : (
                            <Card style={{ ...STYLES.card, position: 'sticky', top: 16 }} styles={{ body: { padding: 14 } }}>
                                <div style={{ display: 'flex', justifyContent: 'flex-end', marginTop: -6, marginBottom: 2 }}>
                                    <Tooltip title="جمع کردنِ پنل (تقویم پهن‌تر می‌شود)" placement="left">
                                        <Button type="text" size="small" icon={<MenuFoldOutlined />} onClick={() => setSideCollapsed(true)} aria-label="جمع کردنِ پنل" />
                                    </Tooltip>
                                </div>
                                {sidebar}
                            </Card>
                        )}
                    </Col>
                )}
                <Col flex="auto" className="cal-fill-col" style={{ minWidth: 0 }}>
                    <Card className="cal-toolbar-card" style={{ marginBottom: 12, ...STYLES.filterCard }} styles={{ body: { padding: isMobile ? 10 : 14 } }}>
                        <div className="cal-toolbar">
                            <Space wrap size={6} className="cal-toolbar-nav">
                                <Button icon={<RightOutlined />} onClick={goPrev} aria-label="قبلی" />
                                <Button onClick={goToday}>امروز</Button>
                                <Button icon={<LeftOutlined />} onClick={goNext} aria-label="بعدی" />
                                <Popover trigger="click" placement="bottom" open={yearPickerOpen} onOpenChange={setYearPickerOpen}
                                    content={<Select aria-label={calendarDisplay === 'gregorian' ? 'سال میلادی' : 'سال شمسی'} value={referenceYear}
                                        options={calendarDisplay === 'gregorian' ? GREGORIAN_YEAR_OPTIONS : JALALI_YEAR_OPTIONS}
                                        style={{ width: 145 }} showSearch={{ filterOption: (input, option) => Boolean(option?.label.includes(toEnglishDigits(input))) }}
                                        onChange={(year) => {
                                            const target = moveCalendarMonth(referenceDate, (year - referenceYear) * 12, calendarDisplay);
                                            setReferenceDate(startOfDay(target));
                                            setAgendaFrom(null);
                                            setYearPickerOpen(false);
                                        }} />}>
                                    <Button type="text" className="cal-toolbar-title" aria-label={`انتخاب سال · ${toEnglishDigits(rangeTitle)}`}>
                                        <CalendarDateLabel secondary={secondaryTitle}>{toEnglishDigits(rangeTitle)}</CalendarDateLabel>
                                    </Button>
                                </Popover>
                            </Space>
                            <Segmented aria-label="نوع تقویم" value={calendarDisplay} onChange={changeCalendarDisplay} options={CALENDAR_DISPLAY_OPTIONS} />
                            <GridThemeButton />
                            {isMobile ? (
                                <div className="cal-toolbar-mobile">
                                    {view !== 'agenda' && searchBox}
                                    <Badge count={filterCount} size="small">
                                        <Button icon={<FilterOutlined />} onClick={() => setSideOpen(true)} aria-label="فیلترها" />
                                    </Badge>
                                    <Select value={view} onChange={(v) => setView(v)} options={VIEW_OPTIONS} style={{ width: 118 }} />
                                </div>
                            ) : (
                                <Space wrap size={8}>
                                    {view !== 'agenda' && searchBox}
                                    <Segmented value={view} onChange={(v) => setView(v as ViewMode)} options={VIEW_OPTIONS} />
                                </Space>
                            )}
                        </div>
                    </Card>

                    <Card className="cal-main-card" style={STYLES.card} styles={{ body: { padding: isMobile ? 8 : 12 } }}>
                        {searching ? (
                            <Spin spinning={searchLoading}>
                                <div className="cal-search-head">
                                    <span>
                                        نتایجِ جست‌وجو برایِ «{query}» — {toEnglishDigits(String(searchResults.length))} رویداد
                                        <span className="cal-search-hint"> (شش ماهِ گذشته تا یک سالِ آینده{filterCount ? '، با فیلترهایِ فعال' : ''})</span>
                                    </span>
                                    <Button size="small" icon={<CloseOutlined />} onClick={() => setSearchInput('')}>
                                        بستنِ جست‌وجو
                                    </Button>
                                </div>
                                {searchEvents !== null && (
                                    <AgendaView
                                        calendarDisplay={calendarDisplay}
                                        events={searchResults}
                                        from={searchRange.from}
                                        to={searchRange.to}
                                        onSelectEvent={handleSelectEvent}
                                        emptyText="رویدادی با این عبارت پیدا نشد."
                                    />
                                )}
                            </Spin>
                        ) : (
                            <Spin spinning={loading}>
                                {view === 'agenda' ? (
                                    <>
                                    <AgendaFilters calendarDisplay={calendarDisplay} agendaFrom={agendaFrom} setAgendaFrom={setAgendaFrom}
                                        agendaQuery={agendaQuery} setAgendaQuery={setAgendaQuery}
                                        agendaStatuses={agendaStatuses} setAgendaStatuses={changeAgendaStatuses} />
                                    <AgendaView
                                        calendarDisplay={calendarDisplay}
                                        events={agendaEvents}
                                        from={range.from}
                                        anchorNow
                                        scrollToAnchor={!agendaFrom}
                                        emptyText={!agendaStatuses.length ? 'هیچ وضعیتی انتخاب نشده است.' : agendaQuery.trim() ? 'رویدادی با این عبارت پیدا نشد.' : 'در این بازه رویدادی نیست.'}
                                        to={range.to}
                                        onSelectEvent={handleSelectEvent}
                                        onCreate={canCreate ? handleCreate : undefined}
                                    />
                                    </>
                                ) : (
                                    <CalendarGrid
                                        calendarDisplay={calendarDisplay}
                                        view={view}
                                        referenceDate={referenceDate}
                                        events={visibleEvents}
                                        workWeek={workWeek}
                                        isMobile={isMobile}
                                        dragBlockReason={blockReason}
                                        onSelectSlot={handleSelectSlot}
                                        onSelectEvent={handleSelectEvent}
                                        onOpenDay={handleOpenDay}
                                        onMoveEvent={(ev, start, end) => handleMoveEvent(ev, start, end)}
                                    />
                                )}
                            </Spin>
                        )}
                    </Card>
                </Col>
            </Row>

            {isMobile && (
                <Drawer
                    open={sideOpen}
                    onClose={() => setSideOpen(false)}
                    title="تقویم و فیلترها"
                    placement="right"
                    width="86%"
                    styles={{ body: { padding: 14 } }}
                >
                    {sidebar}
                </Drawer>
            )}

            {isMobile && canCreate && (
                <FloatButton type="primary" icon={<PlusOutlined />} onClick={handleCreate} tooltip="رویداد جدید" style={{ insetInlineStart: 20, bottom: 24 }} />
            )}

            <EventFormModal
                key={currentUserId}
                calendarDisplay={calendarDisplay}
                initialCustomColors={props.colorPalette?.customColors ?? []}
                initialColorNames={props.colorPalette?.colorNames ?? {}}
                onPaletteSaved={setColorNames}
                open={formOpen}
                onClose={handleFormClose}
                users={users || []}
                reminderOptions={reminderOptions || []}
                permissions={permissions}
                currentUserId={currentUserId}
                eventId={editingEventId}
                occurrence={editOccurrence}
                defaultDate={defaultSlotDate}
                defaultProjectId={defaultProjectId}
                units={sources?.units ?? []}
                canLinkCrm={canLinkCrm}
            />

            <EventDetailsModal
                calendarDisplay={calendarDisplay}
                open={detailsOpen}
                eventId={detailsEventId}
                occurrence={detailsOccurrence}
                currentUserId={currentUserId}
                permissions={permissions}
                reminderOptions={reminderOptions || []}
                onClose={() => setDetailsOpen(false)}
                onEdit={(id) => handleEditFromDetails(id, detailsOccurrence)}
                onChanged={refreshAll}
                onDeleted={() => {
                    setDetailsOpen(false);
                    refreshAll();
                }}
            />

            <ShareCalendarModal open={shareOpen} onClose={() => setShareOpen(false)} users={users || []} currentUserId={currentUserId} />

            <InvitationsDrawer
                open={invitesOpen}
                onClose={closeInvites}
                onOpenEvent={(eventId) => {
                    setDetailsEventId(eventId);
                    setDetailsOccurrence(null);
                    setDetailsOpen(true);
                }}
                onChanged={handleInvitesChanged}
            />

            <style>{`
                /* کادرِ اصلیِ تقویم تا پایینِ پنلِ کناری (هم‌ردیف)؛ زنجیرهٔ flex تا بدنهٔ ساعت‌ها/ماه/دستورکار */
                .cal-fill-col { display: flex; flex-direction: column; }
                .cal-main-card { flex: 1 1 auto; display: flex; flex-direction: column; }
                .cal-main-card > .ant-card-body,
                .cal-main-card > .ant-card-body > .ant-spin,
                .cal-main-card > .ant-card-body > .ant-spin > .ant-spin-container,
                .cal-main-card > .ant-card-body > .ant-spin-nested-loading,
                .cal-main-card > .ant-card-body > .ant-spin-nested-loading > .ant-spin-container { flex: 1 1 auto; display: flex; flex-direction: column; min-height: 0; }
                .cal-toolbar { display: flex; flex-wrap: wrap; gap: 10px; justify-content: space-between; align-items: center; }
                .cal-toolbar-title { font-weight: 700; font-size: 16px; margin-inline-start: 4px; height: auto; white-space: normal; }
                .cal-toolbar-mobile { display: flex; gap: 8px; width: 100%; align-items: center; }
                .cal-toolbar-mobile .ant-input-affix-wrapper { flex: 1; min-width: 0; }
                .cal-search-head { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; justify-content: space-between; margin-bottom: 10px; font-weight: 600; }
                .cal-search-hint { font-weight: 400; color: ${THEME.textLight}; font-size: 12px; }
                [data-grid-theme='dark'] .cal-toolbar-card { background: #232036 !important; }
                @media (max-width: 991px) {
                    .cal-toolbar-title { font-size: 14px; }
                }
            `}</style>
            </GridThemeBoundary>
        </MainLayout>
    );
}
