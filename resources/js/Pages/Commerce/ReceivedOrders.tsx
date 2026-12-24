import { CloseOutlined, FileTextOutlined, FilterOutlined, ReloadOutlined } from '@ant-design/icons';
import { Head, router } from '@inertiajs/react';
import { Alert, Button, Card, Popover, Space, theme, Typography, type TableColumnsType } from 'antd';
import { useEffect, useRef, useState, type CSSProperties } from 'react';
import { FilterHeader, filterHeaderCss, MultiSelectFilterInput, TextFilterInput } from '../../Components/Crm/tableFilters';
import { applyGridColumnSettings, useGridColumnSettings } from '../../Components/GridColumnSettings';
import GridTable from '../../Components/GridTable';
import { GridThemeBoundary, GridThemeButton } from '../../Components/GridTheme';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import PersianDateInput from '../../Components/PersianDateInput';
import PartyAutocomplete from '../../Components/PartyAutocomplete';
import { gregorianToJalaliDisplay, toEnglishDigits } from '../../Utils/jalali';
import type { OrderCalculation } from '../../Visitor/OrderBreakdown';
import { orderStatusLabels, type OrderStatus } from '../../Visitor/orderStatus';
import { digits } from '../Shop/ShopLayout';
import ReceivedOrderDetails, { OrderStatusTag } from './ReceivedOrderDetails';

export type IncomingOrder = {
    OrderID: string; CreatedAt: string; CustomerName: string; CustomerCode: string; OperationalSellerName: string;
    SupplierName: string; BrandName: string; MarketerName: string | null; Channel: string; Payment: string;
    ItemCount: number; GrossRial: string | null; DiscountRial: string | null; PayableRial: string;
    Status: OrderStatus; Notes?: string; details: OrderCalculation;
};
type Filters = { order?: string; from?: string; through?: string; status?: string; statuses?: string[]; page?: number; size?: number;
    sort?: string; direction?: string; [name: string]: string | string[] | number | undefined };
type SelectOption = { value: string; label: string };
type DateFilter = 'from' | 'through';
type GridVisit = { key: string; timer?: number; cancel?: () => void };
type GridProps = {
    orders: IncomingOrder[]; total: number; page: number; pageSize: number; filters: Filters; options: Record<string, SelectOption[]>;
};
const channel: Record<string, string> = { SHOP: 'مشتری', MARKETER: 'بازاریاب' };
const payment: Record<string, string> = { CASH: 'نقدی', NON_CASH: 'غیرنقدی' };
const amount = (value: string | null) => value === null ? '—' : digits.format(BigInt(value));
const date = (value: string) => [gregorianToJalaliDisplay(value), value.match(/\d{2}:\d{2}/)?.[0]].filter(Boolean).join(' · ');
const pagePath = '/commerce/received-orders';
const defaultHidden = ['CustomerCode', 'SupplierName', 'MarketerName', 'Channel', 'GrossRial', 'DiscountRial', 'Payment'];
const channelOptions = Object.entries(channel).map(([value, label]) => ({ value, label }));
const statusOptions = Object.entries(orderStatusLabels).map(([value, label]) => ({ value, label }));
const textFilterDelay = 300;

function queryParams(filters: Filters) {
    const params: Filters = {
        ...filters,
        statuses: filters.statuses ?? (filters.status ? [filters.status] : undefined),
        status: undefined,
        order: toEnglishDigits(filters.order ?? '').trim(),
        page: filters.page ?? 1,
        size: filters.size ?? 25,
        sort: filters.sort ?? 'order',
        direction: filters.direction ?? 'desc',
    };
    const query: Record<string, string | number | string[]> = {};
    for (const name of Object.keys(params).sort()) {
        const value = params[name];
        if (value != null && value !== '' && (!Array.isArray(value) || value.length)) {
            query[name] = Array.isArray(value) ? [...value].sort() : value;
        }
    }
    return query;
}

function cancelVisit(visit: GridVisit | undefined) {
    window.clearTimeout(visit?.timer);
    visit?.cancel?.();
}
const gridCss = `
    .received-grid-toolbar { display: flex; flex-wrap: wrap; align-items: flex-end; justify-content: space-between; gap: 12px; }
    .received-grid-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
    .received-grid-fields { display: flex; flex-wrap: wrap; align-items: flex-end; gap: 10px; }
    .received-grid-field { display: grid; gap: 4px; min-width: 144px; }
    .received-grid-date { width: 178px; }
    .received-grid-date .ant-space-compact > div { min-width: 0; }
    .received-grid .ant-table-column-title { min-width: 0; }
    .received-grid .ant-spin-nested-loading .ant-spin-spinning,
    .received-grid .ant-spin-nested-loading .ant-spin-container::after { pointer-events: none; }
    .received-grid .ant-table-thead { pointer-events: auto; user-select: auto; }
    .received-grid .xl-filter-head { min-width: 0; }
    .received-grid .ant-table-cell { overflow-wrap: anywhere; }
    .received-grid-number { white-space: nowrap; font-variant-numeric: tabular-nums; }
    .received-grid .rmdp-wrapper, .received-grid .rmdp-month-picker, .received-grid .rmdp-year-picker {
        background: var(--received-calendar-bg);
    }
    .received-grid .rmdp-header-values, .received-grid .rmdp-day:not(.rmdp-disabled) { color: var(--received-calendar-fg); }
    .received-grid .rmdp-day-hidden { color: transparent !important; }
    .received-grid .rmdp-arrow-container:hover { background-color: var(--received-calendar-accent); }
    @media (max-width: 575px) {
        .received-grid-fields { width: 100%; }
        .received-grid-field { flex: 1 1 144px; min-width: 0; }
    }
`;

export default function ReceivedOrders(props: GridProps) {
    return <MainLayout>
        <Head title="سفارش‌های دریافتی" />
        <PageHeader title="سفارش‌های دریافتی" icon={<FileTextOutlined />} />
        <GridThemeBoundary><ReceivedOrderGrid {...props} /></GridThemeBoundary>
    </MainLayout>;
}

function ReceivedOrderGrid({ orders, total, page, pageSize, filters, options }: GridProps) {
    const { token } = theme.useToken();
    const [selected, setSelected] = useState<string>();
    const [draft, setDraft] = useState<Filters>(() => ({
        ...filters,
        statuses: filters.statuses ?? (filters.status ? [filters.status] : undefined),
        status: undefined,
    }));
    const [invalidDates, setInvalidDates] = useState({ from: false, through: false });
    const [dateRevision, setDateRevision] = useState({ from: 0, through: 0 });
    const [loading, setLoading] = useState(false);
    const activeVisit = useRef<GridVisit | undefined>(undefined);
    useEffect(() => () => {
        const previous = activeVisit.current;
        activeVisit.current = undefined;
        cancelVisit(previous);
    }, []);
    const dateError = invalidDates.from || invalidDates.through ? 'تاریخ شمسی را کامل و معتبر وارد کنید.'
        : draft.from && draft.through && draft.from > draft.through ? 'تاریخ پایان باید برابر یا بعد از تاریخ شروع باشد.' : null;

    function validFilterDates(next: Filters, invalid = invalidDates) {
        if (invalid.from || invalid.through || (next.from && next.through && next.from > next.through)) {
            return { ...next, from: filters.from, through: filters.through };
        }
        return next;
    }
    function changeFilters(next: Filters, delay = 0) {
        visit({ ...next, page: 1, size: pageSize, sort: filters.sort, direction: filters.direction }, delay);
    }
    function edit(name: string, value: string | string[] | undefined, delay = 0) {
        const next = { ...draft, [name]: value };
        setDraft(next);
        changeFilters(validFilterDates(next), delay);
    }
    function visit(next: Filters, delay = 0, reload = false) {
        const params = queryParams(next);
        const key = JSON.stringify(params);
        const previous = activeVisit.current;
        if (previous?.key === key && !reload) return;

        // Cancel before the debounce so a response to an earlier edit cannot replace the results.
        activeVisit.current = undefined;
        cancelVisit(previous);
        if (!reload && key === JSON.stringify(queryParams(filters))) {
            setLoading(false);
            return;
        }

        const request: GridVisit = { key };
        activeVisit.current = request;
        const send = () => {
            request.timer = undefined;
            router.get(pagePath, params, {
                preserveState: true, preserveScroll: true, replace: true,
                onCancelToken: token => { request.cancel = () => token.cancel(); },
                onStart: () => setLoading(true),
                onFinish: () => {
                    if (activeVisit.current !== request) return;
                    activeVisit.current = undefined;
                    setLoading(false);
                },
            });
        };
        if (delay) {
            setLoading(false);
            request.timer = window.setTimeout(send, delay);
        } else {
            send();
        }
    }
    function changeDate(field: DateFilter, value: string | undefined) {
        const next = { ...draft, [field]: value };
        const invalid = { ...invalidDates, [field]: false };
        setDraft(next);
        setInvalidDates(invalid);
        changeFilters(validFilterDates(next, invalid));
    }
    function dateField(field: DateFilter, label: string) {
        const id = 'received-orders-' + field;
        return <div className="received-grid-field received-grid-date">
            <Typography.Text type="secondary"><label htmlFor={id}>{label}</label></Typography.Text>
            <Space.Compact block>
                <PersianDateInput key={dateRevision[field]} id={id} size="middle" value={draft[field] ?? null}
                    placeholder="تاریخ شمسی"
                    onChange={value => changeDate(field, value ?? undefined)}
                    onValidityChange={valid => setInvalidDates(previous => ({ ...previous, [field]: !valid }))} />
                <Button icon={<CloseOutlined />} aria-label={'پاک کردن ' + label} title={'پاک کردن ' + label}
                    disabled={!draft[field] && !invalidDates[field]} onClick={() => {
                        changeDate(field, undefined);
                        setDateRevision(previous => ({ ...previous, [field]: previous[field] + 1 }));
                    }} />
            </Space.Compact>
        </div>;
    }
    function selection(name: string, title: string, choices = options[name] ?? []) {
        const value = draft[name];
        if (['customers', 'sellers', 'agents', 'suppliers'].includes(name)) {
            return <PartyAutocomplete<number[]> aria-label={title} mode="multiple" size="small"
                placeholder={title} maxTagCount="responsive" maxCount={100} style={{ minWidth: 0, width: '100%' }}
                searchUrl={'/commerce/received-orders/party-options?kind=' + name}
                value={Array.isArray(value) ? value.map(Number) : []}
                selectedOptions={choices.map(choice => ({ value: Number(choice.value), label: choice.label }))}
                onChange={values => edit(name, values.map(String))} />;
        }
        return <MultiSelectFilterInput label={title} value={Array.isArray(value) ? value : []}
            options={choices} onChange={values => edit(name, values)} />;
    }
    function header(name: string, title: string, choices?: SelectOption[]) {
        return <FilterHeader label={title}>{selection(name, title, choices)}</FilterHeader>;
    }
    function moneyCell(value: string | null) {
        return <bdi className="received-grid-number">{amount(value)}</bdi>;
    }
    const columns: TableColumnsType<IncomingOrder> = [
        { key: 'order', dataIndex: 'OrderID', width: 112, sorter: true, render: value => <bdi>{value}</bdi>,
            title: <FilterHeader label="شماره سفارش"><TextFilterInput value={draft.order}
                onChange={value => edit('order', value, value.trim() ? textFilterDelay : 0)} /></FilterHeader> },
        { key: 'date', dataIndex: 'CreatedAt', width: 132, sorter: true, title: 'تاریخ و ساعت', render: date },
        { key: 'customer', dataIndex: 'CustomerName', width: 130, sorter: true, title: header('customers', 'مشتری') },
        { key: 'CustomerCode', dataIndex: 'CustomerCode', width: 88, title: 'کد مشتری' },
        { key: 'seller', dataIndex: 'OperationalSellerName', width: 158, sorter: true, title: header('sellers', 'فروشنده') },
        { key: 'SupplierName', dataIndex: 'SupplierName', width: 148, title: header('suppliers', 'تأمین‌کننده'),
            render: (name, row) => name === row.OperationalSellerName ? '—' : name },
        { key: 'BrandName', dataIndex: 'BrandName', width: 115, title: header('brands', 'برندها') },
        { key: 'MarketerName', dataIndex: 'MarketerName', width: 128, title: header('marketers', 'بازاریاب'), render: name => name ?? '—' },
        { key: 'Channel', dataIndex: 'Channel', width: 108, title: header('channels', 'مسیر ثبت', channelOptions),
            render: value => channel[value] ?? value },
        { key: 'ItemCount', dataIndex: 'ItemCount', width: 80, title: 'تعداد اقلام', render: value => digits.format(value) },
        { key: 'GrossRial', dataIndex: 'GrossRial', width: 130, title: 'مبلغ اولیه (ریال)', render: moneyCell },
        { key: 'DiscountRial', dataIndex: 'DiscountRial', width: 115, title: 'تخفیف (ریال)', render: moneyCell },
        { key: 'payable', dataIndex: 'PayableRial', width: 139, sorter: true, title: 'مبلغ نهایی (ریال)', render: moneyCell },
        { key: 'Payment', dataIndex: 'Payment', width: 90, title: 'پرداخت', render: value => payment[value] ?? value },
        { key: 'Status', dataIndex: 'Status', width: 110, title: 'وضعیت', render: value => <OrderStatusTag status={value} /> },
        { key: 'details', title: 'عملیات', width: 84, render: (_, row) =>
            <Button size="small" onClick={() => setSelected(row.OrderID)} aria-label={'جزئیات سفارش ' + row.OrderID}>جزئیات</Button> },
    ];
    const settings = useGridColumnSettings('commerce.received-orders.list', columns.map(column => String(column.key)));
    const visibility = settings.visibility ?? Object.fromEntries(defaultHidden.map(key => [key, false]));
    const visibleColumns = applyGridColumnSettings(columns.map(column => ({
        ...column, sortOrder: column.key === filters.sort ? filters.direction === 'asc' ? 'ascend' as const : 'descend' as const : null,
    })), { ...settings, visibility }).filter(column => !column.hidden);
    const tableWidth = visibleColumns.reduce((width, column) => width + Number(column.width ?? 0), 0);
    const extraFields = [
        { key: 'SupplierName', name: 'suppliers', title: 'تأمین‌کننده' },
        { key: 'MarketerName', name: 'marketers', title: 'بازاریاب' },
        { key: 'Channel', name: 'channels', title: 'مسیر ثبت', choices: channelOptions },
    ].filter(field => visibility[field.key] === false);
    const extraCount = extraFields.filter(field => {
        const values = draft[field.name];
        return Array.isArray(values) && values.length;
    }).length;
    const colors = {
        '--received-calendar-bg': token.colorBgElevated,
        '--received-calendar-fg': token.colorText,
        '--received-calendar-accent': token.colorPrimary,
    } as CSSProperties;

    return <Card className="received-grid" style={colors} styles={{ body: { padding: token.padding } }}>
        <div className="received-grid-toolbar">
            <div className="received-grid-fields">
                {dateField('from', 'از تاریخ')}
                {dateField('through', 'تا تاریخ')}
                <div className="received-grid-field">
                    <Typography.Text type="secondary">وضعیت</Typography.Text>
                    {selection('statuses', 'وضعیت', statusOptions)}
                </div>
                <div className="received-grid-field">
                    <Typography.Text type="secondary">نماینده فروش</Typography.Text>
                    {selection('agents', 'نماینده فروش')}
                </div>
            </div>
            <div className="received-grid-actions">
                {extraFields.length > 0 && <Popover trigger="click" placement="bottomLeft" content={
                    <div className="received-grid-field">
                        {extraFields.map(field => <div key={field.key}>
                            <Typography.Text type="secondary">{field.title}</Typography.Text>
                            {selection(field.name, field.title, field.choices)}
                        </div>)}
                    </div>
                }>
                    <Button icon={<FilterOutlined />}>فیلترهای بیشتر{extraCount > 0 ? ' · ' + digits.format(extraCount) : ''}</Button>
                </Popover>}
                <Button icon={<ReloadOutlined />} onClick={() => {
                    setDraft({});
                    setInvalidDates({ from: false, through: false });
                    setDateRevision(previous => ({ from: previous.from + 1, through: previous.through + 1 }));
                    changeFilters({});
                }}>پاک کردن همه فیلترها</Button>
            </div>
        </div>
        {dateError && <Alert type="error" showIcon message={dateError} style={{ marginBlockStart: 12 }} />}
        <div className="received-grid-toolbar" style={{ marginBlock: '16px 8px' }}>
            <Typography.Text type="secondary">{digits.format(total)} سفارش</Typography.Text>
            <Space wrap>
                {settings.control}
                <GridThemeButton />
            </Space>
        </div>
            <GridTable themeControl={false} rowKey="OrderID" size="middle" tableLayout="fixed" scroll={{ x: tableWidth }}
                columns={visibleColumns} dataSource={orders} loading={loading}
                locale={{ emptyText: 'سفارشی در محدوده دسترسی و فیلترهای فعلی پیدا نشد.' }}
                pagination={{ current: page, pageSize, total, showSizeChanger: true, pageSizeOptions: [10, 25, 50, 100] }}
                onChange={(pager, _, sorter, extra) => {
                    const sort = Array.isArray(sorter) ? sorter[0] : sorter;
                    const filterValues = validFilterDates(draft);
                    const hasPendingFilters = JSON.stringify(queryParams({ ...filterValues, page, size: pageSize,
                        sort: filters.sort, direction: filters.direction })) !== JSON.stringify(queryParams(filters));
                    visit({ ...filterValues, page: extra.action === 'sort' || hasPendingFilters ? 1 : pager.current, size: pager.pageSize,
                        sort: sort?.order ? String(sort.columnKey) : undefined, direction: sort?.order === 'ascend' ? 'asc' : 'desc' });
                }} />
            <style>{filterHeaderCss + gridCss}</style>
        {selected && <ReceivedOrderDetails key={selected} orderId={selected}
            onClose={() => setSelected(undefined)} onChanged={() => visit({ ...filters, page, size: pageSize }, 0, true)} />}
    </Card>;
}
