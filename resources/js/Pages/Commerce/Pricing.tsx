import { DollarOutlined, DownloadOutlined, PlusOutlined, ReloadOutlined, UploadOutlined } from '@ant-design/icons';
import { Head } from '@inertiajs/react';
import { Alert, Button, Card, Col, Descriptions, Input, Modal, Row, Select, Space, Steps, Tabs, Tag, TreeSelect, message } from 'antd';
import Table from '../../Components/GridTable';
import type { TableProps } from 'antd';
import axios from 'axios';
import { registerIdleHttpClient } from '../../Utils/idleSession';
import { useEffect, useState } from 'react';
import DatePicker, { DateObject } from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import persianFa from 'react-date-object/locales/persian_fa';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, filterHeaderCss } from '../../Components/Crm/tableFilters';
import { applyGridColumnSettings, useGridColumnSettings } from '../../Components/GridColumnSettings';
import PageHeader from '../../Components/PageHeader';
import MainLayout from '../../Layouts/MainLayout';
import { dateToGregorianISO, gregorianToJalaliDateTimeDisplay, gregorianToJalaliDisplay, parseServerDateTime } from '../../Utils/jalali';
import RialInput, { formatInteger, integerText } from './RialInput';
import PricingExcelImport from './PricingExcelImport';
import { downloadPricingExcelSample } from './pricingExcel';

const url = '/commerce/pricing';
const itemLimit = 2500;
const api = axios.create({ headers: { Accept: 'application/json' } });
registerIdleHttpClient(api);
const statuses = { DRAFT: 'پیش‌نویس', PENDING_APPROVAL: 'در انتظار تأیید', APPROVED: 'تأییدشده', CANCELLED: 'ابطال‌شده' };
const actions = { SUBMIT: 'ارسال برای تأیید', APPROVE: 'تأیید', RETURN: 'بازگشت به پیش‌نویس', CANCEL: 'ابطال' } as const;
const ruleTypes = { CUSTOMER: 'نوع مشتری', QUANTITY: 'تعداد خرید', COMBINED: 'نوع مشتری و تعداد' };
type Action = keyof typeof actions;
type Status = keyof typeof statuses;
type Rule = keyof typeof ruleTypes;
type ItemKind = 'SALE_BASE' | 'SALE_CONDITIONAL' | 'CONSUMER';
const itemLabels: Record<ItemKind, string> = { SALE_BASE: 'فروش پایه', SALE_CONDITIONAL: 'فروش شرطی', CONSUMER: 'مصرف‌کننده' };

type Document = {
    DocumentID: number; EffectiveFrom: string; EffectiveTo: string | null; Description: string | null; Notes?: string | null; Status: Status;
    CreatedAt: string; UpdatedAt?: string | null; ApprovedAt?: string | null; CancelledAt?: string | null;
    CreatedByName: string; UpdatedByName?: string; ApprovedByName?: string; CancelledByName?: string;
    ProductCount: number; ItemCount: number; Revision: string; CancellationReason?: string;
};
type Item = {
    key: number; productId: number; priceType: ItemKind; amount: string; description?: string;
    ruleType?: Rule; quantityOperator?: 'GT' | 'GTE'; minQuantity?: string; customerTypes?: number[];
};
type Line = {
    ItemID: number; ProductID: number; ProductName: string; ProductCode: string; PriceType: ItemKind; Amount: string;
    Description?: string; RuleType?: Rule; QuantityOperator?: 'GT' | 'GTE'; MinQuantity?: string; CustomerTypes: number[];
};
type Detail = { document: Document; items: Line[] };
type Product = { ProductID: number; Name: string; ProductCode: string; SupplierName?: string; Barcode?: string };
type Level = { Position: number; Name: string; CanOrder: boolean | number | string };
type Lookup = { products: Product[]; types: { PartyTypeID: number; DisplayName: string; ParentID?: number | null }[]; levels: Level[] };

function CustomerTypePicker({ types, value, disabled, onChange }: {
    types: Lookup['types']; value: number[]; disabled?: boolean; onChange: (value: number[]) => void;
}) {
    const treeData = types.filter((type) => type.ParentID == null).map((type) => ({
        value: Number(type.PartyTypeID), title: type.DisplayName,
        children: types.filter((child) => Number(child.ParentID) === Number(type.PartyTypeID))
            .map((child) => ({ value: Number(child.PartyTypeID), title: type.DisplayName + ' / ' + child.DisplayName })),
    }));
    return <TreeSelect<{ value: number }[]> aria-label="گروه یا زیرگروه مشتری"
        placeholder="انتخاب گروه یا زیرگروه مشتری" treeCheckable treeCheckStrictly allowClear
        showSearch={{ treeNodeFilterProp: 'title' }} style={{ width: '100%' }} disabled={disabled}
        treeData={treeData} value={value.map((id) => ({ value: id }))}
        onChange={(selected) => onChange(selected.map((item) => Number(item.value)))} />;
}
type History = { HistoryID: number; DocumentID: number; Action: string; ChangedAt: string; Reason?: string; ActorName: string; Snapshot: string };
type Preview = {
    price: { Status: string; SaleAmount?: string; ConsumerAmount?: string; BaseQuantity: string; TotalAmount?: string; PriceReason?: Rule | 'SALE_BASE' };
    packages: { Position: number; BaseFactor: string; PackageSaleAmount?: string; PackageConsumerAmount?: string }[];
};

let lineKey = 0;
const nextKey = () => ++lineKey;
const editorItems = (detail?: Detail | null): Item[] => detail?.items.map(item => ({
    key: nextKey(), productId: item.ProductID, priceType: item.PriceType, amount: item.Amount,
    description: item.Description ?? undefined, ruleType: item.RuleType ?? undefined,
    quantityOperator: item.QuantityOperator ?? undefined, minQuantity: item.MinQuantity ?? undefined,
    customerTypes: item.CustomerTypes,
})) ?? [];
const editorLabels = (detail?: Detail | null): Record<number, Product> => Object.fromEntries(
    detail?.items.map(item => [item.ProductID, { ProductID: item.ProductID, Name: item.ProductName, ProductCode: item.ProductCode }]) ?? [],
);
const options = (values: Record<string, string>) => Object.entries(values).map(([value, label]) => ({ value, label }));
const currentDate = () => dateToGregorianISO(new Date()) ?? '';
const date = (value?: string | null) => value ? gregorianToJalaliDisplay(value) : '—';
const time = (value?: string | null) => value ? gregorianToJalaliDateTimeDisplay(value) : '—';
const rial = (value?: string | null) => value == null ? '—' : formatInteger(value) + ' ریال';

function errorText(error: unknown) {
    if (axios.isAxiosError(error)) {
        const errors = error.response?.data?.errors as Record<string, string[]> | undefined;
        if (error.response?.status === 403) return 'به این عملیات دسترسی ندارید.';
        if (errors?.pricing?.[0]) return errors.pricing[0];
        if (errors) return 'اطلاعات فرم را بررسی کنید. تاریخ، مبلغ و مشخصات شرط باید معتبر باشند.';
    }
    return 'عملیات انجام نشد. دوباره تلاش کنید.';
}

function PersianDate({ value, onChange, disabled, required, label }: {
    value: string; onChange: (value: string) => void; disabled?: boolean; required?: boolean; label: string;
}) {
    return <DatePicker calendar={persian} locale={persianFa} format="YYYY/MM/DD" disabled={disabled}
        value={value ? new DateObject({ date: parseServerDateTime(value), calendar: persian, locale: persianFa }) : null}
        onChange={(selected) => onChange(dateToGregorianISO(selected?.toDate() ?? null) ?? '')}
        calendarPosition="bottom-right" zIndex={1200}
        render={(display: string, open: () => void) => <Input readOnly value={display} disabled={disabled} aria-label={label} aria-required={required}
            placeholder="انتخاب تاریخ" onClick={open} onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); open(); } }}
            suffix={!disabled && !required && value ? <Button type="text" size="small" aria-label="پاک‌کردن تاریخ" onClick={(event) => {
                event.stopPropagation(); onChange('');
            }}>×</Button> : undefined} />}
    />;
}

function useLookup(search: string, product?: number) {
    const [lookup, setLookup] = useState<Lookup>({ products: [], types: [], levels: [] });
    const [loadedProduct, setLoadedProduct] = useState<number>();
    const [failed, setFailed] = useState(false);
    useEffect(() => {
        const abort = new AbortController();
        const timer = setTimeout(() => {
            api.get<Lookup>(url + '/lookups', { params: { search: search || undefined, product }, signal: abort.signal })
                .then(({ data }) => { if (!abort.signal.aborted) { setLookup(data); setLoadedProduct(product); setFailed(false); } })
                .catch(() => { if (!abort.signal.aborted) setFailed(true); });
        }, 180);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [search, product]);
    return { lookup, failed, loadedProduct };
}

export default function Pricing({ permissions }: { permissions: string[] }) {
    const [query, setQuery] = useState({ page: 1, size: 20, sort: 'number', descending: 1, search: '', statuses: [] as string[] });
    const [list, setList] = useState<{ items: Document[]; total: number }>({ items: [], total: 0 });
    const [refresh, setRefresh] = useState(0);
    const [loading, setLoading] = useState(false);
    const [opening, setOpening] = useState(false);
    const [error, setError] = useState('');
    const [selected, setSelected] = useState<{ detail: Detail | null; copy?: boolean }>();
    const [previewOpen, setPreviewOpen] = useState(false);
    const [feedback, holder] = message.useMessage();
    const canEdit = permissions.includes('COMMERCE_PRICING_EDIT');

    useEffect(() => {
        setLoading(true);
        const abort = new AbortController();
        const timer = setTimeout(() => {
            api.get(url + '/data', { params: query, signal: abort.signal }).then(({ data }) => {
                if (!abort.signal.aborted) { setList(data); setError(''); }
            }).catch((failure) => { if (!abort.signal.aborted) setError(errorText(failure)); })
                .finally(() => { if (!abort.signal.aborted) setLoading(false); });
        }, 200);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [query, refresh]);

    async function open(id: number, copy = false) {
        setOpening(true);
        try { setSelected({ detail: (await api.get<Detail>(url + '/' + id)).data, copy }); }
        catch (failure) { feedback.error(errorText(failure)); }
        finally { setOpening(false); }
    }

    const columns: NonNullable<TableProps<Document>['columns']> = [
        { key: 'created', width: 150, title: 'تاریخ ثبت', render: (_, row) => <bdi>{time(row.CreatedAt)}</bdi> },
        { key: 'effective', width: 120, title: 'تاریخ اجرا', render: (_, row) => <bdi>{date(row.EffectiveFrom)}</bdi>,
            sorter: true, sortOrder: query.sort === 'effective' ? query.descending ? 'descend' : 'ascend' : null },
        { key: 'documentId', title: 'شماره بخشنامه', dataIndex: 'DocumentID', width: 110 },
        { key: 'description', width: 200, title: <FilterHeader label="شرح"><TextFilterInput value={query.search} onChange={(search) =>
            setQuery((old) => ({ ...old, search: search.slice(0, 200), page: 1 }))} /></FilterHeader>, dataIndex: 'Description' },
        { key: 'products', width: 100, title: 'تعداد کالاها', dataIndex: 'ProductCount' },
        { key: 'items', width: 100, title: 'تعداد ردیف‌ها', dataIndex: 'ItemCount' },
        { key: 'status', width: 155, title: <FilterHeader label="وضعیت"><MultiSelectFilterInput label="وضعیت" value={query.statuses}
            onChange={(values) => setQuery((old) => ({ ...old, statuses: values, page: 1 }))} options={options(statuses)} /></FilterHeader>,
            render: (_, row) => <Tag color={row.Status === 'APPROVED' ? 'green' : undefined}>{statuses[row.Status]}</Tag> },
        { key: 'creator', width: 140, title: 'ایجادکننده', dataIndex: 'CreatedByName' },
        { key: 'approver', width: 140, title: 'تأییدکننده', dataIndex: 'ApprovedByName' },
        { key: 'actions', width: 150, title: 'عملیات', render: (_, row) => <Space>
            <Button disabled={opening} onClick={() => void open(row.DocumentID)}>باز کردن</Button>
            {canEdit && <Button disabled={opening} onClick={() => void open(row.DocumentID, true)}>کپی</Button>}
        </Space> },
    ];
    const settings = useGridColumnSettings('commerce.pricing.documents', columns.map(({ key }) => String(key)));
    return <MainLayout>
        <Head title="قیمت‌گذاری کالا" />
        {holder}
        <PageHeader title="قیمت‌گذاری کالا" icon={<DollarOutlined />} />
        <Card extra={canEdit && <Button type="primary" icon={<PlusOutlined />} disabled={opening}
            onClick={() => setSelected({ detail: null })}>سند جدید</Button>}>
            <Space wrap style={{ marginBottom: 8 }}>
                <span>{list.total} سند</span>
                <Button size="small" icon={<ReloadOutlined />} disabled={!query.search && !query.statuses.length}
                    onClick={() => setQuery((old) => ({ ...old, search: '', statuses: [], page: 1 }))}>پاک‌کردن فیلترهای جدول</Button>
                {settings.control}
                <Button size="small" onClick={() => setPreviewOpen(true)}>پیش‌نمایش قیمت</Button>
            </Space>
            {error && <Alert type="error" showIcon message={error} />}
            <Table rowKey="DocumentID" size="middle" tableLayout="fixed" scroll={{ x: 1410 }} columns={applyGridColumnSettings(columns, settings)}
                dataSource={list.items} loading={loading} pagination={{ current: query.page, pageSize: query.size, total: list.total,
                    showSizeChanger: true, pageSizeOptions: [10, 20, 50, 100] }}
                onChange={(pagination, _, sorter, extra) => {
                    const sort = Array.isArray(sorter) ? sorter[0] : sorter;
                    setQuery((old) => ({ ...old, page: extra.action === 'sort' ? 1 : pagination.current ?? 1,
                        size: pagination.pageSize ?? 20, sort: sort.order ? String(sort.columnKey) : 'number',
                        descending: sort.order === 'ascend' ? 0 : 1 }));
                }} />
            <style>{filterHeaderCss}</style>
        </Card>
        {selected && <PricingEditor initial={selected.detail} copy={selected.copy} permissions={permissions}
            onClose={() => setSelected(undefined)} onChanged={() => setRefresh((rev) => rev + 1)} />}
        {previewOpen && <Modal open width={760} title="پیش‌نمایش قیمت مؤثر" footer={null} onCancel={() => setPreviewOpen(false)}>
            <PricingPreview />
        </Modal>}
    </MainLayout>;
}

function PricingEditor({ initial, copy, permissions, onClose, onChanged }: {
    initial: Detail | null; copy?: boolean; permissions: string[]; onClose: () => void; onChanged: () => void;
}) {
    const [detail, setDetail] = useState(copy ? null : initial);
    const [from, setFrom] = useState(copy ? currentDate() : initial?.document.EffectiveFrom ?? currentDate());
    const [to, setTo] = useState(copy ? '' : initial?.document.EffectiveTo ?? '');
    const [description, setDescription] = useState(initial?.document.Description ?? '');
    const [notes, setNotes] = useState(initial?.document.Notes ?? '');
    const [items, setItems] = useState(() => editorItems(initial));
    const [labels, setLabels] = useState(() => editorLabels(initial));
    const [editHeader, setEditHeader] = useState(false);
    const [itemDialog, setItemDialog] = useState<number | null>();
    const [excelOpen, setExcelOpen] = useState(false);
    const [rulesFor, setRulesFor] = useState<number>();
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [dirty, setDirty] = useState(false);
    const [transition, setTransition] = useState<Action>();
    const [transitionReason, setTransitionReason] = useState('');
    const [feedback, holder] = message.useMessage();
    const doc = detail?.document;
    const header = !doc || editHeader;
    const editing = (!doc || doc.Status === 'DRAFT') && permissions.includes('COMMERCE_PRICING_EDIT');
    const canApprove = permissions.includes('COMMERCE_PRICING_APPROVE');
    const grouped = new Map<number, { id: number; product?: Product; base?: Item; consumer?: Item; rules: Item[] }>();
    for (const item of items) {
        const row = grouped.get(item.productId) ?? { id: item.productId, product: labels[item.productId], rules: [] };
        if (item.priceType === 'SALE_BASE') row.base = item;
        else if (item.priceType === 'CONSUMER') row.consumer = item;
        else row.rules.push(item);
        grouped.set(item.productId, row);
    }
    const rows = [...grouped.values()];
    const products = [...grouped.keys()];
    const invalidItems = rows.some(({ base, rules }) => !base?.amount || rules.some((item) => !isCompleteRule(item)));

    function change(next: Item[]) { setItems(next); setDirty(true); }
    function saveItems(product: Product, base: string, consumer: string) {
        const id = product.ProductID;
        const existing = rows.find((row) => row.id === id);
        const saved: Item[] = [
            { ...existing?.base, key: existing?.base?.key ?? nextKey(), productId: id, priceType: 'SALE_BASE', amount: base },
            ...(consumer === '' ? [] : [{ ...existing?.consumer, key: existing?.consumer?.key ?? nextKey(),
                productId: id, priceType: 'CONSUMER' as const, amount: consumer }]),
        ];
        setLabels((previous) => ({ ...previous, [id]: product }));
        change(existing
            ? [...items.flatMap((item) => item.key === existing.base?.key ? [saved[0]] : item.key === existing.consumer?.key ? saved.slice(1) : [item]),
                ...(!existing.consumer ? saved.slice(1) : [])]
            : [...items, ...saved]);
        setItemDialog(undefined);
    }

    async function perform(operation: () => Promise<void>) {
        setBusy(true); setError('');
        try { await operation(); onChanged(); feedback.success('تغییرات ذخیره شد.'); }
        catch (failure) { setError(errorText(failure)); }
        finally { setBusy(false); }
    }

    async function persist(creatingHeader = false) {
        const payload = { revision: doc?.Revision, effectiveFrom: from, effectiveTo: to || null, description: description.trim(), notes: notes.trim() || null,
            items: creatingHeader ? [] : items.map(({ key, ...item }) => item) };
        const response = doc ? await api.put<Detail>(url + '/' + doc.DocumentID, payload) : await api.post<Detail>(url, payload);
        setDetail(response.data);
        setDirty(creatingHeader && items.length > 0);
        return response.data.document;
    }

    function saveHeader() {
        if (!description.trim() || !from || (to && to < from)) {
            setError('شرح سند و تاریخ اجرا الزامی‌اند. تاریخ پایان نمی‌تواند پیش از تاریخ اجرا باشد.');
            return;
        }
        void perform(async () => { await persist(!doc); setEditHeader(false); });
    }

    function save() {
        if (invalidItems) { setError('قیمت پایه و اطلاعات شرایط تمام کالاها را کامل کنید.'); return; }
        void perform(async () => { await persist(); });
    }

    async function changeStatus(document: Document, action: Action) {
        const { data } = await api.post<Detail>(url + '/' + document.DocumentID + '/status', {
            revision: document.Revision, action, reason: transitionReason || null,
        });
        setDetail(data);
        onChanged();
        return data.document;
    }

    function confirmStatus() {
        if (!doc || !transition) return;
        const action = transition;
        void perform(async () => {
            let current = doc;
            if (action === 'APPROVE' || action === 'SUBMIT') {
                if (dirty) current = await persist();
                if (current.Status === 'DRAFT') current = await changeStatus(current, 'SUBMIT');
                if (action === 'APPROVE') await changeStatus(current, 'APPROVE');
            } else {
                await changeStatus(current, action);
            }
            setTransition(undefined);
        });
    }

    const itemColumns: NonNullable<TableProps<(typeof rows)[number]>['columns']> = [
        { title: 'ردیف', key: 'row', width: 56, render: (_, __, index) => index + 1 },
        { title: 'کد کالا', key: 'code', width: 112, render: (_, row) => <bdi>{row.product?.ProductCode}</bdi> },
        { title: 'نام کالا', key: 'name', width: 210, render: (_, row) => row.product?.Name ?? '—' },
        { title: 'قیمت فروش پایه (ریال)', key: 'base', width: 160, render: (_, row) => <bdi>{formatInteger(row.base?.amount)}</bdi> },
        { title: 'قیمت مصرف‌کننده (ریال)', key: 'consumer', width: 170, render: (_, row) => <bdi>{formatInteger(row.consumer?.amount)}</bdi> },
        { title: 'شرایط قیمت', key: 'rules', width: 120, render: (_, row) =>
            editing || row.rules.length ? <Button size="small" onClick={() => setRulesFor(row.id)}>
                {row.rules.length.toLocaleString('fa-IR') + ' شرط'}
            </Button> : '—' },
        { title: 'عملیات', key: 'actions', width: 140, render: (_, row) => editing && <Space size={2}>
            <Button size="small" type="link" disabled={busy} onClick={() => setItemDialog(row.id)}>ویرایش</Button>
            <Button size="small" type="link" danger disabled={busy} onClick={() => change(items.filter((item) => item.productId !== row.id))}>حذف کالا</Button>
        </Space> },
    ];
    const currentItem = rows.find((row) => row.id === itemDialog);
    const currentRules = rows.find((row) => row.id === rulesFor);
    const close = () => { if (!busy) onClose(); };

    return <Modal open width={1220} title={doc ? 'سند قیمت‌گذاری' : 'ایجاد سند قیمت‌گذاری'} onCancel={close} footer={null} mask={{ closable: false }}>
        {holder}
        {error && <Alert type="error" showIcon message={error} style={{ marginBottom: 12 }} />}
        <Steps current={header ? 0 : 1} size="small" items={[{ title: 'سربرگ سند' }, { title: 'اقلام و قیمت‌ها' }]} style={{ marginBottom: 20 }} />
        {header ? <Card size="small">
            <Row gutter={[16, 14]}>
                <Col xs={24} md={10}><label>شرح سند <span aria-hidden="true">*</span>
                    <Input aria-label="شرح سند" aria-required maxLength={1000} value={description} disabled={busy}
                        onChange={(event) => setDescription(event.target.value)} />
                </label></Col>
                <Col xs={24} sm={12} md={7}><label>تاریخ اجرا <span aria-hidden="true">*</span>
                    <PersianDate label="تاریخ اجرا" required value={from} disabled={busy} onChange={setFrom} />
                </label></Col>
                <Col xs={24} sm={12} md={7}><label>تاریخ پایان
                    <PersianDate label="تاریخ پایان" value={to} disabled={busy} onChange={setTo} />
                </label></Col>
                <Col span={24}><label>توضیحات (اختیاری)
                    <Input.TextArea aria-label="توضیحات سربرگ" rows={2} maxLength={1000} value={notes} disabled={busy}
                        onChange={(event) => setNotes(event.target.value)} />
                </label></Col>
            </Row>
            <Space style={{ marginTop: 18 }}>
                <Button type="primary" loading={busy} onClick={saveHeader}>ذخیره و ادامه</Button>
                <Button disabled={busy} onClick={() => {
                    if (!doc) close();
                    else {
                        setFrom(doc.EffectiveFrom); setTo(doc.EffectiveTo ?? ''); setDescription(doc.Description ?? '');
                        setNotes(doc.Notes ?? '');
                        setEditHeader(false); setError('');
                    }
                }}>انصراف</Button>
            </Space>
        </Card> : doc && <Tabs items={[
            { key: 'document', label: 'اقلام و قیمت‌ها', children: <Space direction="vertical" size="middle" style={{ width: '100%' }}>
                <Card size="small" style={{ background: 'var(--ant-color-fill-alter, #f5f8fc)' }}
                    extra={editing && <Button size="small" disabled={busy || dirty} onClick={() => setEditHeader(true)}>ویرایش سربرگ</Button>}>
                    <Descriptions size="small" column={{ xs: 1, sm: 2, lg: 4 }} items={[
                        { key: 'description', label: 'شرح', children: doc.Description || '—' },
                        { key: 'from', label: 'تاریخ اجرا', children: <bdi>{date(doc.EffectiveFrom)}</bdi> },
                        { key: 'to', label: 'تاریخ پایان', children: <bdi>{date(doc.EffectiveTo)}</bdi> },
                        { key: 'status', label: 'وضعیت', children: <Tag color={doc.Status === 'APPROVED' ? 'green' : doc.Status === 'DRAFT' ? 'gold' : undefined}>{statuses[doc.Status]}</Tag> },
                        ...(doc.Notes ? [{ key: 'notes', label: 'توضیحات', span: 'filled' as const,
                            children: <span style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{doc.Notes}</span> }] : []),
                    ]} />
                </Card>
                {editing && <Space wrap>
                    <Button type="primary" icon={<PlusOutlined />} disabled={busy || items.length >= itemLimit} onClick={() => setItemDialog(null)}>افزودن کالا</Button>
                    <Button icon={<UploadOutlined />} disabled={busy || dirty} onClick={() => setExcelOpen(true)}>ورود از اکسل</Button>
                    <Button icon={<DownloadOutlined />} onClick={() => void downloadPricingExcelSample()
                        .catch(() => setError('دریافت فایل نمونه انجام نشد.'))}>دریافت فایل نمونه اکسل</Button>
                </Space>}
                {editing && dirty && <span>برای ورود اکسل، تغییرات دستی را ذخیره کنید یا سند را دوباره باز کنید.</span>}
                <Table rowKey="id" size="small" bordered pagination={false} tableLayout="fixed" scroll={{ x: 970 }}
                    columns={itemColumns} dataSource={rows} locale={{ emptyText: 'هنوز کالایی به سند اضافه نشده است.' }}
                    footer={() => 'تعداد کالا: ' + rows.length.toLocaleString('fa-IR')} />
                <Space wrap>
                    {editing && <Button type="primary" loading={busy} onClick={save}>ذخیره</Button>}
                    {((editing && doc.Status === 'DRAFT') || (doc.Status === 'PENDING_APPROVAL' && canApprove)) &&
                        <Button disabled={busy || !rows.length || invalidItems} onClick={() => {
                            setTransitionReason(''); setTransition(canApprove ? 'APPROVE' : 'SUBMIT');
                        }}>{canApprove ? 'تأیید سند' : actions.SUBMIT}</Button>}
                    <Button disabled={busy} onClick={close}>{editing ? 'انصراف' : 'بستن'}</Button>
                    {doc.Status === 'PENDING_APPROVAL' && canApprove && <Button disabled={busy} onClick={() => {
                        setTransitionReason(''); setTransition('RETURN');
                    }}>{actions.RETURN}</Button>}
                    {doc.Status !== 'CANCELLED' && permissions.includes('COMMERCE_PRICING_CANCEL') && <Button danger disabled={busy || dirty} onClick={() => {
                        setTransitionReason(''); setTransition('CANCEL');
                    }}>ابطال سند</Button>}
                </Space>
            </Space> },
            { key: 'preview', label: 'پیش‌نمایش قیمت مؤثر', children: <PricingPreview /> },
            ...(permissions.includes('COMMERCE_PRICING_HISTORY') ? [{
                key: 'history', label: 'تاریخچه', children: <PricingHistory documentId={doc.DocumentID} revision={doc.Revision}
                    products={products.map((id) => ({ value: id, label: labels[id]?.Name ?? String(id) }))} />,
            }] : []),
        ]} />}
        {itemDialog !== undefined && <PricingItemDialog row={currentItem} excluded={products}
            remaining={itemLimit - items.length} onClose={() => setItemDialog(undefined)} onSave={saveItems} />}
        {currentRules && <PricingRulesDialog name={currentRules.product?.Name ?? ''} items={currentRules.rules}
            productId={currentRules.id} canAdd={editing && !!currentRules.base?.amount} editable={editing}
            remaining={itemLimit - items.length} onClose={() => setRulesFor(undefined)} onSave={(rules) => {
                change([...items.filter((item) => item.productId !== currentRules.id || item.priceType !== 'SALE_CONDITIONAL'), ...rules]);
                setRulesFor(undefined);
            }} />}
        {excelOpen && doc && editing && !dirty && <PricingExcelImport<Detail>
            api={api} url={url + '/' + doc.DocumentID} revision={doc.Revision} errorText={errorText}
            onClose={() => setExcelOpen(false)} onImported={next => {
                setDetail(next); setItems(editorItems(next)); setLabels(editorLabels(next)); setExcelOpen(false);
                onChanged(); feedback.success('اقلام اکسل در پیش‌نویس ثبت شدند.');
            }} />}
        <Modal open={!!transition} centered title={transition === 'APPROVE' ? 'تأیید سند' : transition ? actions[transition] : undefined}
            okText="تأیید" cancelText="انصراف" confirmLoading={busy} okButtonProps={{ disabled: transition === 'CANCEL' && !transitionReason.trim() }}
            onCancel={() => { if (!busy) setTransition(undefined); }} onOk={confirmStatus}>
            {error && <Alert type="error" showIcon message={error} />}
            <Input.TextArea aria-label="علت عملیات" placeholder={transition === 'CANCEL' ? 'علت ابطال (الزامی)' : 'توضیح (اختیاری)'}
                value={transitionReason} maxLength={1000} onChange={(event) => setTransitionReason(event.target.value)} />
        </Modal>
    </Modal>;
}

function PricingItemDialog({ row, excluded, remaining, onClose, onSave }: {
    row?: { product?: Product; base?: Item; consumer?: Item };
    excluded: number[]; remaining: number; onClose: () => void; onSave: (product: Product, base: string, consumer: string) => void;
}) {
    const [product, setProduct] = useState(row?.product);
    const [base, setBase] = useState(row?.base?.amount ?? '');
    const [consumer, setConsumer] = useState(row ? row.consumer?.amount ?? '' : remaining > 1 ? '1' : '');
    const [search, setSearch] = useState('');
    const { lookup, failed } = useLookup(search);
    const products = product ? [product, ...lookup.products.filter((item) => !excluded.includes(item.ProductID) && item.ProductID !== product.ProductID)]
        : lookup.products.filter((item) => !excluded.includes(item.ProductID));
    const consumerAllowed = !!row?.consumer || remaining >= (row ? 1 : 2);

    return <Modal open centered title={row ? 'ویرایش قیمت کالا' : 'افزودن کالا'}
        okText="ثبت کالا" cancelText="انصراف" onCancel={onClose} okButtonProps={{ disabled: !product || base === '' }}
        onOk={() => { if (product && base !== '') onSave(product, base, consumer); }}>
        <Space direction="vertical" size="middle" style={{ width: '100%' }}>
            {failed && <Alert type="error" showIcon message="دریافت فهرست کالا انجام نشد." />}
            <label>کالا<Select<number> aria-label="جست‌وجوی کالا" placeholder="جست‌وجو با کد، نام یا بارکد"
                value={product?.ProductID} disabled={!!row} style={{ width: '100%' }}
                showSearch={{ onSearch: setSearch, filterOption: false }}
                options={products.map((item) => ({ value: item.ProductID, label: item.ProductCode + ' · ' + item.Name }))}
                onChange={(value) => setProduct(products.find((item) => item.ProductID === value))} /></label>
            <label>قیمت فروش پایه<RialInput label="قیمت فروش پایه" value={base} onChange={setBase} /></label>
            <label>قیمت مصرف‌کننده (اختیاری)<RialInput label="قیمت مصرف‌کننده" value={consumer} onChange={setConsumer} disabled={!consumerAllowed} /></label>
        </Space>
    </Modal>;
}

function isCompleteRule(item: Item) {
    return !!(item.amount && item.ruleType && (item.ruleType === 'QUANTITY' || item.customerTypes?.length) &&
        (item.ruleType === 'CUSTOMER' || (item.quantityOperator && item.minQuantity && !/^0+$/.test(item.minQuantity))));
}

function PricingRulesDialog({ name, items, productId, canAdd, editable, remaining, onClose, onSave }: {
    name: string; items: Item[]; productId: number; canAdd: boolean; editable: boolean; remaining: number;
    onClose: () => void; onSave: (rules: Item[]) => void;
}) {
    const [rules, setRules] = useState(items);
    const { lookup, failed } = useLookup('');
    function update(key: number, patch: Partial<Item>) { setRules((old) => old.map((item) => item.key === key ? { ...item, ...patch } : item)); }

    return <Modal open centered destroyOnHidden width={820} title={'شرایط قیمت · ' + name} onCancel={onClose}
        footer={<Space>
            {editable && <Button type="primary" disabled={rules.some((item) => !isCompleteRule(item))} onClick={() => onSave(rules)}>ثبت شرایط</Button>}
            <Button onClick={onClose}>{editable ? 'انصراف' : 'بستن'}</Button>
        </Space>}>
        <Space direction="vertical" size="middle" style={{ width: '100%' }}>
            {failed && <Alert type="error" showIcon message="دریافت انواع مشتری انجام نشد." />}
            {rules.length === 0 && <span>شرطی برای این کالا ثبت نشده است.</span>}
            {rules.map((item, index) => <Card size="small" key={item.key} title={'شرط ' + (index + 1)}
                extra={editable && <Button type="link" size="small" danger onClick={() => setRules((old) => old.filter((row) => row.key !== item.key))}>حذف شرط</Button>}>
                <Row gutter={[8, 10]}>
                    <Col xs={24} sm={12}><label>نوع شرط<Select<Rule> aria-label="نوع شرط" style={{ width: '100%' }} value={item.ruleType}
                        options={options(ruleTypes)} disabled={!editable} onChange={(ruleType) => update(item.key, {
                            ruleType, customerTypes: ruleType === 'QUANTITY' ? [] : item.customerTypes,
                            quantityOperator: ruleType === 'CUSTOMER' ? undefined : item.quantityOperator ?? 'GTE',
                            minQuantity: ruleType === 'CUSTOMER' ? undefined : item.minQuantity,
                        })} /></label></Col>
                    <Col xs={24} sm={12}><label>قیمت فروش شرطی<RialInput label="قیمت فروش شرطی" value={item.amount}
                        disabled={!editable} onChange={(amount) => update(item.key, { amount })} /></label></Col>
                    {item.ruleType !== 'QUANTITY' && <Col xs={24} sm={12}><label>نوع مشتری
                        <CustomerTypePicker value={item.customerTypes ?? []} types={lookup.types} disabled={!editable}
                            onChange={(customerTypes) => update(item.key, { customerTypes })} />
                    </label></Col>}
                    {item.ruleType !== 'CUSTOMER' && <Col xs={24} sm={12}><label>تعداد (واحد پایه)
                        <Space.Compact style={{ width: '100%' }}>
                            <Select<'GTE' | 'GT'> aria-label="عملگر تعداد" value={item.quantityOperator ?? 'GTE'} disabled={!editable}
                                options={[{ value: 'GTE', label: 'حداقل' }, { value: 'GT', label: 'بیش از' }]}
                                onChange={(quantityOperator) => update(item.key, { quantityOperator })} />
                            <Input aria-label="تعداد واحد پایه" inputMode="numeric" value={item.minQuantity ?? ''} disabled={!editable}
                                onChange={(event) => {
                                    const minQuantity = integerText(event.target.value);
                                    if (minQuantity !== null) update(item.key, { minQuantity });
                                }} />
                        </Space.Compact>
                    </label></Col>}
                    <Col span={24}><Input aria-label="شرح شرط" placeholder="شرح شرط (اختیاری)" maxLength={500} value={item.description ?? ''}
                        disabled={!editable} onChange={(event) => update(item.key, { description: event.target.value })} /></Col>
                </Row>
            </Card>)}
            {canAdd && <Button icon={<PlusOutlined />} disabled={rules.length >= items.length + remaining} onClick={() => setRules((old) =>
                [...old, { key: nextKey(), productId, priceType: 'SALE_CONDITIONAL', amount: '', ruleType: 'CUSTOMER', customerTypes: [] }])}>افزودن شرط</Button>}
        </Space>
    </Modal>;
}

function PricingHistory({ documentId, revision, products }: {
    documentId: number; revision: string; products: { value: number; label: string }[];
}) {
    const [product, setProduct] = useState<number>();
    const [entries, setEntries] = useState<History[]>([]);
    const [error, setError] = useState('');
    const [loading, setLoading] = useState(true);
    useEffect(() => {
        const abort = new AbortController();
        setLoading(true);
        api.get(url + '/history', { params: product ? { product } : { document: documentId }, signal: abort.signal })
            .then(({ data }) => { if (!abort.signal.aborted) { setEntries(data.entries); setError(''); } })
            .catch((failure) => { if (!abort.signal.aborted) setError(errorText(failure)); })
            .finally(() => { if (!abort.signal.aborted) setLoading(false); });
        return () => abort.abort();
    }, [documentId, revision, product]);
    const historyLabels: Record<string, string> = { CREATE: 'ثبت', UPDATE: 'ویرایش', ...actions };
    return <Space direction="vertical" style={{ width: '100%' }}>
        <Select<number> aria-label="تاریخچه کالا" placeholder="تاریخچه همهٔ اسناد یک کالا" allowClear options={products} value={product} onChange={setProduct} style={{ width: '100%' }} />
        {error && <Alert type="error" showIcon message={error} />}
        <Table rowKey="HistoryID" size="small" loading={loading} dataSource={entries} scroll={{ x: 550 }}
            expandable={{ expandedRowRender: (entry) => {
                const snapshot = JSON.parse(entry.Snapshot) as { Notes?: string | null; Items: { LineNumber: number; ProductID: number; PriceType: ItemKind; Amount: string; RuleType?: Rule }[] };
                return <Space direction="vertical" style={{ width: '100%' }}>
                    {snapshot.Notes && <span style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>توضیحات · {snapshot.Notes}</span>}
                    <Table rowKey="LineNumber" size="small" pagination={false}
                    dataSource={(snapshot.Items ?? []).filter((item) => product === undefined || item.ProductID === product)} columns={[
                        { title: 'کالا', render: (_, item) => products.find(({ value }) => value === item.ProductID)?.label ?? item.ProductID },
                        { title: 'نوع قیمت', render: (_, item) => itemLabels[item.PriceType] },
                        { title: 'شرط', render: (_, item) => item.RuleType ? ruleTypes[item.RuleType] : '—' },
                        { title: 'مبلغ', render: (_, item) => rial(item.Amount) },
                    ]} />
                </Space>;
            } }} columns={[
                { title: 'شرح سند', render: (_, entry) => (JSON.parse(entry.Snapshot) as { Description?: string }).Description || '—' },
                { title: 'عملیات', render: (_, entry) => historyLabels[entry.Action] ?? entry.Action },
                { title: 'کاربر', dataIndex: 'ActorName' }, { title: 'زمان', render: (_, entry) => <bdi>{time(entry.ChangedAt)}</bdi> },
                { title: 'علت', dataIndex: 'Reason' },
            ]} />
    </Space>;
}

function PricingPreview() {
    const [product, setProduct] = useState<Product>();
    const [search, setSearch] = useState('');
    const [asOf, setAsOf] = useState(currentDate);
    const [types, setTypes] = useState<number[]>([]);
    const [counts, setCounts] = useState<Record<number, string>>({});
    const [result, setResult] = useState<Preview>();
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const { lookup, failed, loadedProduct } = useLookup(search, product?.ProductID);
    const levels = loadedProduct === product?.ProductID ? lookup.levels.filter(({ CanOrder }) => CanOrder === true || Number(CanOrder) === 1) : [];
    const packages = levels.filter((level) => counts[level.Position] && !/^0+$/.test(counts[level.Position]))
        .map(({ Position }) => ({ position: Position, quantity: counts[Position] }));

    async function calculate() {
        if (!product || !packages.length) return;
        setBusy(true); setError(''); setResult(undefined);
        try {
            const response = await api.post<Preview>(url + '/preview', { product: product.ProductID, asOf, types, packages });
            setResult(response.data);
        } catch (failure) { setError(errorText(failure)); }
        finally { setBusy(false); }
    }

    const products = product ? [product, ...lookup.products.filter((item) => item.ProductID !== product.ProductID)] : lookup.products;
    return <Space direction="vertical" style={{ width: '100%' }}>
        {(error || failed) && <Alert type="error" showIcon message={error || 'دریافت اطلاعات کالا یا بسته‌بندی انجام نشد.'} />}
        <Select<number> aria-label="کالای پیش‌نمایش" placeholder="جست‌وجوی کالا با کد، نام یا بارکد" value={product?.ProductID}
            showSearch={{ onSearch: setSearch, filterOption: false }} disabled={busy} style={{ width: '100%' }}
            options={products.map((item) => ({ value: item.ProductID, label: [item.Name, item.ProductCode, item.SupplierName].filter(Boolean).join(' · ') }))}
            onChange={(id) => { setProduct(products.find((item) => item.ProductID === id)); setCounts({}); setResult(undefined); setSearch(''); }} />
        <CustomerTypePicker value={types} types={lookup.types} disabled={busy}
            onChange={(values) => { setTypes(values); setResult(undefined); }} />
        <label>تاریخ محاسبه<PersianDate label="تاریخ محاسبه" required value={asOf} disabled={busy} onChange={(value) => { setAsOf(value); setResult(undefined); }} /></label>
        <Row gutter={[12, 10]}>{levels.map((level) => <Col xs={24} sm={12} md={8} key={level.Position}>
            <label>تعداد {level.Name}<Input inputMode="numeric" aria-label={'تعداد ' + level.Name} value={counts[level.Position] ?? ''} disabled={busy}
                onChange={(event) => {
                    const value = integerText(event.target.value);
                    if (value !== null) { setCounts((old) => ({ ...old, [level.Position]: value })); setResult(undefined); }
                }} /></label>
        </Col>)}</Row>
        <Button type="primary" loading={busy} disabled={!asOf || !packages.length} onClick={() => void calculate()}>محاسبه قیمت</Button>
        {result && <>
            {result.price.Status !== 'PRICED' && <Alert type="warning" showIcon message="قیمت فروش معتبر موجود نیست." />}
            <Descriptions bordered size="small" column={{ xs: 1, sm: 2 }} items={[
                { key: 'sale', label: 'قیمت فروش واحد', children: rial(result.price.SaleAmount) },
                { key: 'consumer', label: 'قیمت مصرف‌کننده واحد', children: rial(result.price.ConsumerAmount) },
                { key: 'units', label: 'تعداد کل واحد پایه', children: formatInteger(result.price.BaseQuantity) },
                { key: 'total', label: 'مبلغ کل فروش', children: rial(result.price.TotalAmount) },
                { key: 'reason', label: 'مبنای قیمت فروش', children: result.price.PriceReason === 'SALE_BASE' ? 'فروش پایه' : result.price.PriceReason ? ruleTypes[result.price.PriceReason] : '—' },
            ]} />
            <Table rowKey="Position" size="small" pagination={false} dataSource={result.packages} columns={[
                { title: 'بسته‌بندی', render: (_, row) => levels.find((level) => level.Position === row.Position)?.Name },
                { title: 'تعداد واحد پایه', render: (_, row) => formatInteger(row.BaseFactor) },
                { title: 'قیمت فروش بسته', render: (_, row) => rial(row.PackageSaleAmount) },
                { title: 'قیمت مصرف‌کننده بسته', render: (_, row) => rial(row.PackageConsumerAmount) },
            ]} />
        </>}
    </Space>;
}
