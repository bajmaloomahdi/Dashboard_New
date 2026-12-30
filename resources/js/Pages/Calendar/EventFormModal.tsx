import { askConfirmation } from '../../Components/Confirmation';
import { useEffect, useRef, useState } from 'react';
import { Modal, Form, Input, Select, Segmented, Switch, Row, Col, Divider, Spin, Upload, Button, Checkbox, ColorPicker, Space, Tooltip, Tag } from 'antd';
import { BgColorsOutlined, PaperClipOutlined, TagOutlined } from '@ant-design/icons';
import AttachmentQueue, { appendAttachmentDrafts, type AttachmentDraft } from '../../Components/AttachmentQueue';
import dayjs, { Dayjs } from 'dayjs';
import CalendarDateInput from './CalendarDateInput';
import { calendarNumericDate, type CalendarDisplay, type DateCalendar } from './calendarDisplay';
import TimeInput from '../../Components/TimeInput';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import type { CalendarEvent, CalendarPermission, ReminderOption } from '../../Types';
import { WEEKDAY_LABELS_FA, toApiDateTime } from '../../Utils/jalaliCalendar';
import { parseServerDateTime } from '../../Utils/jalali';
import { jalaliWeekIndex, parseWeekDays, recurrenceSummary } from './calendarUtils';
import { normalizeForSearch } from '../../Utils/persianSearch';
import { requestForm } from '../../Utils/formRequest';
import EventAttachmentList, { EventAttachment } from './EventAttachments';
import EventLinksFields, { EventLink } from './EventLinksFields';

const { TextArea } = Input;
type AttachmentChange = { kind: 'remove' } | { kind: 'replace'; file: File; description: string } | { kind: 'description'; description: string };

interface UserOption {
    UserID: number;
    FullName: string;
}

interface EventFormModalProps {
    calendarDisplay: CalendarDisplay;
    open: boolean;
    onClose: (changed: boolean) => void;
    users: UserOption[];
    reminderOptions: ReminderOption[];
    permissions: CalendarPermission[];
    currentUserId: number;
    occurrence?: { start: string; end: string } | null;
    eventId: number | null; // null = ایجاد رویداد جدید
    defaultDate: Date | null;
    defaultProjectId?: number | null;
    /** واحدهایی که کاربر عضوِ مستقیمِ آن‌هاست (CanManageEvents = اجازهٔ رویدادِ واحد) */
    units?: { UnitID: number; UnitName: string; CanManageEvents: boolean | number }[];
    /** پچِ ۱۳۸ — وصل کردنِ طرف‌حساب/فردِ مرتبط (CRM_VIEW) */
    canLinkCrm?: boolean;
    initialCustomColors: string[];
    initialColorNames: Record<string, string>;
    onPaletteSaved: (names: Record<string, string>) => void;
}

/** «تقویمِ شخصی» در فیلدِ تقویم (۰ = بدونِ واحد) */
const PERSONAL_CALENDAR = 0;

const COLOR_PRESETS = ['#1677ff', '#722ed1', '#13a8a8', '#52c41a', '#fa8c16', '#eb2f96', '#f5222d', '#595959'];

/** رنگ‌هایی که کاربر از «پالتِ رنگ» ساخته — به فهرستِ رنگ‌ها افزوده می‌شوند (در همین مرورگر؛ تازه‌ترین اول، حداکثر ۱۶) */
const MAX_CUSTOM_COLORS = 16;
const HEX_COLOR = /^#[0-9a-f]{6}$/;
const NO_REMINDER = '__none__';

const STATUS_OPTIONS = [
    { value: 'CONFIRMED', label: 'ثبت شده' },
    { value: 'CANCELLED', label: 'لغو شده' },
    { value: 'DONE', label: 'انجام شده' },
];

/** همهٔ روزهایِ هفته (۰=شنبه … ۶=جمعه) — پیش‌فرضِ روزانه/ماهانه/سالانه */
const ALL_WEEK_DAYS = [0, 1, 2, 3, 4, 5, 6];

const RECURRENCE_OPTIONS = [
    { value: 'NONE', label: 'بدون تکرار' },
    { value: 'DAILY', label: 'روزانه' },
    { value: 'WEEKLY', label: 'هفتگی' },
    { value: 'MONTHLY', label: 'ماهانه' },
    { value: 'YEARLY', label: 'سالانه' },
];

interface FormValues {
    Title: string;
    Description?: string;
    StartDate: string | null;
    StartTime: Dayjs | null;
    EndDate: string | null;
    EndTime: Dayjs | null;
    IsAllDay: boolean;
    Color: string;
    Status: string;
    RecurrenceType: string;
    RecurrenceInterval: number;
    RecurrenceEndDate: string | null;
    /** روزهایِ هفتهٔ تکرارِ هفتگی (۰=شنبه … ۶=جمعه) — پچِ ۱۲۷ */
    RecurrenceWeekDays: number[];
    OwnerUserID: number;
    AttendeeUserIDs: number[];
    ReminderOffsetMinutes: number | null;
    AttendeeReminders: Record<number, number | string>;
    OrganizationalUnitID: number;
    IsPrivate: boolean;
    // پچِ ۱۳۸ — ارتباط‌ها
    LinkedProjectIDs?: number[];
    LinkedPartyIDs?: number[];
    LinkedPersonIDs?: number[];
}

export default function EventFormModal({
    calendarDisplay,
    open,
    onClose,
    users,
    reminderOptions,
    permissions,
    currentUserId,
    eventId,
    occurrence,
    defaultDate,
    defaultProjectId,
    units = [],
    canLinkCrm = false,
    initialCustomColors,
    initialColorNames,
    onPaletteSaved,
}: EventFormModalProps) {
    const [dateCalendar, setDateCalendar] = useState<DateCalendar>('jalali');
    const dateValidity = useRef<Partial<Record<'StartDate' | 'EndDate' | 'RecurrenceEndDate', boolean>>>({});
    const [links, setLinks] = useState<EventLink[]>([]);
    // پالتِ رنگ: رنگِ ساخته‌شده به فهرست افزوده می‌شود
    const [customColors, setCustomColors] = useState(initialCustomColors);
    const [colorNames, setColorNames] = useState(initialColorNames);
    const pendingPalette = useRef(Promise.resolve());
    const savePalette = (colors: string[], names: Record<string, string>) => {
        pendingPalette.current = pendingPalette.current.then(async () => {
            const result = await requestForm('/calendar/color-palette', 'PUT', { customColors: colors, colorNames: names });
            if (!result.success) {
                showNotification('error', result.message);
                return;
            }
            onPaletteSaved(names);
        }).catch(() => showNotification('error', 'ذخیرهٔ رنگ‌های شخصی انجام نشد.'));
    };
    const addCustomColor = (hex: string) => {
        const c = hex.toLowerCase();
        if (!HEX_COLOR.test(c)) return;
        form.setFieldValue('Color', c);
        if (COLOR_PRESETS.includes(c)) return;
        const next = [c, ...customColors.filter((x) => x !== c)].slice(0, MAX_CUSTOM_COLORS);
        setCustomColors(next);
        savePalette(next, colorNames);
    };
    const canForOthers = permissions.includes('CALENDAR_CREATE_FOR_OTHERS');
    // ویرایشِ رویدادِ موجود بدونِ «برای دیگران»: مالک و شرکت‌کنندگانِ فعلی دست‌نخورده فرستاده شوند (حذفِ بی‌صدا نشوند)
    const [original, setOriginal] = useState<{ owner: number; attendees: number[]; unitId: number | null; unitName: string | null } | null>(null);
    const [projectDeadlineId, setProjectDeadlineId] = useState<number | null>(null);
    const manageableUnits = units.filter((u) => Number(u.CanManageEvents) === 1 || u.CanManageEvents === true);
    const [form] = Form.useForm<FormValues>();
    const [saving, setSaving] = useState(false);
    const submitting = useRef(false);
    const [loadingDetail, setLoadingDetail] = useState(false);
    const [loadedEventId, setLoadedEventId] = useState<typeof eventId>(null);
    const originalSchedule = useRef<{
        series: { start: string; end: string; allDay: boolean; color: string };
        shown: { start: string; end: string; allDay: boolean; color: string; title: string; description: string | null };
    } | null>(null);
    const loadedRecurrenceType = useRef('NONE');
    const [existingFiles, setExistingFiles] = useState<EventAttachment[]>([]);
    const [newFiles, setNewFiles] = useState<AttachmentDraft[]>([]);
    const [attachmentChanges, setAttachmentChanges] = useState<Partial<Record<number, AttachmentChange>>>({});
    const [canManageAttachments, setCanManageAttachments] = useState(false);
    const [canDeleteAttachments, setCanDeleteAttachments] = useState(false);
    const [attachmentOccurrence, setAttachmentOccurrence] = useState<string | null>(null);
    const isAllDay = Form.useWatch('IsAllDay', form);
    const colorValue = Form.useWatch('Color', form) as string | undefined;
    const selectedUnit = Form.useWatch('OrganizationalUnitID', form);
    const isUnitEvent = !!selectedUnit && Number(selectedUnit) !== PERSONAL_CALENDAR;
    useEffect(() => {
        if (isUnitEvent && form.getFieldValue('IsPrivate')) form.setFieldValue('IsPrivate', false);
    }, [isUnitEvent, form]);
    const recurrenceType = Form.useWatch('RecurrenceType', form);
    const recurrenceInterval = Form.useWatch('RecurrenceInterval', form);
    const recurrenceWeekDays: number[] = Form.useWatch('RecurrenceWeekDays', form) || [];
    const startDateValue = Form.useWatch('StartDate', form);
    const seriesStart = startDateValue ? new Date(`${startDateValue}T12:00:00`) : null;
    const attendeeIds: number[] = Form.useWatch('AttendeeUserIDs', form) || [];

    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({
        open: false,
        type: 'success',
        message: '',
    });
    const showNotification = (type: NotificationType, message: string) => setNotification({ open: true, type, message });
    // ویرایش: تاریخ، ساعت، وضعیت و رنگ با CALENDAR_EDIT؛ موضوع و متن فقط با CALENDAR_EDIT_CONTENT (پچِ ۱۳۷)
    const isEdit = !!eventId;
    const canEditSchedule = permissions.includes('CALENDAR_EDIT');
    const canEditContent = permissions.includes('CALENDAR_EDIT_CONTENT');
    const dateFieldsDisabled = isEdit && (!canEditSchedule || !!projectDeadlineId);
    const canChangeAttachments = isEdit
        ? canEditSchedule && canManageAttachments && loadedEventId === eventId
        : permissions.includes('CALENDAR_CREATE');
    const pendingChanges = Object.entries(attachmentChanges).flatMap(([id, change]) =>
        change ? [{ id: Number(id), change }] : []);
    const uploadCount = newFiles.length + pendingChanges.filter(({ change }) => change.kind === 'replace').length;
    const clearAttachmentChange = (id: number) => setAttachmentChanges(previous => {
        const next = { ...previous };
        delete next[id];
        return next;
    });

    const attachmentActions = (attachment: EventAttachment) => {
        const id = Number(attachment.CalendarEventAttachmentID);
        const change = attachmentChanges[id];
        const confirmRemoval = async () => {
            if (await askConfirmation({
                title: 'حذف پیوست',
                content: `«${attachment.FileName}» پس از ذخیرهٔ رویداد از فهرست پیوست‌ها حذف می‌شود.`,
                okText: 'حذف پس از ذخیره',
                cancelText: 'انصراف',
            })) {
                setAttachmentChanges(previous => ({ ...previous, [id]: { kind: 'remove' } }));
            }
        };
        return (
            <Space wrap style={{ marginTop: 6 }}>
                {loadedRecurrenceType.current !== 'NONE' && (
                    <Tag>{attachment.OriginalStart ? 'پیوست این نوبت' : 'پیوست کل سری'}</Tag>
                )}
                {change ? (
                    <>
                        <Tag color={change.kind === 'remove' ? 'red' : 'blue'}>
                            {change.kind === 'remove' ? 'در انتظار حذف' : change.kind === 'description' ? 'توضیح در انتظار ذخیره' : `جایگزین پس از ذخیره: ${change.file.name}`}
                        </Tag>
                        {change.kind === 'replace' && <Input size="small" maxLength={500} disabled={saving}
                            aria-label="توضیح فایل جایگزین" placeholder="توضیح فایل جایگزین" value={change.description}
                            onChange={(event) => {
                                const description = event.target.value;
                                setAttachmentChanges(previous => ({ ...previous, [id]: { ...change, description } }));
                            }} />}
                        <Button size="small" disabled={saving} onClick={() => clearAttachmentChange(id)}>لغو تغییر</Button>
                    </>
                ) : (
                    <>
                        {canDeleteAttachments && <>
                            <Button size="small" danger disabled={saving} onClick={confirmRemoval}>حذف</Button>
                            <Upload disabled={saving || uploadCount >= 10} showUploadList={false} beforeUpload={async file => {
                                if (await askConfirmation({
                                    title: 'جایگزینی پیوست', content: attachment.FileName,
                                    okText: 'جایگزینی پس از ذخیره', cancelText: 'انصراف',
                                })) {
                                    setAttachmentChanges(previous => ({ ...previous, [id]: { kind: 'replace', file, description: attachment.Description ?? '' } }));
                                }
                                return Upload.LIST_IGNORE;
                            }}>
                                <Button size="small" disabled={saving || uploadCount >= 10}>جایگزینی</Button>
                            </Upload>
                        </>}
                    </>
                )}
            </Space>
        );
    };
    // تاریخِ پایان فقط برایِ «تمام‌روز» نمایش داده می‌شود؛ رویدادِ ساعت‌دار همان روز تمام می‌شود (مگر رویدادِ چندروزهٔ قبلی در ویرایش)
    const [multiDayTimed, setMultiDayTimed] = useState(false);
    const showEndDate = !!isAllDay || multiDayTimed;

    /** با تغییرِ تاریخ یا ساعتِ شروع: پایان = همان لحظه + ۳۰ دقیقه (تمام‌روز: همان روز) */
    const syncEndWithStart = (changed: Partial<FormValues>) => {
        // تکرارِ هفتگی: پیش‌فرض همان روزِ هفتهٔ تاریخِ شروع تیک می‌خورد (پچِ ۱۲۷)
        // روزهایِ هفته (پچِ ۱۲۷/۱۲۸): هفتگی → روزِ تاریخِ شروع؛ روزانه/ماهانه/سالانه → همهٔ روزها (برداشتنِ تیک = حذفِ آن روز)
        if ('RecurrenceType' in changed && changed.RecurrenceType && changed.RecurrenceType !== 'NONE') {
            const sd = form.getFieldValue('StartDate');
            form.setFieldsValue({
                RecurrenceWeekDays: changed.RecurrenceType === 'WEEKLY'
                    ? (sd ? [jalaliWeekIndex(new Date(`${sd}T12:00:00`))] : [])
                    : ALL_WEEK_DAYS,
            });
        }
        if (!('StartDate' in changed) && !('StartTime' in changed)) return;
        const v = form.getFieldsValue(['StartDate', 'StartTime', 'IsAllDay']) as Partial<FormValues>;
        if (!v.StartDate) return;
        if (v.IsAllDay || !v.StartTime) {
            form.setFieldsValue({ EndDate: v.StartDate });
            return;
        }
        const end = dayjs(`${v.StartDate}T${v.StartTime.format('HH:mm')}:00`).add(30, 'minute');
        form.setFieldsValue({ EndDate: end.format('YYYY-MM-DD'), EndTime: end });
    };

    useEffect(() => {
        if (!open) return;
        setDateCalendar(calendarDisplay === 'gregorian' ? 'gregorian' : 'jalali');
        dateValidity.current = {};
        setCanManageAttachments(false);
        setCanDeleteAttachments(false);
        setAttachmentOccurrence(null);
        setAttachmentChanges({});

        if (!eventId) {
            setLinks([]); // پچِ ۱۳۸
            const base = defaultDate ? new Date(defaultDate) : new Date();
            let startTime = dayjs(base).second(0).millisecond(0);
            if (!defaultDate && startTime.minute() % 15 !== 0) startTime = startTime.add(15 - (startTime.minute() % 15), 'minute');
            const endTime = startTime.add(30, 'minute');
            form.setFieldsValue({
                Title: '',
                LinkedProjectIDs: defaultProjectId ? [defaultProjectId] : [],
                LinkedPartyIDs: [],
                LinkedPersonIDs: [],
                Description: '',
                StartDate: startTime.format('YYYY-MM-DD'),
                StartTime: startTime,
                EndDate: endTime.format('YYYY-MM-DD'),
                EndTime: endTime,
                IsAllDay: false,
                Color: COLOR_PRESETS[0],
                Status: 'CONFIRMED',
                RecurrenceType: 'NONE',
                RecurrenceInterval: 1,
                RecurrenceEndDate: null,
                RecurrenceWeekDays: [],
                OwnerUserID: currentUserId,
                AttendeeUserIDs: [],
                ReminderOffsetMinutes: NO_REMINDER as any,
                AttendeeReminders: {},
                OrganizationalUnitID: PERSONAL_CALENDAR,
                IsPrivate: false,
            });
            setOriginal(null);
            setProjectDeadlineId(null);
            setMultiDayTimed(false);
            setExistingFiles([]);
            setNewFiles([]);
            return;
        }

        const abort = new AbortController();
        setLoadedEventId(null);
        originalSchedule.current = null;
        loadedRecurrenceType.current = 'NONE';
        setLoadingDetail(true);
        fetch(`/calendar/events/${eventId}${occurrence ? "?occurrence=" + encodeURIComponent(occurrence.start) : ""}`, {
            signal: abort.signal,
            headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' },
            credentials: 'same-origin',
        })
            .then((r) => {
                if (!r.ok) throw new Error('Event detail unavailable');
                return r.json();
            })
            .then((data) => {
                if (abort.signal.aborted) return;
                const ev = data.event as CalendarEvent;
                originalSchedule.current = {
                    series: data.seriesSchedule,
                    shown: {
                        start: ev.StartDateTime, end: ev.EndDateTime, allDay: Boolean(Number(ev.IsAllDay)),
                        color: ev.Color, title: ev.Title, description: ev.Description,
                    },
                };
                loadedRecurrenceType.current = String(ev.RecurrenceType ?? 'NONE').trim().toUpperCase() || 'NONE';
                if (Number(ev?.CanManage) !== 1) throw new Error('Event cannot be edited');
                const evLinks: EventLink[] = data.links || [];
                setLinks(evLinks);
                const linkIds = (t: EventLink['LinkType']) => evLinks.filter((l) => l.LinkType === t).map((l) => Number(l.EntityID));
                const start = parseServerDateTime(ev.StartDateTime);
                const end = parseServerDateTime(ev.EndDateTime);
                setMultiDayTimed(Number(ev.IsAllDay) !== 1 && toDateOnly(start) !== toDateOnly(end));
                form.setFieldsValue({
                    Title: ev.Title,
                    Description: ev.Description || '',
                    StartDate: toDateOnly(start),
                    StartTime: dayjs(start),
                    EndDate: toDateOnly(end),
                    EndTime: dayjs(end),
                    IsAllDay: Number(ev.IsAllDay) === 1,
                    Color: ev.Color || COLOR_PRESETS[0],
                    Status: ev.Status || 'CONFIRMED',
                    RecurrenceType: ev.RecurrenceType || 'NONE',
                    RecurrenceInterval: ev.RecurrenceInterval || 1,
                    RecurrenceEndDate: ev.RecurrenceEndDate,
                    RecurrenceWeekDays: parseWeekDays(ev.RecurrenceWeekDays).length || ev.RecurrenceType === 'WEEKLY' ? parseWeekDays(ev.RecurrenceWeekDays) : ALL_WEEK_DAYS,
                    OwnerUserID: ev.OwnerUserID || currentUserId,
                    AttendeeUserIDs: (data.attendees || [])
                        .filter((a: any) => a.RelationType !== 'ORGANIZER')
                        .map((a: any) => a.UserID),
                    ReminderOffsetMinutes: (data.reminderOffsetMinutes ?? NO_REMINDER) as any,
                    OrganizationalUnitID: ev.OrganizationalUnitID ? Number(ev.OrganizationalUnitID) : PERSONAL_CALENDAR,
                    IsPrivate: Number(ev.IsPrivate) === 1,
                    LinkedProjectIDs: linkIds('PROJECT'),
                    LinkedPartyIDs: linkIds('PARTY'),
                    LinkedPersonIDs: linkIds('PERSON'),
                    AttendeeReminders: Object.fromEntries(
                        (data.attendees || [])
                            .filter((a: any) => a.ReminderOffsetMinutes !== null && a.ReminderOffsetMinutes !== undefined)
                            .map((a: any) => [a.UserID, a.ReminderOffsetMinutes]),
                    ),
                });
                setExistingFiles(data.attachments || []);
                setAttachmentOccurrence(data.activityOriginalStart ?? null);
                setCanManageAttachments(Number(ev.CanManage) === 1 && !data.managedByCrm);
                setCanDeleteAttachments(data.canDeleteEventAttachments === true);
                setProjectDeadlineId(data.projectDeadlineID ?? null);
                setLoadedEventId(eventId);
                setNewFiles([]);
                setOriginal({
                    owner: Number(ev.OwnerUserID) || currentUserId,
                    attendees: (data.attendees || []).filter((a: any) => a.RelationType !== 'ORGANIZER').map((a: any) => Number(a.UserID)),
                    unitId: ev.OrganizationalUnitID ? Number(ev.OrganizationalUnitID) : null,
                    unitName: null,
                });
            })
            .catch(() => { if (!abort.signal.aborted) showNotification('error', 'خطا در دریافت اطلاعات رویداد'); })
            .finally(() => { if (!abort.signal.aborted) setLoadingDetail(false); });
        return () => abort.abort();
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [open, eventId, defaultDate, defaultProjectId, occurrence?.start]);

    function toDateOnly(d: Date): string {
        const pad = (n: number) => String(n).padStart(2, '0');
        return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    }

    function combine(dateStr: string | null, time: Dayjs | null): Date {
        const base = dateStr ? parseServerDateTime(dateStr) : new Date();
        if (time) base.setHours(time.hour(), time.minute(), 0, 0);
        else base.setHours(0, 0, 0, 0);
        return base;
    }

    const handleSubmit = async () => {
        if (submitting.current || (isEdit && loadedEventId !== eventId)) return;
        submitting.current = true;
        try {
            const values = await form.validateFields();
            const invalidDate = dateValidity.current.StartDate === false
                || (showEndDate && dateValidity.current.EndDate === false)
                || (values.RecurrenceType !== 'NONE' && dateValidity.current.RecurrenceEndDate === false);
            if (invalidDate) {
                showNotification('error', 'تاریخ واردشده معتبر نیست. تاریخ شروع، پایان یا پایان تکرار را بررسی کنید.');
                return;
            }
            let singleOccurrence = false;
            if (isEdit && loadedRecurrenceType.current !== 'NONE') {
                const applyToAll = await askConfirmation({
                    title: 'محدودهٔ ویرایش رویداد',
                    content: 'تغییرات روی کدام نوبت‌ها اعمال شوند؟',
                    okText: 'ویرایش همهٔ نوبت‌ها',
                    cancelText: 'فقط همین نوبت',
                    keyboard: false,
                    closable: false,
                    maskClosable: false,
                });
                singleOccurrence = !applyToAll;
            }

            let startDate = combine(values.StartDate, values.IsAllDay ? null : values.StartTime);
            let endDate = combine(showEndDate ? values.EndDate || values.StartDate : values.StartDate, values.IsAllDay ? null : values.EndTime);
            if (values.IsAllDay) endDate.setHours(23, 59, 0, 0);
            // بدونِ تاریخِ پایان: ساعتِ پایانِ کمتر از شروع یعنی فردا (مثلاً ۲۳:۳۰ تا ۰۰:۳۰)
            if (!showEndDate && endDate <= startDate) endDate = new Date(endDate.getTime() + 86400000);

            if (endDate < startDate) {
                showNotification('error', 'تاریخ/ساعت پایان نمی‌تواند قبل از شروع باشد.');
                setSaving(false);
                return;
            }
            let allDay = !!values.IsAllDay;
            let color = values.Color;
            const schedule = originalSchedule.current;
            const applyToSeries = isEdit && loadedRecurrenceType.current !== 'NONE' && !singleOccurrence;
            if (applyToSeries && schedule?.series) {
                const relativeToSeries = (chosen: Date, shown: string, anchor: string) =>
                    new Date(parseServerDateTime(anchor).getTime() + (chosen.getTime() - parseServerDateTime(shown).getTime()));
                startDate = relativeToSeries(startDate, schedule.shown.start, schedule.series.start);
                endDate = relativeToSeries(endDate, schedule.shown.end, schedule.series.end);
                if (allDay === schedule.shown.allDay) allDay = schedule.series.allDay;
                if (color === schedule.shown.color) color = schedule.series.color;
            }
            // شروعِ گذشته (مثلاً اشتباه در ساعت): یادآوری برایش ارسال نمی‌شود — اول تأیید
            const startsInPast = values.IsAllDay ? endDate < new Date() : startDate < new Date();
            if (startsInPast && (values.RecurrenceType ?? 'NONE') === 'NONE' && (!isEdit || canEditSchedule)) {
                const proceed = await askConfirmation({
                    title: 'زمانِ رویداد گذشته است',
                    content: <div dir="rtl">زمانِ شروع ({calendarNumericDate(startDate, dateCalendar)} {dayjs(startDate).format('HH:mm')}) قبل از الان است و برایش یادآوری ارسال نمی‌شود. با همین زمان ذخیره شود؟</div>,
                    okText: 'بله، ذخیره شود',
                    cancelText: 'اصلاحِ زمان',
                });
                if (!proceed) {
                    setSaving(false);
                    return;
                }
            }
            if (!singleOccurrence && values.RecurrenceType !== 'NONE' && values.RecurrenceEndDate && values.RecurrenceEndDate < toApiDateTime(startDate).slice(0, 10)) {
                showNotification('error', 'پایانِ تکرار نمی‌تواند پیش از تاریخِ شروعِ رویداد باشد.');
                setSaving(false);
                return;
            }

            const attendees = values.AttendeeUserIDs || [];
            const attendeeReminders: Record<number, number | null> = {};
            if (canForOthers) {
                Object.entries(values.AttendeeReminders || {}).forEach(([uid, val]) => {
                    const n = Number(uid);
                    if (!attendees.includes(n)) return;
                    attendeeReminders[n] = (val as unknown as string) === NO_REMINDER || val == null ? null : Number(val);
                });
            }

            // ویرایش: تاریخ/ساعت، تمام‌روز، وضعیت و رنگ (+ موضوع و متن با مجوزش)؛ بقیه در سرور همان مقدارِ فعلی می‌ماند
            const content = { Title: (values.Title || '').trim(), Description: (values.Description || '').trim() || null };
            // پچِ ۱۳۸ — ارتباط‌ها (طرف‌حساب/فرد فقط با CRM_VIEW؛ سرور هم همین را کنترل می‌کند)
            const changedLinks = (value: number[] | undefined, type: EventLink['LinkType']) => {
                if (!isEdit) return value?.length ? value : undefined;
                if (value === undefined) return undefined;
                const previous = new Set(links.filter((link) => link.LinkType === type).map((link) => Number(link.EntityID)));
                return previous.size === value.length && value.every((id) => previous.has(Number(id))) ? undefined : value;
            };
            const linkPayload = {
                LinkedProjectIDs: changedLinks(values.LinkedProjectIDs, 'PROJECT'),
                ...(canLinkCrm ? {
                    LinkedPartyIDs: changedLinks(values.LinkedPartyIDs, 'PARTY'),
                    LinkedPersonIDs: changedLinks(values.LinkedPersonIDs, 'PERSON'),
                } : {}),
            };
            const payload = isEdit
                ? {
                      ...(canEditContent ? {
                          ...(!applyToSeries || content.Title !== schedule?.shown.title ? { Title: content.Title } : {}),
                          ...(!applyToSeries || content.Description !== (schedule?.shown.description?.trim() || null) ? { Description: content.Description } : {}),
                      } : {}),
                      ...linkPayload,
                      StartDateTime: toApiDateTime(startDate),
                      EndDateTime: toApiDateTime(endDate),
                      IsAllDay: allDay,
                      Color: color,
                      // رویدادِ تکرارشونده: وضعیتِ هر وقوع جداگانه از پنجرهٔ جزئیات تغییر می‌کند (پچِ ۱۲۷)، نه برایِ کلِ سری
                      ...(values.RecurrenceType && values.RecurrenceType !== 'NONE' ? {} : { Status: values.Status }),
                  }
                : {
                Title: values.Title,
                Description: values.Description || null,
                StartDateTime: toApiDateTime(startDate),
                EndDateTime: toApiDateTime(endDate),
                IsAllDay: !!values.IsAllDay,
                Color: values.Color,
                Status: values.Status,
                RecurrenceType: values.RecurrenceType,
                RecurrenceInterval: Number(form.getFieldValue('RecurrenceInterval')) || 1,
                RecurrenceEndDate: values.RecurrenceType !== 'NONE' ? values.RecurrenceEndDate : null,
                RecurrenceWeekDays: values.RecurrenceType !== 'NONE' ? parseWeekDays(values.RecurrenceWeekDays) : [],
                OwnerUserID: canForOthers ? values.OwnerUserID || currentUserId : original ? original.owner : currentUserId,
                AttendeeUserIDs: canForOthers ? attendees : original ? original.attendees : [],
                // همیشه فرستاده می‌شود: ویرایش از فرم رویدادِ واحد را به تقویمِ شخصی منتقل نکند
                OrganizationalUnitID: values.OrganizationalUnitID ? Number(values.OrganizationalUnitID) : null,
                // رویدادِ واحد خصوصی نمی‌شود (سرور هم رد می‌کند)
                IsPrivate: values.OrganizationalUnitID && Number(values.OrganizationalUnitID) !== PERSONAL_CALENDAR ? false : !!values.IsPrivate,
                AttendeeReminders: attendeeReminders,
                ...linkPayload,
                ReminderOffsetMinutes:
                    (values.ReminderOffsetMinutes as unknown as string) === NO_REMINDER
                        ? null
                        : values.ReminderOffsetMinutes,
                };

            if (singleOccurrence && Object.values(linkPayload).some(value => value !== undefined)) {
                showNotification('error', 'تغییر پیوندها فقط برای کل سری امکان‌پذیر است.');
                return;
            }
            const occurrenceStart = singleOccurrence ? attachmentOccurrence : null;
            if (singleOccurrence && !occurrenceStart) {
                showNotification('error', 'نوبت رویداد مشخص نیست.');
                return;
            }
            let attachmentRequest: FormData | undefined;
            if (newFiles.length || pendingChanges.length) {
                if (!canChangeAttachments) return;
                const multipart = new FormData();
                multipart.append('event', JSON.stringify(occurrenceStart ? { ...payload, OriginalStart: occurrenceStart } : payload));
                if (attachmentOccurrence) multipart.append('attachmentOccurrence', attachmentOccurrence);
                appendAttachmentDrafts(multipart, newFiles, 'files');
                for (const { id, change } of pendingChanges) {
                    if (change.kind === 'remove') multipart.append('removedAttachmentIds[]', String(id));
                    else if (change.kind === 'description') multipart.append(`editedDescriptions[${id}]`, change.description);
                    else {
                        multipart.append(`replacementFiles[${id}]`, change.file);
                        multipart.append(`replacementDescriptions[${id}]`, change.description);
                    }
                }
                attachmentRequest = multipart;
            }
            // فقط مجوزِ موضوع/متن (بدونِ ویرایشِ زمان): مسیرِ جداگانهٔ همان دو فیلد
            setSaving(true);
            const result = attachmentRequest
                ? await requestForm(`/calendar/events/save-with-attachments${eventId ? `/${eventId}` : ''}`, 'POST', attachmentRequest)
                : eventId
                ? singleOccurrence
                    ? await requestForm(`/calendar/events/${eventId}/occurrence`, 'PUT', { ...payload, OriginalStart: occurrenceStart })
                    : canEditSchedule
                    ? await requestForm(`/calendar/events/${eventId}`, 'PUT', payload)
                    : await requestForm(`/calendar/events/${eventId}/content`, 'POST', content)
                : await requestForm('/calendar/events', 'POST', payload);

            if (result.success) {
                showNotification('success', newFiles.length ? `${result.message} ${newFiles.length} فایل ضمیمه شد.` : result.message);
                setTimeout(() => onClose(true), 500);
            } else {
                const firstError = result.errors ? Object.values(result.errors).flat()[0] : null;
                showNotification('error', typeof firstError === 'string' ? firstError : result.message);
            }
        } catch (error) {
            if (!(error && typeof error === 'object' && 'errorFields' in error)) {
                showNotification('error', 'ارتباط با سرور برقرار نشد.');
            }
        } finally {
            submitting.current = false;
            setSaving(false);
        }
    };

    return (
        <>
            <Modal
                open={open}
                title={eventId ? 'ویرایشِ رویداد' : 'رویداد جدید'}
                onCancel={() => { if (!submitting.current) onClose(false); }}
                onOk={handleSubmit}
                confirmLoading={saving}
                okButtonProps={{ disabled: isEdit && (loadingDetail || loadedEventId !== eventId) }}
                okText={eventId ? 'ذخیره تغییرات' : 'ایجاد رویداد'}
                cancelText="انصراف"
                width={640}
                destroyOnClose
                maskClosable={false}
            >
                <Spin spinning={loadingDetail}>
                    {/* بدونِ مجوزِ ویرایشِ زمان، فقط موضوع و متن باز است */}
                    <Form form={form} layout="vertical" requiredMark={false} onValuesChange={syncEndWithStart} disabled={isEdit && !canEditSchedule}>
                        <Form.Item
                            name="Title"
                            label="عنوان رویداد"
                            rules={[{ required: true, message: 'عنوان الزامی است' }]}
                            extra={isEdit && projectDeadlineId ? <a href={`/projects/${projectDeadlineId}`}>موضوع و زمان موعد پایان از صفحهٔ پروژه ویرایش می‌شود.</a>
                                : isEdit && !canEditContent ? 'موضوع و متن فقط با دسترسیِ «ویرایشِ موضوع و متنِ رویداد» قابلِ تغییر است.' : undefined}
                        >
                            <Input disabled={isEdit && (!canEditContent || !!projectDeadlineId)} placeholder="مثلا: جلسه هماهنگی پروژه" maxLength={250} size="large" />
                        </Form.Item>

                        <Form.Item name="Description" label="توضیحات">
                            <TextArea disabled={isEdit && !canEditContent} rows={3} placeholder="توضیحات تکمیلی (اختیاری)" maxLength={2000} />
                        </Form.Item>

                        <Form.Item name="IsAllDay" label="تمام‌روز" valuePropName="checked">
                            <Switch disabled={isEdit && !!projectDeadlineId} />
                        </Form.Item>

                        <Form.Item label="تقویم ورود تاریخ">
                            <Segmented<DateCalendar>
                                aria-label="تقویم ورود تاریخ"
                                disabled={dateFieldsDisabled}
                                value={dateCalendar}
                                options={[{ value: 'jalali', label: 'شمسی' }, { value: 'gregorian', label: 'میلادی' }]}
                                onChange={mode => {
                                    dateValidity.current = {};
                                    setDateCalendar(mode);
                                }}
                            />
                        </Form.Item>
                        <Row gutter={12}>
                            <Col xs={24} sm={isAllDay ? 12 : 8}>
                                <Form.Item name="StartDate" label="تاریخ شروع" rules={[{ required: true, message: 'الزامی است' }]}>
                                    <CalendarDateInput calendar={dateCalendar} disabled={dateFieldsDisabled} onValidityChange={valid => { dateValidity.current.StartDate = valid; }} />
                                </Form.Item>
                            </Col>
                            {!isAllDay && (
                                <Col xs={24} sm={8}>
                                    <Form.Item name="StartTime" label="ساعت شروع" rules={[{ required: true, message: 'الزامی است' }]}>
                                        <TimeInput disabled={isEdit && !!projectDeadlineId} />
                                    </Form.Item>
                                </Col>
                            )}
                            {/* تاریخِ پایان فقط برایِ تمام‌روز؛ مقدارش در فرم می‌ماند (پنهان) */}
                            <Col xs={24} sm={isAllDay ? 12 : 8} style={showEndDate ? undefined : { display: 'none' }}>
                                <Form.Item name="EndDate" label="تاریخ پایان" rules={[{ required: true, message: 'الزامی است' }]}>
                                    <CalendarDateInput calendar={dateCalendar} disabled={dateFieldsDisabled} onValidityChange={valid => { dateValidity.current.EndDate = valid; }} />
                                </Form.Item>
                            </Col>
                            {!isAllDay && (
                                <Col xs={24} sm={8}>
                                    <Form.Item name="EndTime" label="ساعت پایان" rules={[{ required: true, message: 'الزامی است' }]}>
                                        <TimeInput disabled={isEdit && !!projectDeadlineId} />
                                    </Form.Item>
                                </Col>
                            )}
                        </Row>

                        <Row gutter={12}>
                            {isEdit && recurrenceType && recurrenceType !== 'NONE' ? (
                                <Col xs={24}>
                                    <div style={{ fontSize: 12, color: '#6B7280', marginBottom: 12 }}>
                                        وضعیتِ هر وقوعِ این رویدادِ تکرارشونده جداگانه از پنجرهٔ جزئیاتِ همان وقوع تغییر می‌کند.
                                    </div>
                                </Col>
                            ) : (
                            <Col xs={24} sm={12}>
                                <Form.Item name="Status" label="وضعیت">
                                    <Select options={STATUS_OPTIONS} size="large" />
                                </Form.Item>
                            </Col>
                            )}
                            {/* رنگ در ثبت و ویرایش — ویرایش با همان دسترسیِ ویرایشِ رویداد (CALENDAR_EDIT + سازنده/مالک/مدیرِ رویدادِ واحد؛ سرور کنترل می‌کند) */}
                            <Col xs={24} sm={12}>
                                <Form.Item label="رنگ رویداد">
                                    <Space.Compact style={{ width: '100%' }}>
                                        <Form.Item name="Color" noStyle>
                                            <Select
                                                size="large"
                                                style={{ flex: 1, minWidth: 0 }}
                                                showSearch
                                                placeholder="جست‌وجو با نامِ رنگ…"
                                                filterOption={(input, option) => normalizeForSearch(String((option as { searchText?: string } | undefined)?.searchText ?? '')).includes(normalizeForSearch(input))}
                                                options={Array.from(new Set([...COLOR_PRESETS, ...customColors, ...(colorValue ? [String(colorValue).toLowerCase()] : [])])).map((c) => ({
                                                    value: c,
                                                    searchText: `${colorNames[c] || ''} ${c}`,
                                                    label: (
                                                        <span style={{ display: 'inline-flex', alignItems: 'center', gap: 8, minWidth: 0 }}>
                                                            <span style={{ width: 14, height: 14, borderRadius: 4, background: c, display: 'inline-block', flexShrink: 0 }} />
                                                            {colorNames[c] ? (
                                                                <Tag color={c} style={{ marginInlineEnd: 0, maxWidth: 150, overflow: 'hidden', textOverflow: 'ellipsis' }}>
                                                                    {colorNames[c]}
                                                                </Tag>
                                                            ) : null}
                                                            <span dir="ltr" style={{ color: '#9CA3AF', fontSize: 12 }}>{c}</span>
                                                        </span>
                                                    ),
                                                }))}
                                            />
                                        </Form.Item>
                                        {/* پالتِ رنگ: هر رنگی؛ پس از انتخاب به همین فهرست افزوده می‌شود */}
                                        <ColorPicker
                                            value={colorValue || COLOR_PRESETS[0]}
                                            disabledAlpha
                                            format="hex"
                                            presets={[{ label: 'رنگ‌هایِ پیش‌فرض', colors: COLOR_PRESETS }, ...(customColors.length ? [{ label: 'رنگ‌هایِ من', colors: customColors }] : [])]}
                                            onChangeComplete={(c) => addCustomColor(c.toHexString())}
                                        >
                                            <Tooltip title="پالتِ رنگ">
                                                <Button size="large" icon={<BgColorsOutlined />} aria-label="پالتِ رنگ" />
                                            </Tooltip>
                                        </ColorPicker>
                                    </Space.Compact>
                                    {/* تگِ همین رنگ: با تایپِ نام در فهرستِ رنگ‌ها و در جست‌وجویِ تقویم پیدا می‌شود */}
                                    {colorValue ? (
                                        <Input
                                            size="small"
                                            style={{ marginTop: 6 }}
                                            prefix={<TagOutlined style={{ color: String(colorValue) }} />}
                                            maxLength={30}
                                            placeholder="نامِ این رنگ (تگ) — مثلاً «جلسهٔ مشتری»"
                                            value={colorNames[String(colorValue).toLowerCase()] || ''}
                                            onChange={(e) => setColorNames({ ...colorNames, [String(colorValue).toLowerCase()]: e.target.value })}
                                            onBlur={(e) => {
                                                const key = String(colorValue).toLowerCase();
                                                const next = { ...colorNames };
                                                const name = e.target.value.trim();
                                                if (name) next[key] = name;
                                                else delete next[key];
                                                setColorNames(next);
                                                savePalette(customColors, next);
                                            }}
                                        />
                                    ) : null}
                                </Form.Item>
                            </Col>
                        </Row>

                        {/* ضمیمه‌ها — هم در ثبت، هم در ویرایش */}
                        <Form.Item label={<><PaperClipOutlined /> فایل‌هایِ ضمیمه</>} extra="حداکثر ۱۰ فایل در هر بار، هر فایل تا ۱۰ مگابایت؛ پس از ذخیره ثبت می‌شوند.">
                            {canChangeAttachments && <AttachmentQueue items={newFiles} onChange={setNewFiles}
                                maxFiles={10 - (uploadCount - newFiles.length)} disabled={saving}
                                onError={(error) => { if (error) showNotification('error', error); }} />}
                            {existingFiles.length > 0 && <EventAttachmentList items={existingFiles.map(attachment => {
                                const change = attachmentChanges[Number(attachment.CalendarEventAttachmentID)];
                                return change?.kind === 'description' ? { ...attachment, Description: change.description } : attachment;
                            })} renderActions={canChangeAttachments ? attachmentActions : undefined}
                                onSaveDescription={canChangeAttachments && !saving ? async (id, description) => {
                                    const change = attachmentChanges[id];
                                    if (change && change.kind !== 'description') return false;
                                    setAttachmentChanges(previous => ({ ...previous, [id]: { kind: 'description', description } }));
                                    return true;
                                } : undefined} />}
                        </Form.Item>

                        {(manageableUnits.length > 0 || !!original?.unitId) && (
                            <Form.Item name="OrganizationalUnitID" label="تقویم" extra="رویدادِ تقویمِ واحد برایِ همهٔ اعضایِ مستقیمِ آن واحد دیده می‌شود.">
                                <Select
                                    size="large"
                                    options={[
                                        { value: PERSONAL_CALENDAR, label: 'تقویمِ شخصی' },
                                        ...manageableUnits.map((u) => ({ value: Number(u.UnitID), label: `تقویمِ واحد: ${u.UnitName}` })),
                                        // واحدِ فعلیِ رویداد اگر کاربر مدیرِ آن نیست (ویرایش همان را نگه می‌دارد)
                                        ...(original?.unitId && !manageableUnits.some((u) => Number(u.UnitID) === original.unitId)
                                            ? [{ value: original.unitId, label: 'تقویمِ واحدِ فعلیِ رویداد' }]
                                            : []),
                                    ]}
                                />
                            </Form.Item>
                        )}

                        <Form.Item
                            name="IsPrivate"
                            label="خصوصی"
                            valuePropName="checked"
                            extra={isUnitEvent ? 'رویدادِ تقویمِ واحد نمی‌تواند خصوصی باشد.' : 'دیگران (حتی مدیرِ سیستم) فقط بازهٔ «مشغول» را می‌بینند؛ جزئیات فقط برایِ مسئول و شرکت‌کنندگان.'}
                        >
                            <Switch disabled={isUnitEvent} />
                        </Form.Item>

                        {canForOthers && (
                            <Form.Item name="OwnerUserID" label="مسئول رویداد">
                                <Select
                                    size="large"
                                    showSearch
                                    optionFilterProp="label"
                                    options={[
                                        { value: currentUserId, label: 'خودم' },
                                        ...users
                                            .filter((u) => u.UserID !== currentUserId)
                                            .map((u) => ({ value: u.UserID, label: u.FullName })),
                                    ]}
                                />
                            </Form.Item>
                        )}

                        {canForOthers && (
                            <Form.Item name="AttendeeUserIDs" label="کاربران مرتبط (شرکت‌کنندگان)">
                                <Select
                                    mode="multiple"
                                    allowClear
                                    placeholder="انتخاب کاربران (اختیاری)"
                                    size="large"
                                    optionFilterProp="label"
                                    options={users
                                        .filter((u) => u.UserID !== currentUserId)
                                        .map((u) => ({ value: u.UserID, label: u.FullName }))}
                                />
                            </Form.Item>
                        )}

                        <Form.Item name="ReminderOffsetMinutes" label="یادآوری من">
                            <Select
                                size="large"
                                options={reminderOptions.map((o) => ({ value: o.value === null ? NO_REMINDER : o.value, label: o.label }))}
                            />
                        </Form.Item>

                        {canForOthers && attendeeIds.length > 0 && (
                            <div style={{ marginBottom: 16 }}>
                                <Divider titlePlacement="right" plain>
                                    یادآوری کاربران مرتبط (اختیاری)
                                </Divider>
                                {attendeeIds.map((uid) => {
                                    const u = users.find((x) => x.UserID === uid);
                                    return (
                                        <Row key={uid} gutter={12} align="middle" style={{ marginBottom: 8 }}>
                                            <Col xs={10}>{u?.FullName ?? uid}</Col>
                                            <Col xs={14}>
                                                <Form.Item name={['AttendeeReminders', String(uid)]} noStyle>
                                                    <Select
                                                        size="middle"
                                                        style={{ width: '100%' }}
                                                        placeholder="بدون یادآوری"
                                                        allowClear
                                                        options={reminderOptions
                                                            .filter((o) => o.value !== null)
                                                            .map((o) => ({ value: o.value as number, label: o.label }))}
                                                    />
                                                </Form.Item>
                                            </Col>
                                        </Row>
                                    );
                                })}
                            </div>
                        )}

                        <Divider titlePlacement="right" plain>
                            تکرار رویداد
                        </Divider>

                        <Row gutter={12}>
                            <Col xs={24} sm={recurrenceType && recurrenceType !== 'NONE' ? 12 : 24}>
                                <Form.Item name="RecurrenceType" label="نوع تکرار">
                                    <Select disabled={isEdit && !!projectDeadlineId} options={RECURRENCE_OPTIONS} size="large" />
                                </Form.Item>
                            </Col>
                            {recurrenceType && recurrenceType !== 'NONE' && (
                                <>
                                    {/* «هر چند روز/هفته/ماه یک‌بار» برداشته شد — تکرارِ تازه همیشه هر بار (فاصلهٔ ۱) است */}
                                    <Col xs={24} sm={12}>
                                        <Form.Item name="RecurrenceEndDate" label="پایان تکرار (الزامی)"
                                            rules={[{ required: true, message: 'تاریخ پایان تکرار را انتخاب کنید.' }]}>
                                            <CalendarDateInput calendar={dateCalendar} disabled={dateFieldsDisabled} onValidityChange={valid => { dateValidity.current.RecurrenceEndDate = valid; }} />
                                        </Form.Item>
                                    </Col>
                                    {recurrenceType !== 'NONE' && (
                                        <Col xs={24}>
                                            <Form.Item
                                                name="RecurrenceWeekDays"
                                                label={recurrenceType === 'WEEKLY' ? 'روزهایِ هفته' : 'فقط در این روزهایِ هفته'}
                                                extra={recurrenceType === 'WEEKLY' ? undefined : 'وقوعی که رویِ روزِ بدونِ تیک بیفتد ثبت نمی‌شود (مثلاً جمعه‌ها).'}
                                                rules={[{ validator: (_, v) => (Array.isArray(v) && v.length ? Promise.resolve() : Promise.reject(new Error('حداقل یک روز را انتخاب کنید'))) }]}
                                            >
                                                <Checkbox.Group options={WEEKDAY_LABELS_FA.map((label, i) => ({ label, value: i }))} />
                                            </Form.Item>
                                        </Col>
                                    )}
                                    <Col xs={24}>
                                        <div style={{ fontSize: 12, color: '#6B7280', marginTop: -8 }}>
                                            {recurrenceSummary(recurrenceType, recurrenceInterval, seriesStart, recurrenceWeekDays)} — بر اساسِ تقویمِ شمسی.
                                            {eventId ? ' هنگام ذخیره می‌توانید محدودهٔ ویرایش را انتخاب کنید.' : ''}
                                        </div>
                                    </Col>
                                </>
                            )}
                        </Row>
                        <EventLinksFields open={open} canLinkCrm={canLinkCrm} links={links} />
                    </Form>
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
