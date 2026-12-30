import { requestForm as api } from '../../Utils/formRequest';
import { useEffect, useRef, useState } from 'react';
import { askConfirmation } from '../../Components/Confirmation';
import {
    Modal,
    Descriptions,
    Tag,
    Button,
    Space,
    Spin,
    Empty,
    Typography,
    Select,
    Segmented,
    Divider,
    Checkbox,
    Collapse,
} from 'antd';
import {
    EditOutlined,
    ClockCircleOutlined,
    TeamOutlined,
    UserOutlined,
    CrownOutlined,
    RetweetOutlined,
    BellOutlined,
    LockOutlined,
    SyncOutlined,
    PaperClipOutlined,
    UploadOutlined,
} from '@ant-design/icons';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import CalendarDateLabel from './CalendarDateLabel';
import { calendarNumericDate, type CalendarDisplay } from './calendarDisplay';
import type { CalendarEventAttendee, CalendarPermission, ReminderOption } from '../../Types';
import { parseDT, previousResponseText, recurrenceSummary } from './calendarUtils';
import EventAttachmentList, { EventAttachment, saveEventAttachmentDescription, uploadEventAttachments } from './EventAttachments';
import AttachmentQueue, { type AttachmentDraft } from '../../Components/AttachmentQueue';
import { EventDetailTabs, SeriesCommentArchive, type EventComment } from './EventComments';
import type { EventLink } from './EventLinksFields';

const { Text, Paragraph } = Typography;

interface EventDetail {
    EventID: number;
    Title: string;
    Description: string | null;
    StartDateTime: string;
    EndDateTime: string;
    IsAllDay: boolean | number;
    IsPrivate?: boolean | number;
    Color: string;
    Status: 'CONFIRMED' | 'TENTATIVE' | 'CANCELLED' | 'DONE';
    RecurrenceType: 'NONE' | 'DAILY' | 'WEEKLY' | 'MONTHLY' | 'YEARLY';
    RecurrenceInterval: number;
    RecurrenceEndDate: string | null;
    RecurrenceWeekDays?: string | null;
    CreatedByUserID: number;
    OwnerUserID: number;
    CreatorName: string;
    OwnerName: string;
    Date_InsertFirst: string;
    Date_LastUpdate: string | null;
    CanManage: boolean | number;
    MyRelation: 'CREATOR' | 'OWNER' | 'ATTENDEE' | 'UNIT' | 'NONE';
    MyResponseStatus: 'PENDING' | 'ACCEPTED' | 'REJECTED' | 'TENTATIVE' | null;
}

interface EventDetailsModalProps {
    calendarDisplay?: CalendarDisplay;
    open: boolean;
    eventId: number | null;
    /** وقوعی که رویش کلیک شده (برایِ رویدادِ تکرارشونده)؛ جزئیاتِ سرور شروعِ خودِ سری است */
    occurrence?: { start: string; end: string } | null;
    currentUserId: number;
    permissions: CalendarPermission[];
    reminderOptions: ReminderOption[];
    onClose: () => void;
    onEdit: (eventId: number) => void;
    onChanged: () => void;
    /** دیگر استفاده نمی‌شود (حذف از این پنجره برداشته شد) — برایِ سازگاریِ فراخوان */
    onDeleted?: () => void;
}

const STATUS_LABELS: Record<string, { label: string; color: string }> = {
    CONFIRMED: { label: 'ثبت شده', color: 'processing' },
    TENTATIVE: { label: 'موقت', color: 'warning' },
    CANCELLED: { label: 'لغو شده', color: 'default' },
    DONE: { label: 'انجام شده', color: 'success' },
};

/** وضعیت‌هایی که از همین پنجره قابلِ انتخاب‌اند (پچِ ۱۱۶) */
const STATUS_CHOICES = ['CONFIRMED', 'CANCELLED', 'DONE'] as const;

const RECURRENCE_LABELS: Record<string, string> = {
    NONE: 'بدون تکرار',
    DAILY: 'روزانه',
    WEEKLY: 'هفتگی',
    MONTHLY: 'ماهانه',
    YEARLY: 'سالانه',
};

const RESPONSE_LABELS: Record<string, { label: string; color: string }> = {
    PENDING: { label: 'در انتظار پاسخ', color: 'default' },
    ACCEPTED: { label: 'پذیرفته', color: 'success' },
    REJECTED: { label: 'رد شده', color: 'error' },
    TENTATIVE: { label: 'شاید', color: 'warning' },
};

const NO_REMINDER = '__none__';

export default function EventDetailsModal({
    calendarDisplay = 'jalali',
    open,
    eventId,
    occurrence = null,
    currentUserId,
    permissions,
    reminderOptions,
    onClose,
    onEdit,
    onChanged,
}: EventDetailsModalProps) {
    const formatDate = (value: string, mode: CalendarDisplay, withTime: boolean) => {
        const date = parseDT(value);
        const label = calendarNumericDate(date, mode);
        if (!withTime) return label;
        const time = [date.getHours(), date.getMinutes()].map(number => String(number).padStart(2, '0')).join(':');
        return `${label} ${time}`;
    };
    const dateLabel = (start: string, allDay: boolean, end?: string) => {
        const label = (mode: CalendarDisplay) => end && !allDay
            ? `${formatDate(start, mode, true)} تا ${formatDate(end, mode, true)}`
            : formatDate(start, mode, !allDay);
        return <CalendarDateLabel secondary={calendarDisplay === 'both' ? label('gregorian') : undefined}>{label(calendarDisplay)}</CalendarDateLabel>;
    };
    const [loading, setLoading] = useState(false);
    const [changingStatus, setChangingStatus] = useState(false);
    // پچِ ۱۲۷: وضعیتِ همین وقوع (رویدادِ تکرارشونده) و گزینهٔ «اعمال به همهٔ تکرارها»
    const [occurrenceStatus, setOccurrenceStatus] = useState<string | null>(null);
    const [allOccurrences, setAllOccurrences] = useState(false);
    // تبِ فعال (جزئیات / توضیحات) — برایِ دکمه‌هایِ پایینِ پنجره
    const [activeTab, setActiveTab] = useState('details');
    const [event, setEvent] = useState<EventDetail | null>(null);
    const [attendees, setAttendees] = useState<CalendarEventAttendee[]>([]);
    const [attachments, setAttachments] = useState<EventAttachment[]>([]);
    const [activityStart, setActivityStart] = useState<string>();
    const [seriesArchive, setSeriesArchive] = useState<{ comments: EventComment[]; attachments: EventAttachment[] } | null>(null);
    const [canDeleteAttachments, setCanDeleteAttachments] = useState(false);
    const [deletingId, setDeletingId] = useState<number | null>(null);
    const attachmentRequest = useRef<AbortController | null>(null);
    const [links, setLinks] = useState<EventLink[]>([]); // پچِ ۱۳۸
    const [managedByCrm, setManagedByCrm] = useState(false);
    const [myReminder, setMyReminder] = useState<number | string>(NO_REMINDER);
    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({
        open: false,
        type: 'success',
        message: '',
    });
    const notify = (type: NotificationType, message: string) => setNotification({ open: true, type, message });

    const reload = (signal?: AbortSignal) => {
        if (!eventId) return;
        setLoading(true);
        fetch(`/calendar/events/${eventId}${occurrence?.start ? `?occurrence=${encodeURIComponent(occurrence.start.slice(0, 19))}` : ''}`, {
            headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' },
            credentials: 'same-origin',
            signal,
        })
            .then((r) => r.json())
            .then((data) => {
                if (signal?.aborted) return;
                setEvent(data.event || null);
                setCanDeleteAttachments(data.canDeleteEventAttachments === true);
                setManagedByCrm(data.managedByCrm === true);
                setOccurrenceStatus(data.occurrenceStatus ?? null);
                setAttendees(data.attendees || []);
                setAttachments(data.attachments || []);
                setActivityStart(data.activityOriginalStart ?? undefined);
                setSeriesArchive(data.sharedSeriesActivity ?? null);
                setLinks(data.links || []);
                setMyReminder(data.reminderOffsetMinutes ?? NO_REMINDER);
            })
            .catch(() => {
                if (!signal?.aborted) {
                    setEvent(null);
                    setCanDeleteAttachments(false);
                }
            })
            .finally(() => {
                if (!signal?.aborted) setLoading(false);
            });
    };

    useEffect(() => {
        const loadController = new AbortController();
        setCanDeleteAttachments(false);
        setDeletingId(null);
        setEvent(null);
        setActivityStart(undefined);
        setSeriesArchive(null);
        if (open && eventId) reload(loadController.signal);
        setAllOccurrences(false);
        setActiveTab('details');
        return () => {
            loadController.abort();
            attachmentRequest.current?.abort();
            attachmentRequest.current = null;
        };
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [open, eventId, occurrence?.start]);

    // تغییرِ وضعیت همین‌جا با یک کلیک (ثبت شده / لغو شده / انجام شده) — بقیهٔ اطلاعات دست نمی‌خورد
    const handleStatusChange = async (status: string) => {
        if (!eventId || !event || status === shownStatus) return;
        setChangingStatus(true);
        // تکرارشونده: فقط همین وقوع، مگر «همهٔ تکرارها» تیک خورده باشد
        const result = await api(`/calendar/events/${eventId}/status`, 'POST', isRecurringEvent
            ? { Status: status, OccurrenceStart: (occurrence?.start ?? String(event.StartDateTime)).slice(0, 19), AllOccurrences: allOccurrences }
            : { Status: status });
        setChangingStatus(false);
        if (result.success) {
            notify('success', result.message);
            reload();
            onChanged();
        } else {
            notify('error', result.message);
        }
    };

    const handleResponse = async (status: string) => {
        if (!eventId) return;
        const result = await api(`/calendar/events/${eventId}/respond`, 'POST', { ResponseStatus: status });
        if (result.success) {
            notify('success', result.message);
            reload();
            onChanged();
        } else {
            notify('error', result.message);
        }
    };

    const handleReminderChange = async (val: number | string) => {
        if (!eventId) return;
        setMyReminder(val);
        const offset = val === NO_REMINDER ? null : Number(val);
        const result = await api(`/calendar/events/${eventId}/reminder`, 'POST', { ReminderOffsetMinutes: offset });
        if (result.success) {
            notify('success', result.message);
            onChanged();
        } else {
            notify('error', result.message);
            reload();
        }
    };

    const isRecurringEvent = !!event && event.RecurrenceType !== 'NONE';
    // وضعیتِ نمایشی: برایِ رویدادِ تکرارشونده وضعیتِ همین وقوع
    const shownStatus = (isRecurringEvent && occurrenceStatus) || event?.Status || 'CONFIRMED';
    const canManage = event ? Number(event.CanManage) === 1 || event.CanManage === true : false;
    const canEdit = !managedByCrm && canManage && permissions.includes('CALENDAR_EDIT');
    const isAttendee = event?.MyRelation === 'ATTENDEE';
    // عضوِ واحد (UNIT) که شرکت‌کننده نیست یادآوریِ شخصی ندارد
    const relatedToEvent = event && event.MyRelation !== 'NONE' && event.MyRelation !== 'UNIT';

    // ضمائم در تبِ «توضیحات و ضمائم» (با دسترسیِ دیدنِ توضیحات)؛ وگرنه مثلِ قبل در جزئیات
    const canViewComments = permissions.includes('CALENDAR_COMMENT_VIEW');
    // افزودنِ ضمیمه: همان قاعدهٔ سرور (ایجادکننده/مالک + مجوزِ ایجاد یا ویرایش)
    const canAttach = canManage && permissions.includes('CALENDAR_EDIT');
    const canEditAttachmentDescription = canManage && (canAttach || permissions.includes('CALENDAR_CREATE'));
    const [uploading, setUploading] = useState(false);
    const [pendingFiles, setPendingFiles] = useState<AttachmentDraft[]>([]);
    useEffect(() => {
        setPendingFiles([]);
    }, [eventId, open, occurrence?.start]);
    const uploadPending = async () => {
        if (!eventId || !pendingFiles.length) return;
        setUploading(true);
        const res = await uploadEventAttachments(eventId, pendingFiles, activityStart);
        setUploading(false);
        if (res.success) {
            notify('success', res.message || 'فایل ضمیمه شد.');
            setPendingFiles([]);
            reload();
            onChanged();
        } else {
            notify('error', res.message);
        }
    };
    const saveAttachmentNote = async (attachmentId: number, description: string) => {
        if (!eventId) return false;
        const res = await saveEventAttachmentDescription(eventId, attachmentId, description, activityStart);
        if (res.success) {
            if (res.attachments) setAttachments(res.attachments);
            notify('success', res.message || 'توضیحِ ضمیمه ثبت شد.');
            return true;
        }
        notify('error', res.message);
        return false;
    };

    const deleteAttachment = async (attachment: EventAttachment) => {
        if (!eventId || attachmentRequest.current) return;
        const id = Number(attachment.CalendarEventAttachmentID);
        const controller = new AbortController();
        attachmentRequest.current = controller;
        setDeletingId(id);
        const scope = isRecurringEvent ? 'این پیوست فقط از همین نوبت حذف می‌شود.' : '';
        try {
            const confirmed = await askConfirmation({
                title: 'حذف پیوست',
                content: <div dir="rtl">«{attachment.FileName}» حذف شود؟ {scope}</div>,
                okText: 'حذف',
                cancelText: 'انصراف',
                okButtonProps: { danger: true },
            });
            if (!confirmed || controller.signal.aborted) return;

            const url = '/calendar/events/' + eventId + '/attachments/' + id;
            const query = activityStart ? '?occurrence=' + encodeURIComponent(activityStart) : '';
            const result = await api(url + query, 'DELETE', undefined, controller.signal);
            if (controller.signal.aborted) return;
            if (result.success) {
                setAttachments(result.attachments);
                notify('success', result.message);
                onChanged();
            } else {
                const error = result.errors ? Object.values(result.errors).flat()[0] : null;
                notify('error', typeof error === 'string' ? error : result.message);
            }
        } catch {
            if (!controller.signal.aborted) notify('error', 'ارتباط با سرور برقرار نشد.');
        } finally {
            if (attachmentRequest.current === controller) {
                attachmentRequest.current = null;
                setDeletingId(null);
            }
        }
    };
    const deleteAction = canDeleteAttachments && Number(event?.EventID) === Number(eventId) ? deleteAttachment : undefined;

    // پچِ ۱۳۷: موضوع و متن در همان فرمِ «ویرایش» (مجوزِ CALENDAR_EDIT_CONTENT + مدیریتِ همین رویداد)
    const canEditContent = !managedByCrm && canManage && permissions.includes('CALENDAR_EDIT_CONTENT');
    const attachmentsBlock = (
        <div style={{ marginBottom: 12, paddingBottom: 10, borderBottom: '1px solid #F0F0F0' }}>
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, marginBottom: 6 }}>
                <Text strong>
                    <PaperClipOutlined /> ضمائم {attachments.length ? `(${attachments.length})` : ''}
                </Text>
            </div>
            {canAttach && <AttachmentQueue items={pendingFiles} onChange={setPendingFiles} disabled={uploading} maxFiles={10}
                onError={(error) => { if (error) notify('error', error); }} />}
            {pendingFiles.length ? (
                    <div style={{ display: 'flex', gap: 8, marginBlock: 8 }}>
                        <Button size="small" onClick={() => setPendingFiles([])} disabled={uploading}>
                            انصراف
                        </Button>
                        <Button size="small" type="primary" icon={<UploadOutlined />} loading={uploading} onClick={uploadPending}>
                            ثبتِ ضمیمه
                        </Button>
                    </div>
            ) : null}
            {attachments.length ? (
                <EventAttachmentList items={attachments} onSaveDescription={canEditAttachmentDescription ? saveAttachmentNote : undefined}
                    onDelete={deleteAction} deletingId={deletingId} />
            ) : pendingFiles.length ? null : (
                <Text type="secondary" style={{ fontSize: 12 }}>ضمیمه‌ای ثبت نشده است.</Text>
            )}
        </div>
    );

    const footer: React.ReactNode[] = [];
    // حذف از این پنجره برداشته شد؛ ویرایش فقط برایِ تاریخ/ساعت و وضعیت است.
    // تبِ «توضیحات» فرم ثبت خودش را دارد.
    if (activeTab === 'comments') {
        // بدونِ دکمهٔ پایینِ پنجره
    } else if (event && (canEdit || canEditContent)) {
        // یک دکمه: تاریخ/ساعت/رنگ با «ویرایشِ رویداد»، موضوع و متن با «ویرایشِ موضوع و متن» — هر کدام در همان فرم
        footer.push(
            <Button key="edit" type="primary" icon={<EditOutlined />} onClick={() => eventId && onEdit(eventId)}>
                ویرایش
            </Button>,
        );
    } else {
        footer.push(
            <Button key="close" onClick={onClose}>
                بستن
            </Button>,
        );
    }

    return (
        <>
            <Modal open={open} onCancel={onClose} title={event?.Title || 'جزئیات رویداد'} width={580}
                style={{ maxWidth: 'calc(100vw - 24px)' }} footer={footer.length ? footer : null}>
                <Spin spinning={loading}>
                    {!event && !loading ? (
                        <Empty description="رویداد یافت نشد" />
                    ) : event ? (
                        // پچِ ۱۲۹: «توضیحات» (با نویسنده و زمان) در تبِ جدا — فقط با دسترسیِ دیدن/ثبت
                        <EventDetailTabs
                            onTabChange={setActiveTab}
                            eventId={Number(event.EventID)}
                            occurrenceStart={activityStart}
                            canView={canViewComments}
                            canAdd={permissions.includes('CALENDAR_COMMENT_ADD')}
                            canEditComments={permissions.includes('CALENDAR_COMMENT_EDIT')}
                            attachments={attachmentsBlock}
                            attachmentCount={attachments.length}
                            onCommentsChanged={onChanged}
                        >
                        <div>
                            <Space wrap style={{ marginBottom: 12 }}>
                                <Tag color={event.Color} style={{ borderRadius: 6 }}>
                                    <span style={{ color: '#fff' }}>●</span>
                                </Tag>
                                {canEdit ? (
                                    // کلیک رویِ وضعیت → همان‌جا تغییر می‌کند
                                    <Segmented
                                        size="small"
                                        value={STATUS_CHOICES.includes(shownStatus as (typeof STATUS_CHOICES)[number]) ? shownStatus : 'CONFIRMED'}
                                        disabled={changingStatus}
                                        onChange={(v) => handleStatusChange(String(v))}
                                        options={STATUS_CHOICES.map((s) => ({ value: s, label: STATUS_LABELS[s].label }))}
                                    />
                                ) : (
                                    <Tag color={STATUS_LABELS[shownStatus]?.color} style={{ borderRadius: 6 }}>
                                        {STATUS_LABELS[shownStatus]?.label || shownStatus}
                                    </Tag>
                                )}
                                {canEdit && isRecurringEvent && (
                                    <Checkbox checked={allOccurrences} disabled={changingStatus} onChange={(e) => setAllOccurrences(e.target.checked)} style={{ fontSize: 12 }}>
                                        اعمال به همهٔ تکرارها
                                    </Checkbox>
                                )}
                                {Number(event.IsPrivate) === 1 && (
                                    <Tag icon={<LockOutlined />} style={{ borderRadius: 6 }}>
                                        خصوصی
                                    </Tag>
                                )}
                                {event.RecurrenceType !== 'NONE' && (
                                    <Tag icon={<RetweetOutlined />} color="purple" style={{ borderRadius: 6 }}>
                                        {recurrenceSummary(event.RecurrenceType, event.RecurrenceInterval, parseDT(event.StartDateTime), event.RecurrenceWeekDays) || RECURRENCE_LABELS[event.RecurrenceType]}
                                        {event.RecurrenceEndDate ? ` تا ${formatDate(event.RecurrenceEndDate, calendarDisplay, false)}` : ''}
                                    </Tag>
                                )}
                            </Space>

                            {event.Description && (
                                <Paragraph style={{ whiteSpace: 'pre-wrap', marginBottom: 16 }}>{event.Description}</Paragraph>
                            )}

                            <Descriptions column={1} size="small" bordered
                                styles={{ label: { overflowWrap: 'anywhere' }, content: { minWidth: 0, overflowWrap: 'anywhere' } }}>
                                {event.RecurrenceType !== 'NONE' && occurrence && occurrence.start.slice(0, 19) !== String(event.StartDateTime).slice(0, 19) && (
                                    <Descriptions.Item label={<><ClockCircleOutlined /> این وقوع</>}>
                                        {dateLabel(occurrence.start, Number(event.IsAllDay) === 1, occurrence.end)}
                                        {Number(event.IsAllDay) === 1 && ' (تمام‌روز)'}
                                    </Descriptions.Item>
                                )}
                                <Descriptions.Item label={<><ClockCircleOutlined /> {event.RecurrenceType !== 'NONE' ? 'شروعِ سری' : 'شروع'}</>}>
                                    {dateLabel(event.StartDateTime, Number(event.IsAllDay) === 1)}
                                    {Number(event.IsAllDay) === 1 && ' (تمام‌روز)'}
                                </Descriptions.Item>
                                <Descriptions.Item label={<><ClockCircleOutlined /> {event.RecurrenceType !== 'NONE' ? 'پایانِ نخستین وقوع' : 'پایان'}</>}>
                                    {dateLabel(event.EndDateTime, Number(event.IsAllDay) === 1)}
                                </Descriptions.Item>
                                {attachments.length > 0 && (
                                    <Descriptions.Item label="ضمیمه‌ها">
                                        <EventAttachmentList items={attachments} onDelete={deleteAction} deletingId={deletingId} />
                                    </Descriptions.Item>
                                )}
                                {links.filter((link) => link.LinkType === 'CRM_INTERACTION' && link.PartyID).map((link) => (
                                    <Descriptions.Item key={link.EntityID} label="پیگیری طرف‌حساب">
                                        <a href={`/crm/parties/${link.PartyID}?tab=interactions&interaction=${link.EntityID}`}>
                                            {link.DisplayName || 'باز کردن پیگیری'}
                                        </a>
                                    </Descriptions.Item>
                                ))}
                                {([
                                    ['PROJECT', 'پروژه', (id: number) => `/projects/${id}`],
                                    ['MESSAGE', 'وظیفه', (id: number) => `/messages/${id}`],
                                    ['PARTY', 'طرف‌حساب', (id: number) => `/crm/parties/${id}?tab=interactions`],
                                    ['PERSON', 'افرادِ مرتبط', (id: number) => `/crm/persons/${id}?tab=interactions`],
                                ] as const).map(([type, label, href]) => {
                                    const items = links.filter((l) => l.LinkType === type);
                                    if (!items.length) return null;
                                    return (
                                        <Descriptions.Item key={type} label={label}>
                                            <div style={{ display: 'flex', flexWrap: 'wrap', gap: '4px 6px', minWidth: 0, maxWidth: '100%' }}>
                                                {items.map((l) => (
                                                    <a key={l.EntityID} href={href(Number(l.EntityID))} style={{ minWidth: 0, maxWidth: '100%' }}>
                                                        <Tag style={{ display: 'block', cursor: 'pointer', marginInlineEnd: 0, whiteSpace: 'normal', overflowWrap: 'anywhere' }}>
                                                            {l.DisplayName || l.EntityID}
                                                        </Tag>
                                                    </a>
                                                ))}
                                            </div>
                                        </Descriptions.Item>
                                    );
                                })}
                                <Descriptions.Item label={<><UserOutlined /> ایجادکننده</>}>{event.CreatorName}</Descriptions.Item>
                                <Descriptions.Item label={<><CrownOutlined /> مسئول</>}>
                                    {event.OwnerName}
                                    {event.OwnerUserID === currentUserId && <Tag color="blue" style={{ marginRight: 6, borderRadius: 6 }}>شما</Tag>}
                                </Descriptions.Item>
                                <Descriptions.Item label={<><TeamOutlined /> کاربران مرتبط</>}>
                                    {attendees.length > 0 ? (
                                        <Space direction="vertical" size={4} style={{ width: '100%' }}>
                                            {attendees.map((a) => (
                                                <Space key={a.UserID} size={6}>
                                                    <Text>{a.FullName}</Text>
                                                    {a.RelationType === 'ORGANIZER' && (
                                                        <Tag color="gold" style={{ borderRadius: 6 }}>برگزارکننده</Tag>
                                                    )}
                                                    <Tag color={RESPONSE_LABELS[a.ResponseStatus]?.color} style={{ borderRadius: 6 }}>
                                                        {RESPONSE_LABELS[a.ResponseStatus]?.label}
                                                    </Tag>
                                                    {Number(a.InviteIsUpdate) === 1 && a.ResponseStatus === 'PENDING' && (
                                                        <Tag icon={<SyncOutlined />} color="orange" style={{ borderRadius: 6 }}>تغییرِ جلسه</Tag>
                                                    )}
                                                    {a.PreviousResponseStatus && (
                                                        <Text type="secondary" style={{ fontSize: 12 }}>{previousResponseText(a.PreviousResponseStatus, a.PreviousResponseDate)}</Text>
                                                    )}
                                                </Space>
                                            ))}
                                        </Space>
                                    ) : (
                                        <Text type="secondary">—</Text>
                                    )}
                                </Descriptions.Item>
                            </Descriptions>

                            {relatedToEvent && !managedByCrm && (
                                <>
                                    <Divider titlePlacement="right" plain>
                                        تنظیمات شخصی من
                                    </Divider>

                                    {isAttendee && (
                                        <div style={{ marginBottom: 12 }}>
                                            <Text style={{ marginLeft: 8 }}>پاسخ من به این دعوت:</Text>
                                            <Segmented
                                                value={event.MyResponseStatus || 'PENDING'}
                                                onChange={(v) => handleResponse(v as string)}
                                                options={[
                                                    { label: 'پذیرش', value: 'ACCEPTED' },
                                                    { label: 'شاید', value: 'TENTATIVE' },
                                                    { label: 'رد', value: 'REJECTED' },
                                                ]}
                                            />
                                        </div>
                                    )}

                                    <div>
                                        <Text style={{ marginLeft: 8 }}>
                                            <BellOutlined /> یادآوری من:
                                        </Text>
                                        <Select
                                            style={{ minWidth: 200 }}
                                            value={myReminder}
                                            onChange={handleReminderChange}
                                            options={reminderOptions.map((o) => ({
                                                value: o.value === null ? NO_REMINDER : o.value,
                                                label: o.label,
                                            }))}
                                        />
                                    </div>
                                </>
                            )}

                            {seriesArchive && (seriesArchive.comments.length > 0 || seriesArchive.attachments.length > 0) && (
                                <Collapse style={{ marginTop: 12 }} items={[{
                                    key: 'series-archive',
                                    label: 'سوابق مشترک سری',
                                    children: <>
                                        <EventAttachmentList items={seriesArchive.attachments} />
                                        <SeriesCommentArchive comments={seriesArchive.comments} />
                                    </>,
                                }]} />
                            )}

                            {!canManage && !relatedToEvent && (
                                <Text type="secondary" style={{ display: 'block', marginTop: 12, fontSize: 12 }}>
                                    نمای فقط‌خواندنی.
                                </Text>
                            )}
                        </div>
                        </EventDetailTabs>
                    ) : null}
                </Spin>
            </Modal>

            <NotificationModal
                open={notification.open}
                type={notification.type}
                message={notification.message}
                onClose={() => setNotification((p) => ({ ...p, open: false }))}
            />
        </>
    );
}
