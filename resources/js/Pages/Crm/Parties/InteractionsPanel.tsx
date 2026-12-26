import { usePage } from '@inertiajs/react';
import { askConfirmation } from '../../../Components/Confirmation';
import AttachmentQueue, { appendAttachmentDrafts, type AttachmentDraft } from '../../../Components/AttachmentQueue';
import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import type { JSX } from 'react';
import { Confirmation } from '../../../Components/Confirmation';
import { compareGridValues } from '../../../Utils/gridSorting';
import { newestFirst } from '../../../Utils/newestFirst';
import { messageRequestId } from '../../../Utils/messageRequestId';
import PreferenceTable from '../../../Components/PreferenceTable';
import { useRef, useState } from 'react';
import { Button, Input, Select, Space, Tag, Typography, Alert, Empty, Checkbox, TimePicker, Tooltip } from 'antd';
import {
    PlusOutlined, SaveOutlined, CloseOutlined, EditOutlined, CheckCircleOutlined, StopOutlined, CheckOutlined,
    RedoOutlined, PhoneOutlined, TeamOutlined, FileTextOutlined, ClockCircleOutlined, PaperClipOutlined, DeleteOutlined, UndoOutlined,
} from '@ant-design/icons';
import type { ColumnsType } from 'antd/es/table';
import dayjs, { Dayjs } from 'dayjs';
import { crmApi } from '../../../Components/Crm/crmApi';
import NotificationModal, { NotificationType } from '../../../Components/NotificationModal';
import PersianDateInput from '../../../Components/PersianDateInput';
import TimeInput from '../../../Components/TimeInput';
import PartyAutocomplete from '../../../Components/PartyAutocomplete';
import { toBool } from '../../../Utils/bool';
import { crmPersonNameWithoutTitle, formatCrmPersonName } from '../../../Utils/crmPersonName';
import { gregorianToJalaliDateTimeDisplay, gregorianToJalaliDisplay } from '../../../Utils/jalali';
import CrmDeleteButton from '../../../Components/Crm/CrmDeleteButton';

const { Text } = Typography;

type InteractionStatus = 'PLANNED' | 'DONE' | 'CANCELED';

/** نوعِ تعامل اکنون Master Data است (CrmInteractionTypes)؛ این فقط شکلِ یک ردیف است. */
interface InteractionTypeOption {
    InteractionTypeID: number;
    Code: string;
    DisplayName: string;
}

interface InteractionAttachment {
    InteractionAttachmentID: number;
    FileName: string;
    FileExtension: string | null;
    FileSize: number | string;
    Description: string | null;
    CreatedByName: string | null;
    Date_InsertFirst: string;
    EditedAt?: string | null;
    EditedByName?: string | null;
    /** Routeِ دانلودِ دارایِ Permission — مسیرِ فیزیکیِ فایل هرگز به Frontend نمی‌آید */
    DownloadUrl: string;
}

interface Interaction {
    InteractionID: number;
    /** Code قدیمی (برایِ Fallbackِ رنگ/آیکن) — منبعِ اصلیِ عنوان اکنون InteractionTypeDisplayName است */
    InteractionType: string;
    InteractionTypeID: number;
    InteractionTypeDisplayName: string;
    /** null = تعاملِ مستقیمِ مخاطب (بدونِ طرف‌حساب) */
    PartyID: number | null;
    PartyName?: string | null;
    ProjectID: number | null;
    ProjectTitle: string | null;
    PersonID: number | null;
    PersonName: string | null;
    PersonTitleName?: string | null;
    OwnerUserID: number | null;
    OwnerName: string | null;
    /** کاربرِ ثبت‌کنندهٔ رکورد (UserID_InsertFirst) — متمایز از «مسئول»/Owner */
    CreatedByName: string | null;
    Subject: string;
    Description: string | null;
    Outcome: string | null;
    Date_InsertFirst?: string | null;
    Date_LastUpdate?: string | null;
    UserID_LastUpdate?: number | null;
    InteractionDate: string;
    Status: InteractionStatus;
    FollowUpOfID: number | null;
    FollowUpOfSubject: string | null;
    IsActive: boolean | number | string;
    Attachments?: InteractionAttachment[];
}

interface InteractionsPanelProps {
    /** حالتِ طرف‌حساب: تعاملاتِ همین طرف‌حساب (مخاطب از relatedPersons انتخاب می‌شود) */
    partyId?: number;
    /** حالت مخاطب: طرف‌حساب باید از رابطه‌های فعال همین مخاطب انتخاب شود. */
    personId?: number;
    items: Interaction[];
    relatedPersons?: { PersonID: number; DisplayName: string }[];
    relatedPartyIds?: number[];
    users: { UserID: number; FullName: string }[];
    interactionTypes: InteractionTypeOption[];
    canManage: boolean;
    /** دسترسیِ CRM_DELETE */
    canDelete?: boolean;
}

/** پروژه‌ای که طرف‌حساب مالک یا پیمانکار فعال آن است (GET crm/parties/{partyId}/projects — Stage B) */
interface PartyProject {
    ProjectID: number;
    ProjectTitle: string;
    ProjectCode?: string | null;
}

/** فقط ظاهر (رنگ/آیکن) برایِ چهار نوعِ شناخته‌شدهٔ قدیمی؛ عنوان همیشه از Master Data می‌آید.
 * نوعِ تازه‌ای که Admin بعداً اضافه کند، از DEFAULT استفاده می‌کند — بدونِ نیاز به تغییرِ کد. */
const TYPE_VISUALS: Record<string, { color: string; icon: JSX.Element }> = {
    CALL: { color: 'blue', icon: <PhoneOutlined /> },
    MEETING: { color: 'purple', icon: <TeamOutlined /> },
    NOTE: { color: 'default', icon: <FileTextOutlined /> },
    FOLLOWUP: { color: 'orange', icon: <ClockCircleOutlined /> },
};
const DEFAULT_TYPE_VISUAL = { color: 'default', icon: <FileTextOutlined /> };
const typeVisual = (code: string) => TYPE_VISUALS[code] || DEFAULT_TYPE_VISUAL;

const todayIso = () => dayjs().format('YYYY-MM-DD');

const emptyDraft = (defaultTypeId: number | null = null) => ({
    id: null as number | null,
    expectedVersion: null as string | null,
    interactionTypeId: defaultTypeId as number | null,
    subject: '',
    date: todayIso() as string | null,
    time: dayjs() as Dayjs | null,
    status: 'DONE' as InteractionStatus,
    personId: null as number | null,
    /** طرف‌حساب انتخاب‌شده در صفحه مخاطب */
    partyId: null as number | null,
    ownerUserId: null as number | null,
    description: '',
    outcome: '',
    followUpOfId: null as number | null,
    followUpOfSubject: null as string | null,
    // «مرتبط با پروژه» — پیش‌فرض خاموش؛ لیستِ پروژه‌هایِ قابل‌انتخاب فقط هنگامِ روشن‌شدن بارگذاری می‌شود
    linkedToProject: false,
    projectId: null as number | null,
});

const emptyFollowUp = () => ({ enabled: false, date: null as string | null, time: null as Dayjs | null, subject: '', description: '' });

const toApiDateTime = (date: string, time: Dayjs | null) => `${date} ${(time ?? dayjs().startOf('day')).format('HH:mm')}:00`;

const splitDateTime = (v: string) => {
    const [d, t] = (v || '').replace('T', ' ').split(' ');
    return { date: d || '', time: (t || '').slice(0, 5) };
};

/** همان قیودِ Backend (CrmInteractionAttachmentFiles) — بررسیِ اولیه در مرورگر؛ بررسیِ قطعی در سرور */
const ATTACH_MAX_BYTES = 10240 * 1024;
export const ATTACH_MAX_FILES = 10;
export const ATTACH_MAX_DESCRIPTION = 1000;
const ATTACH_BLOCKED = new Set([
    'php', 'php3', 'php4', 'php5', 'php7', 'php8', 'phtml', 'phar', 'phps', 'pht', 'exe', 'com', 'bat', 'cmd', 'msi', 'msp', 'scr', 'dll', 'cpl', 'sys',
    'sh', 'bash', 'ps1', 'psm1', 'vbs', 'vbe', 'js', 'mjs', 'jse', 'wsf', 'wsh', 'hta', 'jar', 'html', 'htm', 'xhtml', 'shtml', 'svg', 'svgz', 'xml',
    'asp', 'aspx', 'jsp', 'cgi', 'pl', 'py', 'htaccess', 'htpasswd', 'lnk', 'reg',
]);

export const checkAttachment = (file: File): string | null => {
    const parts = file.name.toLowerCase().split('.').slice(1);
    if (!file.name || file.name.startsWith('.') || parts.some((p) => ATTACH_BLOCKED.has(p))) return `نوعِ فایلِ «${file.name}» مجاز نیست (فایل‌هایِ اجرایی/اسکریپتی قابلِ پیوست نیستند).`;
    if (file.size === 0) return `فایلِ «${file.name}» خالی است.`;
    if (file.size > ATTACH_MAX_BYTES) return `حجمِ فایلِ «${file.name}» نباید بیشتر از ۱۰ مگابایت باشد.`;
    return null;
};

export const formatSize = (bytes: number | string) => {
    const b = Number(bytes) || 0;
    if (b < 1024) return `${b} بایت`;
    if (b < 1024 * 1024) return `${(b / 1024).toFixed(0)} کیلوبایت`;
    return `${(b / 1024 / 1024).toFixed(1)} مگابایت`;
};

/**
 * تعاملاتِ یک طرف‌حساب (یا در صفحهٔ مخاطب: همهٔ تعاملاتِ آن مخاطب) — تماس/جلسه/یادداشت/پیگیری. قواعدِ وضعیت در Backend اعمال
 * می‌شود؛ اینجا فقط گزینه‌هایِ مجاز نشان داده می‌شود و تغییرِ وضعیت فقط از
 * دکمه‌هایِ «انجام شد/لغو» (فقط برایِ تعاملِ برنامه‌ریزی‌شده) انجام می‌شود.
 */
export default function InteractionsPanel({ partyId, personId, items: initialItems, relatedPersons = [], relatedPartyIds = [], users, interactionTypes, canManage, canDelete = false }: InteractionsPanelProps) {
    const canDeleteAttachments = canManage && Boolean(usePage().props.canDeleteAttachments);
    const isPersonMode = partyId === undefined && personId !== undefined;
    const [items, setItems] = useState<Interaction[]>(initialItems || []);
    const [typeFilter, setTypeFilter] = useState<number | null>(null);
    const [projectFilter, setProjectFilter] = useState<number | null>(null);
    const [textFilter, setTextFilter] = useState('');
    const [linkedInteraction, setLinkedInteraction] = useState(() =>
        typeof window === 'undefined' ? null : Number(new URLSearchParams(window.location.search).get('interaction')) || null
    );
    const requestIds = useRef<{ interaction: string; followUp: string } | null>(null);
    // پروژه‌هایِ پیمانکاری به‌ازایِ هر طرف‌حساب (در حالتِ مخاطب طرف‌حسابِ فرم عوض می‌شود)
    const [projectsByParty, setProjectsByParty] = useState<Record<number, PartyProject[]>>({});
    const [partyProjectsLoading, setPartyProjectsLoading] = useState(false);

    /** Codeِ نوعِ انتخاب‌شده در فرم — فقط برایِ قواعدِ نمایشی/وضعیتِ وابسته به نوع (NOTE/FOLLOWUP/CALL/MEETING) */
    const typeIdByCode = (code: string): number | null =>
        interactionTypes.find((t) => t.Code === code)?.InteractionTypeID ?? interactionTypes[0]?.InteractionTypeID ?? null;
    const codeByTypeId = (id: number | null): string | undefined =>
        interactionTypes.find((t) => t.InteractionTypeID === id)?.Code;
    const [formOpen, setFormOpen] = useState(false);
    const [draft, setDraft] = useState(emptyDraft());
    const [followUp, setFollowUp] = useState(emptyFollowUp());
    const [saving, setSaving] = useState(false);
    const [busyId, setBusyId] = useState<number | null>(null);
    const [error, setError] = useState<string | null>(null);
    // پیوست‌ها: فایل‌هایِ جدیدِ در انتظار + پیوست‌هایِ موجودِ علامت‌خورده برایِ حذف (هر دو فقط با «ذخیره» اعمال می‌شوند)
    const [pending, setPending] = useState<AttachmentDraft[]>([]);
    const [existing, setExisting] = useState<InteractionAttachment[]>([]);
    const [removedIds, setRemovedIds] = useState<number[]>([]);
    const [attachmentDescriptions, setAttachmentDescriptions] = useState<Record<number, string>>({});
    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({ open: false, type: 'success', message: '' });

    const isEdit = draft.id !== null;
    /** طرف‌حسابِ تعاملِ در حالِ ویرایش/ثبت: در حالتِ طرف‌حساب ثابت، در حالتِ مخاطب از فرم */
    const formPartyId: number | null = isPersonMode ? draft.partyId : partyId ?? null;
    const formPersonId = isPersonMode ? personId : draft.personId;
    const hasRelations = isPersonMode ? relatedPartyIds.length > 0 : relatedPersons.length > 0;
    const validSelection = isPersonMode ? formPartyId !== null && relatedPartyIds.includes(formPartyId)
        : formPersonId != null && relatedPersons.some(person => Number(person.PersonID) === formPersonId);
    const originalInteraction = items.find(row => row.InteractionID === draft.id);
    const followUpOrigin = items.find(row => row.InteractionID === draft.followUpOfId);
    const noRelationMessage = isPersonMode
        ? 'ابتدا برای این فرد، ارتباط معتبر با یک طرف‌حساب تعریف کنید.'
        : 'ابتدا از تب «افراد مرتبط»، ارتباط معتبر با یک فرد تعریف کنید.';
    const partyProjects = formPartyId !== null ? projectsByParty[formPartyId] || [] : [];
    const notify = (type: NotificationType, message: string) => setNotification({ open: true, type, message });

    const reload = async () => {
        const res = await crmApi(isPersonMode ? `/crm/interactions?personId=${personId}` : `/crm/interactions?partyId=${partyId}`);
        if (res.ok && res.success) setItems(res.items || []);
    };

    /**
     * پروژه‌هایی که طرف‌حساب مالک یا پیمانکار فعال آن‌هاست (Stage B: GET crm/parties/{partyId}/projects).
     * فقط یک‌بار و فقط هنگامِ نیازِ واقعی (تیک‌خوردنِ Checkbox یا ویرایشِ تعاملِ دارایِ Project) بارگذاری می‌شود.
     */
    const loadPartyProjects = async (forPartyId: number | null) => {
        if (forPartyId === null || projectsByParty[forPartyId]) return;
        setPartyProjectsLoading(true);
        try {
            const res = await crmApi(`/crm/parties/${forPartyId}/projects`);
            if (res.ok && res.success) {
                setProjectsByParty((m) => ({ ...m, [forPartyId]: res.items || [] }));
            }
        } finally {
            setPartyProjectsLoading(false);
        }
    };

    const resetAttachments = (current: InteractionAttachment[]) => {
        setPending([]);
        setExisting(current);
        setRemovedIds([]);
        setAttachmentDescriptions({});
    };

    const openCreate = () => {
        requestIds.current = null;
        setDraft(emptyDraft(typeIdByCode('CALL')));
        setFollowUp(emptyFollowUp());
        setError(null);
        resetAttachments([]);
        setFormOpen(true);
    };

    const openFollowUpOf = (row: Interaction) => {
        requestIds.current = null;
        setDraft({
            ...emptyDraft(),
            interactionTypeId: typeIdByCode('FOLLOWUP'),
            status: 'PLANNED',
            personId: row.PersonID,
            partyId: row.PartyID,
            followUpOfId: row.InteractionID,
            followUpOfSubject: row.Subject,
            subject: `پیگیریِ: ${row.Subject}`,
            linkedToProject: row.ProjectID !== null,
            projectId: row.ProjectID,
        });
        setFollowUp(emptyFollowUp());
        setError(null);
        resetAttachments([]);
        if (row.ProjectID !== null) loadPartyProjects(row.PartyID);
        setFormOpen(true);
    };

    const openEdit = (row: Interaction) => {
        const { date, time } = splitDateTime(row.InteractionDate);
        setDraft({
            id: row.InteractionID,
            expectedVersion: row.Date_LastUpdate ?? row.Date_InsertFirst ?? null,
            interactionTypeId: row.InteractionTypeID,
            subject: row.Subject,
            date,
            time: time ? dayjs(`${date}T${time}:00`) : null,
            status: row.Status,
            personId: row.PersonID,
            partyId: row.PartyID,
            ownerUserId: row.OwnerUserID,
            description: row.Description || '',
            outcome: row.Outcome || '',
            followUpOfId: row.FollowUpOfID,
            followUpOfSubject: row.FollowUpOfSubject,
            linkedToProject: row.ProjectID !== null,
            projectId: row.ProjectID,
        });
        setFollowUp(emptyFollowUp());
        setError(null);
        resetAttachments(row.Attachments || []);
        if (row.ProjectID !== null) loadPartyProjects(row.PartyID);
        setFormOpen(true);
    };

    const onTypeChange = (id: number) => {
        const code = codeByTypeId(id);
        setDraft((d) => ({ ...d, interactionTypeId: id, status: code === 'NOTE' ? 'DONE' : code === 'FOLLOWUP' ? 'PLANNED' : d.status === 'CANCELED' ? 'DONE' : d.status }));
    };

    const renderTimeField = (label: string, value: Dayjs | null, onChange: (time: Dayjs | null) => void) => isPersonMode ? (
        <TimePicker format="HH:mm" style={{ width: 100 }} value={value} onChange={onChange} />
    ) : (
        <div style={{ width: 200, maxWidth: '100%' }}>
            <TimeInput aria-label={label} value={value} onChange={onChange} />
        </div>
    );

    const handleSave = async () => {
        if (saving) return;
        if (!hasRelations) return setError(noRelationMessage);
        if (!formPartyId) return setError('انتخاب طرف‌حساب الزامی است.');
        if (!formPersonId) return setError('انتخاب فرد مرتبط الزامی است.');
        if (!validSelection) return setError('فرد انتخاب‌شده با این طرف‌حساب ارتباط معتبر ندارد.');
        if (!draft.subject.trim()) return setError('موضوع الزامی است.');
        if (!draft.date) return setError('تاریخ الزامی است.');
        const type = codeByTypeId(draft.interactionTypeId);
        const withFollowUp = !isEdit && (type === 'CALL' || type === 'MEETING') && followUp.enabled;
        if (withFollowUp && (!followUp.date || !followUp.subject.trim())) return setError('برایِ پیگیری، تاریخ و موضوع الزامی است.');
        if (pending.length > ATTACH_MAX_FILES) return setError('در هر بار حداکثر ۱۰ فایل قابلِ پیوست است.');
        if (pending.some((p) => p.description.trim().length > ATTACH_MAX_DESCRIPTION)) return setError('توضیحاتِ هر پیوست حداکثر ۱۰۰۰ کاراکتر است.');

        setSaving(true);
        setError(null);
        try {
            const ids = isEdit ? null : (requestIds.current ??= {
                interaction: messageRequestId(), followUp: messageRequestId(),
            });
            const originalTime = originalInteraction && splitDateTime(originalInteraction.InteractionDate);
            const interactionDate = originalTime && originalTime.date === draft.date
                && originalTime.time === draft.time?.format('HH:mm')
                ? originalInteraction.InteractionDate : toApiDateTime(draft.date, draft.time);
            const fields = {
                interactionId: draft.id ?? undefined,
                expectedVersion: draft.expectedVersion ?? undefined,
                interactionTypeId: draft.interactionTypeId,
                partyId: formPartyId,
                personId: formPersonId,
                projectId: originalInteraction && originalInteraction.ProjectID === (draft.linkedToProject ? draft.projectId : null)
                    ? undefined : draft.linkedToProject ? draft.projectId : null,
                subject: draft.subject.trim(),
                description: originalInteraction && draft.description === (originalInteraction.Description ?? '')
                    ? undefined : draft.description.trim() || null,
                outcome: originalInteraction && draft.outcome === (originalInteraction.Outcome ?? '')
                    ? undefined : draft.outcome.trim() || null,
                interactionDate,
                status: isEdit ? undefined : draft.status,
                followUpOfId: originalInteraction && originalInteraction.FollowUpOfID === draft.followUpOfId
                    ? undefined : type === 'FOLLOWUP' ? draft.followUpOfId : null,
                ownerUserId: originalInteraction && originalInteraction.OwnerUserID === draft.ownerUserId ? undefined : draft.ownerUserId,
                requestId: ids?.interaction,
                followUp: ids && withFollowUp && followUp.date ? {
                    interactionTypeId: typeIdByCode('FOLLOWUP'),
                    subject: followUp.subject.trim(),
                    description: followUp.description.trim() || undefined,
                    interactionDate: toApiDateTime(followUp.date, followUp.time),
                    requestId: ids.followUp,
                } : undefined,
            };
            const edits = existing.flatMap(file => {
                const id = file.InteractionAttachmentID;
                const description = attachmentDescriptions[id]?.trim() || null;
                return id in attachmentDescriptions && !removedIds.includes(id) && description !== (file.Description ?? null)
                    ? [{ id, description, expected: file.Description ?? null }] : [];
            });
            let body: typeof fields | FormData = fields;
            if (pending.length || removedIds.length || edits.length) {
                const form = new FormData();
                form.append('interaction', JSON.stringify(fields));
                appendAttachmentDrafts(form, pending, 'attachments');
                removedIds.forEach((id, index) => form.append('removedAttachmentIds[' + index + ']', String(id)));
                edits.forEach((edit, index) => {
                    const key = 'editedAttachments[' + index + ']';
                    form.append(key + '[id]', String(edit.id));
                    form.append(key + '[description]', edit.description ?? '');
                    form.append(key + '[expected]', edit.expected ?? '');
                });
                body = form;
            }
            const res = await crmApi('/crm/interactions', 'POST', body);
            if (!res.ok || !res.success) return setError(res.message);
            setFormOpen(false);
            await reload().catch(() => undefined);
            notify('success', res.message);
        } catch {
            setError('ارتباط هنگام ثبت قطع شد. برای بررسی نتیجه دوباره «ذخیره» را بزنید.');
        } finally {
            setSaving(false);
        }
    };

    const changeInteractionState = async (row: Interaction, action: 'status' | 'toggle', payload: { status: 'DONE' | 'CANCELED' } | { isActive: boolean }) => {
        setBusyId(row.InteractionID);
        try {
            const res = await crmApi(`/crm/interactions/${row.InteractionID}/${action}`, 'POST', payload);
            notify(res.success ? 'success' : 'error', res.message);
            if (res.success) await reload().catch(() => undefined);
        } catch {
            notify('error', 'ارتباط قطع شد. برای بررسی نتیجه دوباره تلاش کنید.');
        } finally {
            setBusyId(null);
        }
    };

    const changeStatus = (row: Interaction, status: 'DONE' | 'CANCELED') =>
        changeInteractionState(row, 'status', { status });

    const toggleActive = (row: Interaction) =>
        changeInteractionState(row, 'toggle', { isActive: !toBool(row.IsActive) });

    /** پروژه‌هایِ متمایزی که در همین Interactionهایِ بارگذاری‌شده دیده می‌شوند — منبعِ گزینه‌هایِ Filterِ پروژه؛
     * بدونِ Query اضافی (از همان دادهٔ موجود) و شاملِ پروژه‌هایِ تاریخی حتی اگر رابطهٔ پیمانکاری بعداً غیرفعال شده باشد. */
    const projectFilterOptions = Array.from(
        new Map(
            items.filter((i) => i.ProjectID !== null).map((i) => [i.ProjectID as number, { ProjectID: i.ProjectID as number, ProjectTitle: i.ProjectTitle || `#${i.ProjectID}` }])
        ).values()
    );

    const textFilterNormalized = textFilter.trim().toLowerCase();
    const shown = items.filter((i) => {
        if (typeFilter && i.InteractionTypeID !== typeFilter) return false;
        if (projectFilter && i.ProjectID !== projectFilter) return false;
        if (textFilterNormalized) {
            const haystack = `${i.Subject} ${i.Description || ''} ${i.Outcome || ''} ${formatCrmPersonName(i.PersonName, i.PersonTitleName)}`.toLowerCase();
            if (!haystack.includes(textFilterNormalized)) return false;
        }
        return true;
    });

    /** گزینه‌هایِ Selectِ پروژه در فرم: فهرست پروژه‌های مالکیت و پیمانکاری فعال + (هنگامِ ویرایش) پروژهٔ فعلیِ رکورد
     * حتی اگر رابطهٔ پیمانکاری از آن زمان غیرفعال شده باشد — تا ویرایش هیچ‌وقت گزینهٔ خالی نشان ندهد. */
    const formProjectOptions = (() => {
        const list = [...partyProjects];
        if (isEdit && draft.projectId !== null && !list.some((p) => p.ProjectID === draft.projectId)) {
            const fromRow = items.find((i) => i.ProjectID === draft.projectId);
            list.push({ ProjectID: draft.projectId, ProjectTitle: fromRow?.ProjectTitle || `#${draft.projectId}` });
        }
        return list;
    })();

    const personColumns: ColumnsType<Interaction> = [
        { title: 'عنوان', dataIndex: 'PersonTitleName', key: 'PersonTitleName', render: (value: string | null) => value?.trim() || '—' },
        {
            title: 'فرد مرتبط', dataIndex: 'PersonName', key: 'personName',
            render: (_, row) => row.PersonID && row.PersonName
                ? <a href={`/crm/persons/${row.PersonID}?tab=interactions`}>{crmPersonNameWithoutTitle(row.PersonName, row.PersonTitleName) || '—'}</a>
                : '—',
        },
    ];
    const columns: ColumnsType<Interaction> = [
        {
            title: 'تاریخ و ساعت',
            key: 'date',
            sorter: (a, b) => compareGridValues(a.InteractionDate, b.InteractionDate),
            width: 150,
            render: (_, r) => {
                const { date, time } = splitDateTime(r.InteractionDate);
                return <Text>{date ? gregorianToJalaliDisplay(date) : '—'} <Text type="secondary" dir="ltr">{time}</Text></Text>;
            },
        },
        { title: 'کاربر ثبت‌کننده', dataIndex: 'CreatedByName', key: 'CreatedByName', width: 140, render: (v) => v || <Text type="secondary">—</Text> },
        {
            title: 'آخرین ویرایش',
            key: 'lastEdit',
            width: 180,
            sorter: (a, b) => compareGridValues(a.Date_LastUpdate, b.Date_LastUpdate),
            render: (_, row) => {
                if (!row.Date_LastUpdate) return <Text type="secondary">—</Text>;
                const editor = users.find((user) => Number(user.UserID) === Number(row.UserID_LastUpdate));
                return <Space direction="vertical" size={0}>
                    <Text>{editor?.FullName || (row.UserID_LastUpdate ? `کاربر شمارهٔ ${row.UserID_LastUpdate}` : 'کاربر نامشخص')}</Text>
                    <Text type="secondary">{gregorianToJalaliDateTimeDisplay(row.Date_LastUpdate)}</Text>
                </Space>;
            },
        },
        {
            title: 'نوع تعامل',
            key: 'type',
            sorter: (a, b) => compareGridValues(a.InteractionTypeDisplayName, b.InteractionTypeDisplayName),
            width: 110,
            render: (_, r) => {
                const visual = typeVisual(r.InteractionType);
                return (
                    <Tag color={visual.color} icon={visual.icon} style={{ borderRadius: 6 }}>
                        {r.InteractionTypeDisplayName}
                    </Tag>
                );
            },
        },
        ...(!isPersonMode ? personColumns : []),
        {
            title: 'موضوع',
            key: 'subject',
            sorter: (a, b) => compareGridValues(a.Subject, b.Subject),
            render: (_, r) => (
                <div>
                    <Text strong>{r.Subject}</Text>
                    {r.FollowUpOfSubject ? <Text type="secondary" style={{ display: 'block', fontSize: 12 }}>ادامهٔ: {r.FollowUpOfSubject}</Text> : null}
                    {(r.Attachments || []).length ? (
                        <div className="crm-int-attach-list">
                            {newestFirst(r.Attachments || [], (a) => a.Date_InsertFirst, (a) => a.InteractionAttachmentID).map((a) => (
                                <div key={a.InteractionAttachmentID} className="crm-int-attach-item">
                                    <PaperClipOutlined />
                                    <a href={a.DownloadUrl} title={`دانلودِ ${a.FileName} (${formatSize(a.FileSize)})`}>{a.FileName}</a>
                                    {a.Description ? <Text type="secondary"> — {a.Description}</Text> : null}
                                    {a.EditedAt && <Text type="secondary">
                                        ویرایش‌شده{a.EditedByName ? ` توسط ${a.EditedByName}` : ''} — {gregorianToJalaliDateTimeDisplay(a.EditedAt)}
                                    </Text>}
                                </div>
                            ))}
                        </div>
                    ) : null}
                </div>
            ),
        },
        ...(isPersonMode
            ? [{
                  title: 'طرف‌حساب',
                  key: 'party',
                  sorter: (a: Interaction, b: Interaction) => compareGridValues(a.PartyName, b.PartyName),
                  width: 170,
                  render: (_: unknown, r: Interaction) => (r.PartyID !== null ? <Text>{r.PartyName || '—'}</Text> : <Text type="secondary">مستقیم (بدونِ طرف‌حساب)</Text>),
              }]
            : []),
        {
            title: 'پروژه',
            key: 'project',
            sorter: (a, b) => compareGridValues(a.ProjectTitle, b.ProjectTitle),
            width: 160,
            render: (_, r) => r.ProjectTitle ? <Text>{r.ProjectTitle}</Text> : <Text type="secondary">—</Text>,
        },
        { title: 'توضیحات', dataIndex: 'Description', key: 'Description', render: (v) => v || <Text type="secondary">—</Text> },
        { title: 'نتیجه', dataIndex: 'Outcome', key: 'Outcome', render: (v) => v || <Text type="secondary">—</Text> },
        {
            title: 'عملیات',
            key: 'actions',
            width: 220,
            align: 'center',
            render: (_, r) => {
                if (!canManage) return canDelete ? <CrmDeleteButton entity="interaction" id={r.InteractionID} label="تعامل" onDone={(ok, msg) => { notify(ok ? 'success' : 'error', msg); if (ok) reload(); }} /> : null;
                const active = toBool(r.IsActive);
                const planned = r.Status === 'PLANNED' && r.InteractionType !== 'NOTE';
                return (
                    <Space size={0}>
                        {planned ? (
                            <>
                                <Confirmation title="انجام شد؟" onConfirm={() => changeStatus(r, 'DONE')} okText="بله" cancelText="خیر">
                                    <Tooltip title="انجام شد"><Button type="text" size="small" style={{ color: '#16a34a' }} loading={busyId === r.InteractionID} icon={<CheckOutlined />} /></Tooltip>
                                </Confirmation>
                                <Confirmation title="لغو شود؟" onConfirm={() => changeStatus(r, 'CANCELED')} okText="بله" cancelText="خیر">
                                    <Tooltip title="لغو"><Button type="text" size="small" danger icon={<CloseOutlined />} /></Tooltip>
                                </Confirmation>
                            </>
                        ) : null}
                        {r.InteractionType !== 'NOTE' ? (
                            <Tooltip title="پیگیریِ جدید"><Button type="text" size="small" icon={<RedoOutlined />} onClick={() => openFollowUpOf(r)} /></Tooltip>
                        ) : null}
                        <Tooltip title="ویرایش"><Button type="text" size="small" icon={<EditOutlined />} onClick={() => openEdit(r)} /></Tooltip>
                        <Confirmation title={active ? 'غیرفعال‌کردنِ تعامل' : 'فعال‌کردنِ تعامل'} onConfirm={() => toggleActive(r)} okText="بله" cancelText="خیر">
                            <Button type="text" size="small" danger={active} icon={active ? <StopOutlined /> : <CheckCircleOutlined />} />
                        </Confirmation>
                        {canDelete ? <CrmDeleteButton entity="interaction" id={r.InteractionID} label="تعامل" onDone={(ok, msg) => { notify(ok ? 'success' : 'error', msg); if (ok) reload(); }} /> : null}
                    </Space>
                );
            },
        },
    ];

    const draftTypeCode = codeByTypeId(draft.interactionTypeId);

    return (
        <div>
            <style>{`
                .crm-int-attach { width: 100%; max-width: 720px; }
                .crm-int-attach-row {
                    display: flex; align-items: center; gap: 8px; min-width: 0;
                    padding: 4px 8px; margin-bottom: 4px; border: 1px solid #f0f0f0; border-radius: 6px; background: #fafafa;
                }
                .crm-int-attach-row.is-removed .crm-int-attach-name { text-decoration: line-through; color: #bfbfbf; }
                .crm-int-attach-name { flex: 0 1 auto; min-width: 0; max-width: 45%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
                .crm-int-attach-size { flex: none; font-size: 12px; }
                .crm-int-attach-desc { flex: 1 1 auto; min-width: 0; font-size: 12px; }
                .crm-int-attach-input { flex: 1 1 160px; min-width: 0; }
                .crm-int-attach-list { margin-top: 4px; }
                .crm-int-attach-item { font-size: 12px; overflow-wrap: anywhere; }
                .crm-int-attach-item .anticon { margin-left: 4px; color: #8c8c8c; }
                @media (max-width: 575px) {
                    .crm-int-attach-row { flex-wrap: wrap; }
                    .crm-int-attach-name { max-width: calc(100% - 90px); }
                    .crm-int-attach-input { flex-basis: 100%; }
                }
            `}</style>
            {partyId && canManage ? (
                <PartyTabActions style={{ marginBottom: 12 }}>
                    <Button type="primary" icon={<PlusOutlined />} onClick={openCreate}>تعاملِ جدید</Button>
                </PartyTabActions>
            ) : null}
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: 12, gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                <Space wrap align="end">
                    <div>
                        <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>نوع تعامل</Text>
                        <Select
                            allowClear
                            style={{ width: 180 }}
                            placeholder="همهٔ انواع"
                            value={typeFilter ?? undefined}
                            onChange={(v) => setTypeFilter(v ?? null)}
                            options={(interactionTypes || []).map((t) => ({ value: t.InteractionTypeID, label: t.DisplayName }))}
                        />
                    </div>
                    <div>
                        <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>پروژه</Text>
                        <Select
                            allowClear
                            showSearch
                            style={{ width: 200 }}
                            placeholder="همهٔ پروژه‌ها"
                            value={projectFilter ?? undefined}
                            onChange={(v) => setProjectFilter(v ?? null)}
                            options={projectFilterOptions.map((p) => ({ value: p.ProjectID, label: p.ProjectTitle }))}
                            filterOption={(input, option) => (option?.label as string)?.toLowerCase().includes(input.toLowerCase())}
                            notFoundContent="تعاملی با پروژه ثبت نشده است"
                        />
                    </div>
                    <div>
                        <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>جست‌وجو</Text>
                        <Input
                            allowClear
                            style={{ width: 220 }}
                            placeholder="موضوع، توضیحات یا نتیجه..."
                            value={textFilter}
                            onChange={(e) => setTextFilter(e.target.value)}
                        />
                    </div>
                </Space>
                {!partyId && canManage ? (
                    <Button type="primary" icon={<PlusOutlined />} onClick={openCreate}>تعاملِ جدید</Button>
                ) : null}
            </div>

            {formOpen ? (
                <Space direction="vertical" style={{ width: '100%', marginBottom: 16 }} size={12}>
                    {error ? <Alert type="error" showIcon message={error} style={{ borderRadius: 8 }} /> : null}
                    {!hasRelations ? <Alert type="warning" showIcon message={noRelationMessage} /> : null}
                    {draft.followUpOfSubject ? (
                        <Space wrap>
                            <Text type="secondary">پیگیریِ تعاملِ: {draft.followUpOfSubject}</Text>
                            {followUpOrigin?.PersonName && <Text type="secondary">{formatCrmPersonName(followUpOrigin.PersonName, followUpOrigin.PersonTitleName)}</Text>}
                            {isEdit && followUpOrigin?.PartyID != null && followUpOrigin.PartyID !== formPartyId ? (
                                <Button size="small" disabled={saving}
                                    onClick={() => setDraft(d => ({ ...d, followUpOfId: null, followUpOfSubject: null }))}>
                                    جدا کردن از تعامل مبدأ
                                </Button>
                            ) : null}
                        </Space>
                    ) : null}
                    <Space style={{ width: '100%' }} wrap align="start">
                        <div>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>نوع</Text>
                            <Select
                                style={{ width: 160 }}
                                disabled={isEdit || draft.followUpOfId !== null}
                                value={draft.interactionTypeId ?? undefined}
                                onChange={onTypeChange}
                                options={(interactionTypes || []).map((t) => ({ value: t.InteractionTypeID, label: t.DisplayName }))}
                            />
                        </div>
                        {isPersonMode ? (
                            <div>
                                <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>طرف‌حساب <Text type="danger">*</Text></Text>
                                <PartyAutocomplete<number>
                                    aria-label="طرف‌حساب مرتبط با مخاطب"
                                    aria-required
                                    searchUrl={`/crm/persons/${personId}/party-options`}
                                    selectedOptions={items.filter(item => Number(item.PartyID) === draft.partyId && item.PartyName)
                                        .map(item => ({ value: Number(item.PartyID), label: item.PartyName! }))}
                                    style={{ width: 210 }}
                                    disabled={saving || !hasRelations || (!isEdit && followUpOrigin?.PartyID != null)}
                                    value={draft.partyId ?? undefined}
                                    onChange={(v) => {
                                        setDraft(d => ({ ...d, partyId: v ?? null }));
                                        if (draft.linkedToProject) void loadPartyProjects(v ?? null);
                                    }}
                                />
                            </div>
                        ) : (
                            <div>
                                <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>فرد مرتبط <Text type="danger">*</Text></Text>
                                <PartyAutocomplete<number>
                                    aria-label="فرد مرتبط با طرف‌حساب"
                                    aria-required
                                    searchUrl={`/crm/parties/${partyId}/related-person-options`}
                                    entityLabel="فرد مرتبط"
                                    style={{ width: 190 }}
                                    placeholder="جست‌وجوی فرد مرتبط"
                                    disabled={saving || !hasRelations}
                                    value={draft.personId ?? undefined}
                                    onChange={(v) => setDraft((d) => ({ ...d, personId: v ?? null }))}
                                    selectedOptions={relatedPersons.map(p => ({ value: Number(p.PersonID), label: p.DisplayName }))}
                                />
                            </div>
                        )}
                        <div>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>موضوع</Text>
                            <Input style={{ width: 240 }} value={draft.subject} onChange={(e) => setDraft((d) => ({ ...d, subject: e.target.value }))} />
                        </div>
                        <div>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>تاریخ</Text>
                            <PersianDateInput size="middle" value={draft.date} onChange={(v) => setDraft((d) => ({ ...d, date: v }))} />
                        </div>
                        <div>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>ساعت</Text>
                            {renderTimeField('ساعت تعامل', draft.time, (time) => setDraft((d) => ({ ...d, time })))}
                        </div>
                        {!isEdit && (draftTypeCode === 'CALL' || draftTypeCode === 'MEETING') ? (
                            <div>
                                <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>وضعیت</Text>
                                <Select
                                    style={{ width: 150 }}
                                    value={draft.status}
                                    onChange={(v) => setDraft((d) => ({ ...d, status: v }))}
                                    options={[{ value: 'DONE', label: 'انجام‌شده' }, { value: 'PLANNED', label: 'برنامه‌ریزی‌شده' }]}
                                />
                            </div>
                        ) : null}
                        <div>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>مسئول</Text>
                            <Select
                                allowClear
                                showSearch
                                style={{ width: 180 }}
                                placeholder="پیش‌فرض: خودِ من"
                                value={draft.ownerUserId ?? undefined}
                                onChange={(v) => setDraft((d) => ({ ...d, ownerUserId: v ?? null }))}
                                options={(users || []).map((u) => ({ value: u.UserID, label: u.FullName }))}
                                filterOption={(input, option) => (option?.label as string)?.includes(input)}
                            />
                        </div>
                    </Space>

                    {formPartyId !== null ? (
                    <div>
                        <Checkbox
                            checked={draft.linkedToProject}
                            onChange={(e) => {
                                const checked = e.target.checked;
                                if (checked) {
                                    loadPartyProjects(formPartyId);
                                    setDraft((d) => ({ ...d, linkedToProject: true }));
                                } else {
                                    setDraft((d) => ({ ...d, linkedToProject: false, projectId: null }));
                                }
                            }}
                        >
                            مرتبط با پروژه
                        </Checkbox>
                        {draft.linkedToProject ? (
                            <div style={{ marginTop: 8 }}>
                                <Select
                                    allowClear
                                    showSearch
                                    loading={partyProjectsLoading}
                                    style={{ width: 280 }}
                                    placeholder="پروژه را انتخاب کنید"
                                    value={draft.projectId ?? undefined}
                                    onChange={(v) => setDraft((d) => ({ ...d, projectId: v ?? null }))}
                                    options={formProjectOptions.map((p) => ({ value: p.ProjectID, label: p.ProjectTitle }))}
                                    filterOption={(input, option) => (option?.label as string)?.toLowerCase().includes(input.toLowerCase())}
                                    notFoundContent={partyProjectsLoading ? 'در حالِ بارگذاری...' : 'این طرف‌حساب مالک یا پیمانکار فعال هیچ پروژه‌ای نیست'}
                                />
                            </div>
                        ) : null}
                    </div>
                    ) : null}

                    {/* flex به‌جایِ Space تا در موبایل هر فیلد تا عرضِ صفحه کوچک شود (دسکتاپ همان 340px) */}
                    <div style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'flex-start', gap: 8, width: '100%' }}>
                        <div style={{ flex: '0 1 340px', minWidth: 0 }}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>توضیحات</Text>
                            <Input.TextArea rows={2} style={{ width: '100%' }} value={draft.description} onChange={(e) => setDraft((d) => ({ ...d, description: e.target.value }))} />
                        </div>
                        {draftTypeCode !== 'NOTE' ? (
                            <div style={{ flex: '0 1 340px', minWidth: 0 }}>
                                <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>نتیجه</Text>
                                <Input.TextArea rows={2} style={{ width: '100%' }} value={draft.outcome} onChange={(e) => setDraft((d) => ({ ...d, outcome: e.target.value }))} />
                            </div>
                        ) : null}
                    </div>

                    <div className="crm-int-attach">
                        <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>پیوست‌ها</Text>
                        <AttachmentQueue items={pending} onChange={setPending} onError={setError}
                            validateFile={checkAttachment} maxFiles={ATTACH_MAX_FILES} maxDescription={ATTACH_MAX_DESCRIPTION} disabled={saving} />
                        {newestFirst(existing, (a) => a.Date_InsertFirst, (a) => a.InteractionAttachmentID).map((a) => {
                            const removed = removedIds.includes(a.InteractionAttachmentID);
                            return (
                                <div key={a.InteractionAttachmentID} className={`crm-int-attach-row${removed ? ' is-removed' : ''}`}>
                                    <PaperClipOutlined />
                                    <a href={a.DownloadUrl} className="crm-int-attach-name" title={a.FileName}>{a.FileName}</a>
                                    <Text type="secondary" className="crm-int-attach-size">{formatSize(a.FileSize)}</Text>
                                    <Input size="small" className="crm-int-attach-input" aria-label="توضیح پیوست"
                                        maxLength={ATTACH_MAX_DESCRIPTION} disabled={saving || removed}
                                        value={attachmentDescriptions[a.InteractionAttachmentID] ?? a.Description ?? ''}
                                        onChange={(e) => setAttachmentDescriptions((values) => ({ ...values, [a.InteractionAttachmentID]: e.target.value }))} />
                                    {a.EditedAt && <Text type="secondary">
                                        ویرایش‌شده{a.EditedByName ? ` توسط ${a.EditedByName}` : ''} — {gregorianToJalaliDateTimeDisplay(a.EditedAt)}
                                    </Text>}
                                    {removed ? (
                                        <Tooltip title="بازگرداندن">
                                            <Button type="text" size="small" icon={<UndoOutlined />} disabled={saving} onClick={() => setRemovedIds((ids) => ids.filter((x) => x !== a.InteractionAttachmentID))} />
                                        </Tooltip>
                                    ) : canDeleteAttachments && (
                                        <Tooltip title="حذفِ پیوست (با ذخیره اعمال می‌شود)">
                                            <Button type="text" size="small" danger icon={<DeleteOutlined />} disabled={saving} onClick={async () => {
                                                if (await askConfirmation({ title: 'حذف پیوست', content: a.FileName, okText: 'حذف پس از ذخیره', cancelText: 'انصراف' })) {
                                                    setRemovedIds((ids) => [...ids, a.InteractionAttachmentID]);
                                                }
                                            }} />
                                        </Tooltip>
                                    )}
                                </div>
                            );
                        })}
                        <Text type="secondary" style={{ display: 'block', fontSize: 12, marginTop: 4 }}>
                            هر فایل حداکثر ۱۰ مگابایت، در هر بار حداکثر ۱۰ فایل؛ فایل‌هایِ اجرایی/اسکریپتی مجاز نیستند. تغییراتِ پیوست با «ذخیره» اعمال می‌شود.
                        </Text>
                    </div>

                    {!isEdit && (draftTypeCode === 'CALL' || draftTypeCode === 'MEETING') ? (
                        <div>
                            <Checkbox checked={followUp.enabled} onChange={(e) => setFollowUp((f) => ({ ...f, enabled: e.target.checked }))}>
                                ایجادِ پیگیریِ بعدی
                            </Checkbox>
                            {followUp.enabled ? (
                                <Space style={{ marginTop: 8 }} wrap>
                                    <Input placeholder="موضوعِ پیگیری" style={{ width: 240 }} value={followUp.subject} onChange={(e) => setFollowUp((f) => ({ ...f, subject: e.target.value }))} />
                                    <PersianDateInput size="middle" value={followUp.date} onChange={(v) => setFollowUp((f) => ({ ...f, date: v }))} />
                                    {renderTimeField('ساعت پیگیری', followUp.time, (time) => setFollowUp((f) => ({ ...f, time })))}
                                    <Input.TextArea aria-label="توضیحات پیگیری" placeholder="توضیحات پیگیری" autoSize={{ minRows: 1, maxRows: 4 }} value={followUp.description} onChange={(e) => setFollowUp((f) => ({ ...f, description: e.target.value }))} />
                                </Space>
                            ) : null}
                        </div>
                    ) : null}

                    <Space style={{ justifyContent: 'flex-end', width: '100%' }}>
                        <Button icon={<CloseOutlined />} onClick={() => setFormOpen(false)} disabled={saving}>انصراف</Button>
                        <Button type="primary" icon={<SaveOutlined />} loading={saving} disabled={!hasRelations} onClick={handleSave}>ذخیره</Button>
                    </Space>
                </Space>
            ) : null}

            {linkedInteraction !== null && (
                <Button type="link" onClick={() => setLinkedInteraction(null)}>نمایش همهٔ تعاملات</Button>
            )}
            <PreferenceTable gridKey={isPersonMode ? 'crm.persons.interactions' : 'crm.parties.interactions'} rowKey="InteractionID" columns={columns} dataSource={newestFirst(linkedInteraction === null ? shown : shown.filter((row) => Number(row.InteractionID) === linkedInteraction), (i) => i.InteractionDate, (i) => i.InteractionID)} pagination={false} scroll={{ x: true }} locale={{ emptyText: <Empty description={linkedInteraction === null ? 'تعاملی ثبت نشده است' : 'تعامل موردنظر یافت نشد.'} /> }} />

            <NotificationModal open={notification.open} type={notification.type} message={notification.message} onClose={() => setNotification((p) => ({ ...p, open: false }))} />
        </div>
    );
}
