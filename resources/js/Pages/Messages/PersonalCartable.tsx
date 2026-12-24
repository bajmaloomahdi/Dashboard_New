import { useEffect, useRef, useState } from 'react';
import { Badge, Button, Card, Checkbox, Input, Space, Tabs, Tag, Typography } from 'antd';
import type { TableProps } from 'antd';
import { EyeOutlined, InboxOutlined, PlusOutlined, ReloadOutlined } from '@ant-design/icons';
import { Head, Link, router } from '@inertiajs/react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import PreferenceTable from '../../Components/PreferenceTable';
import { FilterHeader, filterHeaderCss, MultiSelectFilterInput } from '../../Components/Crm/tableFilters';
import { MessageChangeTag, MessageContentIndicators, SeenCountTag } from '../../Components/MessageReadBadges';
import { useMessageUnread } from '../../Utils/useMessageUnread';
import { WILL_NOT_DO_STATUS } from '../../Utils/taskStatus';

const categories = { task: 'وظیفه‌ها', workflow: 'وظیفه‌های فرایندی', info: 'پیام‌های اطلاع‌رسانی' } as const;
const paths = { inbox: '/messages', sent: '/messages/sent', archive: '/messages/archive' } as const;
const labels = { inbox: 'وارده', sent: 'صادره', archive: 'آرشیو' } as const;
type Mode = keyof typeof paths;
type Category = keyof typeof categories;
type Sort = 'date' | 'template' | 'subject' | 'priority';
type Facet = 'templates' | 'statuses' | 'priorities';
type Choice = { value: string | number; label: string };
type Filters = Partial<Record<Facet, (string | number)[]>> & {
    search?: string; open?: boolean | number; sort?: Sort; ascending?: boolean | number;
};
type Message = {
    MessageID: number; Subject: string; MessageNumber?: string; CreateDate: string; DueDate?: string;
    SenderName: string; TemplateName?: string; PriorityName?: string; MessageStatusName?: string;
    IsRead: boolean; HasUnread: boolean; HasAttachment: boolean; HasDescription: boolean; CanAct: boolean;
    IsCopy: boolean; Recipients?: { Name: string; SeenAt?: string }[];
};
type Props = {
    mode: Mode; category: Category; messages: Message[]; filters: Filters; counts: { Category: Category; Total: number }[];
    total: number; page: number; size: number; templates: Choice[]; statuses: Choice[]; priorities: Choice[];
};
type PendingVisit = { key: string; timer?: number; cancel?: () => void };
const digits = new Intl.NumberFormat('fa-IR');
const dates = new Intl.DateTimeFormat('fa-IR', { dateStyle: 'medium', timeStyle: 'short' });
function date(value: string) {
    const d = new Date(value);
    return Number.isNaN(d.getTime()) ? '—' : dates.format(d);
}

export default function PersonalCartable(props: Props) {
    return <MainLayout>
        <Head title={props.mode === 'archive' ? 'آرشیو پیام‌ها' : 'کارتابل'} />
        <PageHeader title={props.mode === 'archive' ? 'آرشیو پیام‌ها' : 'کارتابل'} icon={<InboxOutlined />} />
        <CartableGrid key={props.mode + ':' + props.category} {...props} />
    </MainLayout>;
}

function CartableGrid(props: Props) {
    const { mode, category, filters, counts, messages, page, size, total } = props;
    const unread = useMessageUnread();
    const [draft, setDraft] = useState(filters);
    const [loading, setLoading] = useState(false);
    const pending = useRef<PendingVisit | null>(null);
    const applied = useRef('');
    const toQuery = (next: Filters, nextCategory: Category, nextPage: number, nextSize: number) => ({
        category: nextCategory, page: nextPage, size: nextSize, search: next.search?.trim() || undefined,
        templates: next.templates?.length ? next.templates : undefined,
        statuses: next.statuses?.length ? next.statuses : undefined,
        priorities: next.priorities?.length ? next.priorities : undefined,
        sort: next.sort ?? 'date', ascending: Number(!!next.ascending),
        open: Number(!!next.open),
    });

    useEffect(() => () => {
        if (pending.current?.timer !== undefined) window.clearTimeout(pending.current.timer);
        pending.current?.cancel?.();
        pending.current = null;
    }, []);

    function visit(nextMode: Mode, nextCategory: Category, next: Filters, nextPage = 1, nextSize = size, delay = 0, force = false) {
        const query = toQuery(next, nextCategory, nextPage, nextSize);
        const key = paths[nextMode] + JSON.stringify(query);
        if (!force && pending.current?.key === key) return;
        const previous = pending.current;
        pending.current = null;
        if (previous?.timer !== undefined) window.clearTimeout(previous.timer);
        previous?.cancel?.();
        const current = paths[mode] + JSON.stringify(toQuery(filters, category, page, size));
        if (!force && (current === key || applied.current === key)) {
            setLoading(false);
            return;
        }
        const request: PendingVisit = { key };
        pending.current = request;
        const send = () => router.get(paths[nextMode], query, {
            preserveScroll: true, preserveState: true, replace: mode === nextMode,
            onCancelToken: token => { request.cancel = () => token.cancel(); },
            onStart: () => setLoading(true),
            onSuccess: () => { if (pending.current === request) applied.current = key; },
            onFinish: () => {
                if (pending.current !== request) return;
                pending.current = null;
                setLoading(false);
            },
        });
        if (delay) request.timer = window.setTimeout(send, delay);
        else send();
    }

    function change(next: Filters, delay = 0) {
        setDraft(next);
        visit(mode, category, next, 1, size, delay);
    }

    function facet(name: Facet, label: string) {
        return <FilterHeader label={label}>
            <MultiSelectFilterInput label={label} value={draft[name]?.map(String) ?? []}
                options={props[name].map(item => ({ label: item.label, value: String(item.value) }))}
                onChange={values => change({ ...draft, [name]: values })} />
        </FilterHeader>;
    }

    const order = (field: Sort) => filters.sort === field || (!filters.sort && field === 'date')
        ? (filters.ascending ? 'ascend' : 'descend') as ('ascend' | 'descend') : null;
    const columns: TableProps<Message>['columns'] = [
        { key: 'MessageNumber', dataIndex: 'MessageNumber', title: 'شماره', width: 122, sorter: false },
        { key: 'subject', dataIndex: 'Subject', title: 'موضوع', sorter: true, sortOrder: order('subject'),
            render: (subject, row) => <Space wrap size={6}>
                <Link href={'/messages/' + row.MessageID}>{subject}</Link>
                {row.IsCopy ? <Tag>رونوشت</Tag> : null}
                <MessageContentIndicators record={row} />
            </Space> },
        { key: 'SenderName', dataIndex: 'SenderName', title: 'فرستنده', width: 148, sorter: false },
        { key: 'CreateDate', dataIndex: 'CreateDate', title: 'تاریخ ارسال', width: 153, sorter: true, sortOrder: order('date'), render: date },
        { key: 'PriorityName', dataIndex: 'PriorityName', title: facet('priorities', 'اولویت'), width: 126, sorter: true, sortOrder: order('priority') },
        { key: 'MessageStatusName', title: facet('statuses', 'وضعیت'), width: 130, sorter: false,
            render: (_, row) => <Space wrap size={4}>
                {category === 'task' && row.MessageStatusName === WILL_NOT_DO_STATUS
                    ? <Tag>{row.MessageStatusName}</Tag>
                    : row.MessageStatusName ?? '—'}
                {row.CanAct ? <Tag color="processing">قابل اقدام</Tag> : null}
            </Space> },
        { key: 'actions', title: 'جزئیات', width: 75, align: 'center', sorter: false,
            render: (_, row) => <Link href={'/messages/' + row.MessageID} aria-label="مشاهده جزئیات"><EyeOutlined /></Link> },
    ];
    if (category === 'workflow') columns.splice(2, 0, {
        key: 'TemplateName', dataIndex: 'TemplateName', title: facet('templates', 'نام قالب پیام'), width: 170,
        sorter: true, sortOrder: order('template'), render: value => value ?? 'قالب ثبت نشده',
    });
    if (mode === 'sent') columns.splice(columns.findIndex(column => column.key === 'SenderName'), 1, {
        key: 'Recipients', title: 'گیرندگان و رسید مشاهده', width: 210, sorter: false,
        render: (_, row) => <Space direction="vertical" size={2}>
            <Typography.Text>{row.Recipients?.map(person => person.Name).join('، ') || '—'}</Typography.Text>
            <SeenCountTag seen={row.Recipients?.filter(person => person.SeenAt).length} total={row.Recipients?.length} />
        </Space>,
    });
    else columns.splice(columns.length - 1, 0, {
        key: 'read-status', title: 'مشاهده', width: 124, sorter: false,
        render: (_, row) => <MessageChangeTag record={row} />,
    });

    const onTableChange: NonNullable<TableProps<Message>['onChange']> = (pagination, _filters, result, extra) => {
        const sorter = Array.isArray(result) ? result[0] : result;
        const sorts: Record<string, Sort> = { TemplateName: 'template', subject: 'subject', PriorityName: 'priority', CreateDate: 'date' };
        const sorted = sorter?.order && sorter.columnKey ? sorts[String(sorter.columnKey)] : undefined;
        const next = extra.action === 'sort' ? { ...draft, sort: sorted ?? 'date', ascending: sorter?.order === 'ascend' } : draft;
        setDraft(next);
        visit(mode, category, next, extra.action === 'sort' || pagination.pageSize !== size ? 1 : pagination.current, pagination.pageSize);
    };

    return <Card>
        <style>{filterHeaderCss}</style>
        <Tabs activeKey={mode} items={(Object.keys(paths) as Mode[]).map(key => ({
            key, label: <Space size={6}>{labels[key]}{key === 'inbox' && unread.total > 0 && <Badge count={digits.format(unread.total)} />}</Space>,
        }))}
            onChange={key => visit(key as Mode, 'task', {})} />
        <Tabs activeKey={category} items={(Object.keys(categories) as Category[]).map(key => {
            const count = mode === 'inbox' ? unread.byCategory[key] : Number(counts.find(item => item.Category === key)?.Total ?? 0);
            return { key, label: <Space size={6}>{categories[key]}
                {count > 0 && <Badge count={digits.format(count)} color="var(--ant-color-primary, #1677ff)" />}
            </Space> };
        })} onChange={key => visit(mode, key as Category, {})} />
        <PreferenceTable<Message> gridKey={'messages.' + mode} rowKey="MessageID" columns={columns} dataSource={messages}
            loading={loading} onChange={onTableChange} scroll={{ x: 'max-content' }}
            pagination={{ current: page, pageSize: size, total, showSizeChanger: true, pageSizeOptions: [10, 20, 50, 100],
                showTotal: count => digits.format(count) + ' پیام' }}
            toolbar={<Space wrap>
                <Input allowClear value={draft.search ?? ''} aria-label="جست‌وجوی عنوان یا شماره" placeholder="جست‌وجوی عنوان یا شماره"
                    maxLength={200} onChange={event => change({ ...draft, search: event.target.value }, event.target.value.trim() ? 300 : 0)} />
                <Button onClick={() => change({})}>پاک کردن فیلترها</Button>
                <Button icon={<ReloadOutlined />} aria-label="تازه‌سازی" onClick={() => visit(mode, category, draft, page, size, 0, true)} />
                {mode === 'archive' ? <Checkbox checked={!!draft.open} onChange={event => change({ ...draft, open: event.target.checked })}>
                    فقط وظیفه‌های قابل اقدام
                </Checkbox> : null}
                <Link href="/messages/create"><Button type="primary" icon={<PlusOutlined />}>ارسال پیام</Button></Link>
            </Space>} />
    </Card>;
}
