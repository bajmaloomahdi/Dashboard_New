import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { Alert, Button, Card, Pagination, Space, Spin, Tag, message } from 'antd';
import { router } from '@inertiajs/react';
import AgendaFilters from '../Calendar/AgendaFilters';
import { matchesSearch } from '../Calendar/calendarUtils';
import { commentOccurrenceKey, useCommentMatches } from '../Calendar/occurrenceCommentSearch';
import AgendaView from '../Calendar/AgendaView';
import EventDetailsModal from '../Calendar/EventDetailsModal';
import type { CalendarEvent, CalendarPermission } from '../../Types';
import { STYLES } from '../../theme';
import PartyTabActions from '../../Components/Crm/PartyTabActions';
import ProjectInteractionsList, { type ProjectInteraction } from './ProjectInteractionsList';
import { normalizeForSearch } from '../../Utils/persianSearch';
import { formatCrmPersonName } from '../../Utils/crmPersonName';
import { GridThemeButton } from '../../Components/GridTheme';

/** بازهٔ تبِ «رویدادها»: شش ماهِ گذشته تا یک سالِ آینده (همان بازهٔ جست‌وجویِ تقویم) */
const PAST_DAYS = 183;
const FUTURE_DAYS = 365;
const PAGE_SIZE = 20;

const pad = (n: number) => String(n).padStart(2, '0');
const apiDate = (d: Date) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;

/**
 * پچِ ۱۳۸ — تبِ «رویدادها»ی پروژه به‌صورتِ دستورکار: رویدادهایی که به این پروژه وصل شده‌اند (از فرمِ رویداد یا
 * رویدادِ خودکارِ مهلتِ وظیفه). کلیک → همان پنجرهٔ جزئیاتِ تقویم؛ «ویرایش» به صفحهٔ تقویم می‌برد.
 */
export default function ProjectEventsTab({ projectId, endpoint, currentUserId = 0, permissions = [], onCount, interactionAction, interactionRevision = 0 }: {
    projectId?: number; endpoint?: string; currentUserId?: number; permissions?: CalendarPermission[];
    onCount: (count: number) => void; interactionAction?: ReactNode; interactionRevision?: number;
}) {
    const projectMode = projectId !== undefined;
    const eventsUrl = endpoint ?? `/projects/${projectId}/events`;
    const [summary, setSummary] = useState<{
        events: CalendarEvent[]; commentCounts?: Record<string, number> | null; permissions?: CalendarPermission[]; currentUserId?: number;
        interactions?: ProjectInteraction[] | null; canManageInteractions?: boolean; canDeleteInteractions?: boolean;
    } | null>(null);
    const [loadError, setLoadError] = useState<string | null>(null);
    const [agendaFrom, setAgendaFrom] = useState<string | null>(null);
    const [agendaQuery, setAgendaQuery] = useState('');
    const [agendaStatuses, setAgendaStatuses] = useState(['CONFIRMED', 'DONE', 'CANCELLED']);
    const [eventPage, setEventPage] = useState(1);
    const [interactionPage, setInteractionPage] = useState(1);
    const request = useRef<AbortController | null>(null);
    const [loading, setLoading] = useState(true);
    const [details, setDetails] = useState<{ id: number; start: string; end: string } | null>(null);
    const [msgApi, msgHolder] = message.useMessage();

    const range = useMemo(() => {
        const today = new Date();
        today.setHours(0, 0, 0, 0);
        return { from: new Date(today.getTime() - PAST_DAYS * 86400000), to: new Date(today.getTime() + FUTURE_DAYS * 86400000) };
    }, []);

    const load = useCallback(async () => {
        request.current?.abort();
        const controller = new AbortController();
        request.current = controller;
        setLoading(true);
        setLoadError(null);
        try {
            const query = new URLSearchParams({ from: apiDate(range.from), to: apiDate(range.to) });
            if (projectMode) query.set('includeInteractions', '1');
            const res = await fetch(`${eventsUrl}?${query}`, {
                headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' },
                credentials: 'same-origin',
                signal: controller.signal,
            });
            if (controller.signal.aborted) return;
            if (res.status === 403) {
                setLoadError('مجوز مشاهدهٔ رویدادها را ندارید.');
                return;
            }
            if (!res.ok) throw new Error('Events unavailable');
            const result = await res.json();
            if (!controller.signal.aborted) setSummary(result);
        } catch {
            if (!controller.signal.aborted) setLoadError(projectMode ? 'دریافت رویدادها و تعاملات انجام نشد.' : 'دریافت رویدادها انجام نشد.');
        } finally {
            if (!controller.signal.aborted) setLoading(false);
        }
    }, [eventsUrl, projectMode, range]);

    useEffect(() => {
        void load();
        return () => request.current?.abort();
    }, [load, interactionRevision]);

    const agendaStart = agendaFrom ? new Date(agendaFrom + 'T00:00:00') : range.from;
    const tokens = normalizeForSearch(agendaQuery).split(' ').filter(Boolean);
    const [commentRevision, setCommentRevision] = useState(0);
    const commentMatches = useCommentMatches(agendaQuery, summary?.events ?? null, undefined, commentRevision);
    const visibleEvents = (summary?.events ?? []).filter((event) =>
        (!agendaFrom || event.EndDateTime.slice(0, 10) >= agendaFrom)
        && agendaStatuses.includes(event.Status === 'TENTATIVE' ? 'CONFIRMED' : event.Status)
        && (projectMode && Number(event.IsBusyOnly) === 1
            ? tokens.every(token => 'مشغول'.includes(token))
            : matchesSearch(event, agendaQuery) || commentMatches.has(commentOccurrenceKey(event))),
    );
    const visibleInteractions = (summary?.interactions ?? []).filter(item => {
        const status = item.Status === 'PLANNED' ? 'CONFIRMED' : item.Status === 'CANCELED' ? 'CANCELLED' : item.Status;
        if ((agendaFrom && item.InteractionDate.slice(0, 10) < agendaFrom) || !agendaStatuses.includes(status)) return false;
        if (!tokens.length) return true;
        const text = normalizeForSearch([item.Subject, item.Description, item.Outcome, item.CreatedByName, item.OwnerName,
            item.PartyName, formatCrmPersonName(item.PersonName, item.PersonTitleName), item.InteractionTypeDisplayName].filter(Boolean).join(' '));
        return tokens.every(token => text.includes(token));
    });
    const resetPages = () => { setEventPage(1); setInteractionPage(1); };
    const eventsPage = Math.min(eventPage, Math.max(1, Math.ceil(visibleEvents.length / PAGE_SIZE)));
    const interactionsPage = Math.min(interactionPage, Math.max(1, Math.ceil(visibleInteractions.length / PAGE_SIZE)));
    const eventCount = summary?.events.length ?? null;
    useEffect(() => {
        if (eventCount !== null) onCount(eventCount);
    }, [eventCount, onCount]);
    const commentCount = summary?.commentCounts ? Object.values(summary.commentCounts).reduce((total, count) => total + count, 0) : null;
    const countLabel = (count: number | null) => count?.toLocaleString('fa-IR') ?? (loading ? 'در حال دریافت' : 'در دسترس نیست');

    return (
        <Card style={STYLES.card} className="project-events">
            {msgHolder}
            {loadError && <Alert showIcon type="warning" message={loadError} />}
            {!loadError && <>
            {!projectMode && <Space wrap style={{ marginBottom: 12 }} aria-live="polite">
                <Tag>رویدادها: {countLabel(eventCount)}</Tag>
                {permissions.includes('CALENDAR_COMMENT_VIEW') && <Tag>نظرات: {countLabel(commentCount)}</Tag>}
            </Space>}
            <AgendaFilters agendaFrom={agendaFrom} setAgendaFrom={value => { setAgendaFrom(value); resetPages(); }}
                agendaQuery={agendaQuery} setAgendaQuery={value => { setAgendaQuery(value); resetPages(); }}
                agendaStatuses={agendaStatuses} setAgendaStatuses={value => { setAgendaStatuses(value); resetPages(); }}
                searchPlaceholder={projectMode ? 'جستجو در رویدادها و تعاملات…' : 'جستجو در موضوع، متن و کاربران مرتبط…'}
                datePlaceholder={projectMode ? 'همهٔ تاریخ‌ها' : undefined}
            />
            <Spin spinning={loading}>
                {projectMode && <PartyTabActions style={{ marginBlock: '12px 8px' }}>
                    <h3 style={{ margin: 0 }}>رویدادها</h3>
                    <Tag aria-live="polite">{countLabel(summary ? visibleEvents.length : null)}</Tag>
                    {permissions.includes('CALENDAR_COMMENT_VIEW') && <Tag>نظرات: {countLabel(commentCount)}</Tag>}
                    {permissions.includes('CALENDAR_VIEW') && permissions.includes('CALENDAR_CREATE') &&
                        <Button type="primary" onClick={() => router.visit(`/calendar?newEventProject=${projectId}`)}>افزودن رویداد</Button>}
                    <GridThemeButton />
                </PartyTabActions>}
                <AgendaView
                    events={projectMode ? visibleEvents.slice((eventsPage - 1) * PAGE_SIZE, eventsPage * PAGE_SIZE) : visibleEvents}
                    from={agendaStart}
                    to={range.to}
                    projectTimeline={projectMode}
                    anchorNow={!projectMode}
                    scrollToAnchor={!projectMode && !agendaFrom}
                    emptyText={eventCount ? 'رویدادی با این فیلترها پیدا نشد.' : 'در این بازه رویداد مرتبطی ثبت نشده است.'}
                    onSelectEvent={(ev) => {
                        if (Number(ev.IsBusyOnly) === 1) {
                            msgApi.info('این رویداد خصوصی است و فقط وضعیتِ «مشغول» قابلِ مشاهده است.');
                            return;
                        }
                        setDetails({ id: Number(ev.EventID), start: ev.OriginalOccurrenceStart ?? ev.StartDateTime, end: ev.EndDateTime });
                    }}
                />
                {projectMode && <>
                    <Pagination current={eventsPage} onChange={setEventPage} pageSize={PAGE_SIZE} total={visibleEvents.length} hideOnSinglePage showSizeChanger={false} />
                    <PartyTabActions style={{ marginBlock: '20px 8px' }}>
                        <h3 style={{ margin: 0 }}>تعاملات</h3>
                        {summary?.interactions !== null && <Tag aria-live="polite">{countLabel(summary ? visibleInteractions.length : null)}</Tag>}
                        {interactionAction}
                    </PartyTabActions>
                    {summary && <ProjectInteractionsList
                        items={visibleInteractions.slice((interactionsPage - 1) * PAGE_SIZE, interactionsPage * PAGE_SIZE)}
                        denied={summary.interactions === null}
                        filtered={Boolean(agendaFrom || tokens.length || agendaStatuses.length !== 3)}
                        canManage={summary.canManageInteractions}
                        canDelete={summary.canDeleteInteractions}
                        onDeleted={(ok, text) => { if (ok) { msgApi.success(text); void load(); } else msgApi.error(text); }}
                    />}
                    <Pagination current={interactionsPage} onChange={setInteractionPage} pageSize={PAGE_SIZE} total={visibleInteractions.length} hideOnSinglePage showSizeChanger={false} />
                </>}
            </Spin>
            </>}
            <EventDetailsModal
                open={!!details}
                eventId={details?.id ?? null}
                occurrence={details ? { start: details.start, end: details.end } : null}
                currentUserId={summary?.currentUserId ?? currentUserId}
                permissions={summary?.permissions ?? permissions}
                reminderOptions={[]}
                onClose={() => {
                    setDetails(null);
                    void load();
                }}
                onEdit={(eventId) => {
                    const params = new URLSearchParams({ editEventId: String(eventId) });
                    if (details) {
                        params.set('occurrenceStart', details.start);
                        params.set('occurrenceEnd', details.end);
                    }
                    router.visit(`/calendar?${params}`);
                }}
                onChanged={() => {
                    setCommentRevision(revision => revision + 1);
                    void load();
                }}
            />
        </Card>
    );
}
