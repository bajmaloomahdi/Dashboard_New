import { LegacyBrandResolutionModal, type LegacyBrandSelection } from '../Crm/Parties/LegacyBrandResolutionModal';
import { AppstoreOutlined, PlusOutlined } from '@ant-design/icons';
import { Head } from '@inertiajs/react';
import { Typography, Alert, Button, Card, Checkbox, Form, Image, Input, InputNumber, Modal, Select, Space, Switch, Tabs, Tag, TreeSelect, message } from 'antd';
import Table from '../../Components/GridTable';
import type { TableProps } from 'antd';
import axios from 'axios';
import { registerIdleHttpClient } from '../../Utils/idleSession';
import { useEffect, useState } from 'react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import PartyAutocomplete from '../../Components/PartyAutocomplete';
import { applyGridColumnSettings, useGridColumnSettings } from '../../Components/GridColumnSettings';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, filterHeaderCss } from '../../Components/Crm/tableFilters';
import { toBool } from '../../Utils/bool';
import { gregorianToJalaliDateTimeDisplay } from '../../Utils/jalali';
import AttachmentQueue, { appendAttachmentDrafts, attachmentFileSize, type AttachmentDraft } from '../../Components/AttachmentQueue';
import AttachmentDescription from '../../Components/AttachmentDescription';

const endpoint = '/commerce/products';
const api = axios.create({ headers: { Accept: 'application/json' } });
registerIdleHttpClient(api);
const number = new Intl.NumberFormat('fa-IR');

type Option = { value: number; label: string };
const orderabilityLabels = {
    READY: 'آماده سفارش از نظر شرایط عمومی', LEGACY_RELATIONSHIP: 'ارتباط تجاری تعیین تکلیف نشده',
    INVALID_RELATIONSHIP: 'ارتباط تجاری نامعتبر', PRODUCT_INACTIVE: 'کالا غیرفعال', BRAND_INACTIVE: 'برند غیرفعال',
    SUPPLIER_INACTIVE: 'تأمین‌کننده غیرفعال', PACKAGING_MISSING: 'فاقد بسته‌بندی مجاز', BASE_PRICE_MISSING: 'فاقد قیمت پایه معتبر',
} as const;
type OrderabilityCode = keyof typeof orderabilityLabels;
type Orderability = {
    OrderabilityStatus: OrderabilityCode; CatalogEligible: boolean | number; ProductInactive: boolean | number;
    SupplierInactive: boolean | number; BrandInactive: boolean | number; LegacyRelationship: boolean | number;
    InvalidRelationship: boolean | number; PackagingMissing: boolean | number; BasePriceMissing: boolean | number;
};
const orderabilityFlags: [keyof Omit<Orderability, 'OrderabilityStatus' | 'CatalogEligible'>, OrderabilityCode][] = [
    ['ProductInactive', 'PRODUCT_INACTIVE'], ['SupplierInactive', 'SUPPLIER_INACTIVE'], ['BrandInactive', 'BRAND_INACTIVE'],
    ['LegacyRelationship', 'LEGACY_RELATIONSHIP'], ['InvalidRelationship', 'INVALID_RELATIONSHIP'],
    ['PackagingMissing', 'PACKAGING_MISSING'], ['BasePriceMissing', 'BASE_PRICE_MISSING'],
];
function OrderabilityStatus({ value }: { value?: Partial<Orderability> | null }) {
    if (!value?.OrderabilityStatus) return <span>—</span>;
    const code = value.OrderabilityStatus;
    const issues = orderabilityFlags.filter(([key]) => toBool(value[key] ?? false));
    return <Space size={2} wrap><Tag color={code === 'READY' ? 'green' : code === 'BASE_PRICE_MISSING' || code === 'LEGACY_RELATIONSHIP' ? 'orange' : 'red'}>{orderabilityLabels[code]}</Tag>
        {issues.length > 1 && <Tag>+{number.format(issues.length - 1)} مانع دیگر</Tag>}</Space>;
}
type Row = Partial<Orderability> & {
    ProductID: number; ProductCode: string; Name: string; SupplierName: string;
    BrandName?: string; CategoryName?: string; IsActive: boolean | number;
};
type Fields = {
    SupplierPartyID: number; ProductCode: string; Name: string; ShortName?: string;
    Barcode?: string; MinimumPurchaseQuantity?: number | null; Description?: string; PartyBrandID?: number; ProductCategoryID?: number; IsActive: boolean;
};
type Level = { Position: number; Name: string; Factor: number; CanOrder?: boolean | number };
type Template = { id: number; name: string; levels: Omit<Level, 'Position'>[] };
type ProductFile = { FileID: number; OriginalName: string; IsImage: boolean | number; IsPrimary: boolean | number; SizeBytes: number; MimeType: string; Description?: string | null };
type Detail = {
    product: Row & Omit<Fields, 'IsActive'> & {
        TemplateID?: number | null; CreatedAt: string; CreatedByName?: string; UpdatedAt?: string; UpdatedByName?: string;
    };
    levels: Level[];
    files: ProductFile[];
    shopVisibility: { featured: boolean; recent: boolean };
    orderability?: Orderability | null;
};
type BrandOption = Option & { BrandID?: number; CommercialRelationship?: 'SUPPLIER' | 'SALES_AGENT' | 'CUSTOMER' | null; CommercialVersion?: string;
    CommercialRole?: string | null; LinkActive?: boolean; BrandActive?: boolean; SupplierActive?: boolean; CooperationEndedAt?: string | null;
    Selectable?: boolean; CanManageRelationship?: boolean };
type CategoryOption = Option & { ParentCategoryID?: number | null };
type Lookups = { parties: Option[]; brands: BrandOption[]; categories: CategoryOption[]; filterBrands: Option[]; requiresCategory?: boolean };
type ProductAccess = { create: boolean; edit: boolean; deleteFile: boolean; manageShop: boolean; resolveBrand?: boolean };
type SelectionKey = 'party' | 'brand' | 'category' | 'active' | 'orderability';
type Filters = { code?: string; name?: string } & Partial<Record<SelectionKey, string[]>>;
type SortKey = 'name' | 'code' | 'supplier' | 'brand' | 'category' | 'active';
const emptyLookups: Lookups = { parties: [], brands: [], categories: [], filterBrands: [] };

function problem(error: unknown) {
    if (axios.isAxiosError(error)) {
        const errors = error.response?.data?.errors as Record<string, string[]> | undefined;
        const validation = Object.values(errors ?? {})[0]?.[0];
        if (validation) return validation;
        if (error.response?.status === 403) return 'به این عملیات دسترسی ندارید.';
    }
    return 'عملیات انجام نشد. دوباره تلاش کنید.';
}

function useLookups(party?: number, brand?: number, revision = 0, includeCategoryPolicy = false) {
    const [state, setState] = useState({ data: emptyLookups, failed: false, key: '' });
    const key = JSON.stringify([party, brand, revision, includeCategoryPolicy]);
    useEffect(() => {
        const abort = new AbortController();
        const timer = setTimeout(() => {
            api.get<Lookups>(endpoint + '/lookups', { params: { party, partyBrand: brand, includeCategoryPolicy: includeCategoryPolicy ? 1 : undefined }, signal: abort.signal })
                .then(({ data }) => { if (!abort.signal.aborted) setState({ data, failed: false, key }); })
                .catch(() => { if (!abort.signal.aborted) setState((old) => ({ ...old, failed: true })); });
        }, 200);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [party, brand, revision, key, includeCategoryPolicy]);
    return { ...state, ready: state.key === key && !state.failed };
}

export default function Products({ access }: { access: ProductAccess }) {
    const [filters, setFilters] = useState<Filters>({});
    const reference = useLookups();
    const [query, setQuery] = useState({ page: 1, size: 20, sort: 'name' as SortKey, descending: 0 });
    const [rows, setRows] = useState<{ items: Row[]; total: number }>({ items: [], total: 0 });
    const [revision, reload] = useState(0);
    const [loading, setLoading] = useState(true);
    const [opening, setOpening] = useState(false);
    const [error, setError] = useState('');
    const [editing, setEditing] = useState<Detail | null | undefined>();
    const [feedback, holder] = message.useMessage();

    useEffect(() => {
        const abort = new AbortController();
        setLoading(true);
        const timer = setTimeout(() => {
            api.get(endpoint + '/data', { params: { filters, ...query }, signal: abort.signal })
                .then(({ data }) => { if (!abort.signal.aborted) { setRows(data); setError(''); } })
                .catch((failure) => { if (!abort.signal.aborted) setError(problem(failure)); })
                .finally(() => { if (!abort.signal.aborted) setLoading(false); });
        }, 220);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [filters, query, revision]);

    function filter<K extends keyof Filters>(key: K, value: Filters[K]) {
        setFilters((old) => ({ ...old, [key]: value }));
        setQuery((old) => ({ ...old, page: 1 }));
    }

    function selectionHeader(label: string, key: SelectionKey, options: Option[]) {
        return <FilterHeader label={label}>
            <MultiSelectFilterInput label={label} value={filters[key]}
                options={options.map(({ value, label }) => ({ value: String(value), label }))}
                onChange={values => filter(key, values)} />
        </FilterHeader>;
    }

    async function open(id: number) {
        setOpening(true);
        try {
            const { data } = await api.get<Detail>(endpoint + '/' + id);
            setEditing(data);
        } catch (failure) {
            feedback.error(problem(failure));
        } finally {
            setOpening(false);
        }
    }

    const sortable = (key: SortKey) => ({
        key, sorter: true,
        sortOrder: query.sort === key ? (query.descending ? 'descend' : 'ascend') as 'descend' | 'ascend' : null,
    });
    const columns: TableProps<Row>['columns'] = [
        { title: 'ردیف', key: 'row', width: 65, render: (_, __, index) => number.format((query.page - 1) * query.size + index + 1) },
        { title: <FilterHeader label="کد کالا"><TextFilterInput value={filters.code} onChange={(value) => filter('code', value)} /></FilterHeader>,
            dataIndex: 'ProductCode', ...sortable('code') },
        { title: <FilterHeader label="نام کالا"><TextFilterInput value={filters.name} onChange={(value) => filter('name', value)} /></FilterHeader>,
            dataIndex: 'Name', ...sortable('name') },
        { title: <FilterHeader label="تأمین‌کننده">
            <PartyAutocomplete<number[]> aria-label="فیلتر تأمین‌کننده" mode="multiple" size="small"
                searchUrl={endpoint + '/lookups?suppliersOnly=1'} style={{ width: '100%' }} maxCount={100} maxTagCount="responsive"
                value={(filters.party ?? []).map(Number)} onChange={values => filter('party', values.map(String))} />
        </FilterHeader>, dataIndex: 'SupplierName', ...sortable('supplier') },
        { title: selectionHeader('برند', 'brand', reference.data.filterBrands), dataIndex: 'BrandName', ...sortable('brand') },
        { title: selectionHeader('گروه', 'category', reference.data.categories), dataIndex: 'CategoryName', ...sortable('category') },
        { title: selectionHeader('وضعیت', 'active', [{ value: 1, label: 'فعال' }, { value: 0, label: 'غیرفعال' }]), ...sortable('active'),
            render: (_, row) => <Tag color={toBool(row.IsActive) ? 'green' : undefined}>{toBool(row.IsActive) ? 'فعال' : 'غیرفعال'}</Tag> },
        { title: <FilterHeader label="وضعیت سفارش‌گیری"><MultiSelectFilterInput label="وضعیت سفارش‌گیری" value={filters.orderability}
            options={Object.entries(orderabilityLabels).map(([value, label]) => ({ value, label }))} onChange={values => filter('orderability', values)} /></FilterHeader>,
            key: 'orderability', width: 220, render: (_, row) => <OrderabilityStatus value={row} /> },
        { title: 'عملیات', key: 'actions', render: (_, row) => <Button disabled={opening} onClick={() => void open(row.ProductID)}>{access.edit ? 'ویرایش' : 'جزئیات'}</Button> },
    ];
    const columnSettings = useGridColumnSettings('commerce.products.list', columns.map((column) => String(column.key)));

    return <MainLayout>
        <Head title="تعریف کالا" />
        {holder}
        <PageHeader title="تعریف کالا" icon={<AppstoreOutlined />} />
        <Card extra={access.create && <Button type="primary" icon={<PlusOutlined />} disabled={opening} onClick={() => setEditing(null)}>کالای جدید</Button>}>
            <Space wrap style={{ marginBottom: 16 }}>
                <span>{number.format(rows.total)} ردیف</span>
                <Button size="small" disabled={!Object.values(filters).some((value) => value?.length)} onClick={() => {
                    setFilters({});
                    setQuery((old) => ({ ...old, page: 1 }));
                }}>پاک‌کردن فیلترهای جدول</Button>
                {columnSettings.control}
            </Space>
            {(error || reference.failed) && <Alert type="error" showIcon message={error || 'دریافت گزینه‌های فیلتر انجام نشد.'} />}
            <Table rowKey="ProductID" loading={loading} columns={applyGridColumnSettings(columns, columnSettings)} dataSource={rows.items}
                size="middle" tableLayout="fixed" scroll={{ x: 1270 }}
                pagination={{ current: query.page, pageSize: query.size, total: rows.total, showSizeChanger: true, pageSizeOptions: [10, 20, 50, 100] }}
                onChange={(pagination, _, sorter, extra) => {
                    const sort = Array.isArray(sorter) ? sorter[0] : sorter;
                    setQuery({
                        page: extra.action === 'sort' ? 1 : pagination.current ?? 1,
                        size: pagination.pageSize ?? 20,
                        sort: sort.order ? sort.columnKey as SortKey : 'name',
                        descending: sort.order === 'descend' ? 1 : 0,
                    });
                }} />
            <style>{filterHeaderCss}</style>
        </Card>
        {editing !== undefined && <ProductForm initial={editing} access={access} onClose={() => setEditing(undefined)} onSave={() => reload((value) => value + 1)} />}
    </MainLayout>;
}

function ProductForm({ initial, access, onClose, onSave }: { initial: Detail | null; access: ProductAccess; onClose: () => void; onSave: () => void }) {
    const [form] = Form.useForm<Fields>();
    const [detail, setDetail] = useState(initial);
    const id = detail?.product.ProductID;
    const canSave = id ? access.edit : access.create;
    const [tab, setTab] = useState('main');
    const party = Form.useWatch('SupplierPartyID', form);
    const brand = Form.useWatch('PartyBrandID', form);
    const active = Form.useWatch('IsActive', form);
    const [lookupRevision, refreshLookups] = useState(0);
    const [legacyPreview, setLegacyPreview] = useState<LegacyBrandSelection[]>();
    const lookups = useLookups(party, brand, lookupRevision, true);
    useEffect(() => {
        if (lookups.ready && form.getFieldValue('ProductCategoryID') != null) {
            void form.validateFields(['ProductCategoryID']).catch(() => undefined);
        }
    }, [form, lookups.ready, lookups.data.categories]);
    const brandOption = lookups.ready ? lookups.data.brands.find(option => Number(option.value) === Number(brand)) : undefined;
    const legacy = !!brandOption && brandOption.CommercialRelationship === null;
    const invalidBrand = !!brandOption && (!toBool(brandOption.LinkActive ?? false) || !toBool(brandOption.BrandActive ?? false) || !toBool(brandOption.SupplierActive ?? false) || !!brandOption.CooperationEndedAt || (!legacy && brandOption.CommercialRelationship !== 'SUPPLIER'));
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [feedback, holder] = message.useMessage();

    async function perform(action: () => Promise<void>) {
        setBusy(true);
        setError('');
        try {
            await action();
            feedback.success('تغییرات ذخیره شد.');
            return true;
        } catch (failure) {
            setError(problem(failure));
            return false;
        } finally {
            setBusy(false);
        }
    }

    const accept = (data: Detail) => { setDetail(data); onSave(); };
    const saveMain = (values: Fields) => perform(async () => {
        const { data } = id ? await api.put(endpoint + '/' + id, values) : await api.post(endpoint, values);
        const response = await api.get<Detail>(endpoint + '/' + data.ProductID);
        accept(response.data);
    });

    const selected = detail?.product;
    const partyOptions = selected ? [{ value: Number(selected.SupplierPartyID), label: selected.SupplierName }] : [];
    const categoryIds = new Set(lookups.data.categories.map(category => Number(category.value)));
    const priorCategory = selected?.ProductCategoryID;
    const activating = selected && !toBool(selected.IsActive) && toBool(active);
    const requiresCategory = lookups.ready && lookups.data.requiresCategory && (!selected || activating || priorCategory != null);
    const categoryTree = lookups.data.categories.map(category => ({
        id: Number(category.value), value: Number(category.value), title: category.label,
        pId: category.ParentCategoryID != null && categoryIds.has(Number(category.ParentCategoryID))
            ? Number(category.ParentCategoryID) : 0,
    }));
    return <Modal open title={id ? (access.edit ? 'ویرایش کالا' : 'جزئیات کالا') : 'تعریف کالای جدید'} onCancel={() => { if (!busy) onClose(); }}
        width={760} maskClosable={!legacyPreview} keyboard={!legacyPreview} footer={<Button disabled={busy} onClick={onClose}>بستن</Button>}>
        {holder}
        {legacyPreview && party && <LegacyBrandResolutionModal partyId={Number(party)} selection={legacyPreview} onClose={() => setLegacyPreview(undefined)} onResolved={() => {
            refreshLookups(value => value + 1);
            if (id) void api.get<Detail>(endpoint + '/' + id).then(({ data }) => accept(data)).catch(failure => setError(problem(failure)));
        }} />}
        {error && <Alert type="error" showIcon message={error} style={{ marginBottom: 10 }} />}
        <Tabs activeKey={tab} onChange={setTab} items={[
            { key: 'main', label: 'اطلاعات اصلی', forceRender: true, children: <Form form={form} layout="vertical" disabled={busy || !canSave} initialValues={initial ? {
                ...initial.product, SupplierPartyID: Number(initial.product.SupplierPartyID),
                ProductCategoryID: initial.product.ProductCategoryID == null ? undefined : Number(initial.product.ProductCategoryID),
                IsActive: toBool(initial.product.IsActive),
            } : { IsActive: true }} onFinish={(values) => { if (canSave) void saveMain(values); }}>
                {lookups.failed && <Alert type="error" message="دریافت گزینه‌های طرف‌حساب، برند یا گروه انجام نشد." />}
                <Form.Item name="SupplierPartyID" label="تأمین‌کننده" rules={[{ required: true, message: 'طرف‌حساب را انتخاب کنید.' }]}>
                    <PartyAutocomplete<number> disabled={!!id || busy || !canSave} searchUrl={endpoint + '/lookups?suppliersOnly=1'} selectedOptions={partyOptions}
                        placeholder="جست‌وجوی نام یا کد تأمین‌کننده"
                        onChange={() => form.setFieldValue('PartyBrandID', undefined)} />
                </Form.Item>
                <Form.Item name="ProductCode" label="کد کالا" rules={[{ required: true, whitespace: true, message: 'کد کالا را وارد کنید.' }]}><Input maxLength={80} /></Form.Item>
                <Form.Item name="Name" label="نام کالا" rules={[{ required: true, whitespace: true, message: 'نام کالا را وارد کنید.' }]}><Input maxLength={200} /></Form.Item>
                <Form.Item name="ShortName" label="نام کوتاه"><Input maxLength={100} /></Form.Item>
                <Form.Item name="Barcode" label="کد تأمین‌کننده"><Input maxLength={100} /></Form.Item>
                <Form.Item name="MinimumPurchaseQuantity" label="کف تعداد خرید (عدد)">
                    <InputNumber min={1} max={2147483647} precision={0} placeholder="اختیاری" />
                </Form.Item>
                <Form.Item name="PartyBrandID" label="برند"><Select disabled={!party} options={lookups.data.brands.map(option => ({ ...option, disabled: option.Selectable !== undefined && !toBool(option.Selectable) }))} showSearch optionFilterProp="label" allowClear /></Form.Item>
                {brand && !lookups.ready && <Typography.Text type="secondary">در حال بررسی ارتباط تجاری برند…</Typography.Text>}
                {brand && lookups.ready && !brandOption && <Alert type="error" showIcon message="ارتباط برند با تأمین‌کننده معتبر نیست." />}
                {legacy && <Alert type="warning" showIcon message="ارتباط تجاری این برند با تأمین‌کننده تعیین تکلیف نشده است. تا زمان تعیین تکلیف، این کالا در کاتالوگ سفارش‌گیری ویزیتور نمایش داده نمی‌شود."
                    action={access.resolveBrand && canSave && toBool(brandOption?.CanManageRelationship ?? false) && brandOption?.CommercialVersion ?
                        <Button size="small" onClick={() => setLegacyPreview([{ partyBrandId: Number(brandOption.value), version: brandOption.CommercialVersion! }])}>تعیین تکلیف ارتباط برند</Button> : undefined} />}
                {invalidBrand && <Alert type="error" showIcon message="ارتباط برند، برند یا تأمین‌کننده فعال و معتبر نیست." />}
                {brandOption && !legacy && !invalidBrand && <Tag color="green">ارتباط تجاری معتبر تأمین‌کننده</Tag>}
                <Form.Item name="ProductCategoryID" label="گروه" required={Boolean(requiresCategory)}
                    dependencies={['SupplierPartyID', 'IsActive']}
                    rules={[{ validator: (_, value?: number) => {
                        if (!lookups.ready) return Promise.reject(new Error('ابتدا دریافت دسته‌بندی‌های مجاز را کامل کنید.'));
                        if (value == null) return requiresCategory
                            ? Promise.reject(new Error('برای این تأمین‌کننده انتخاب یک گروه مجاز الزامی است.')) : Promise.resolve();
                        const unchangedLegacy = selected && priorCategory != null && Number(priorCategory) === value
                            && !activating && !lookups.data.requiresCategory;
                        return categoryIds.has(value) || unchangedLegacy ? Promise.resolve()
                            : Promise.reject(new Error('این گروه برای تأمین‌کننده انتخاب‌شده مجاز نیست.'));
                    } }]}>
                    <TreeSelect treeData={categoryTree} disabled={!lookups.ready || busy || !canSave}
                    treeDataSimpleMode={{ id: 'id', pId: 'pId', rootPId: 0 }}
                    showSearch={{ treeNodeFilterProp: 'title' }} allowClear /></Form.Item>
                <Form.Item name="Description" label="توضیحات"><Input.TextArea rows={3} maxLength={2000} /></Form.Item>
                <Form.Item name="IsActive" label="فعال" valuePropName="checked"><Switch /></Form.Item>
                {detail?.orderability && <Alert type={detail.orderability.OrderabilityStatus === 'READY' ? 'success' : 'warning'} showIcon style={{ marginBottom: 10 }}
                    message={<Space wrap>وضعیت سفارش‌گیری کالای ثبت‌شده <OrderabilityStatus value={detail.orderability} /></Space>}
                    description={<Space direction="vertical" size={4}>
                        {orderabilityFlags.filter(([key]) => toBool(detail.orderability![key])).map(([, code]) => <span key={code}>{orderabilityLabels[code]}</span>)}
                        <span>{toBool(detail.orderability.CatalogEligible) ? 'از نظر عمومی در دامنه قابل نمایش ویزیتور است.' : 'مانع عمومی نمایش در کاتالوگ ویزیتور وجود دارد.'} {toBool(detail.orderability.BasePriceMissing) && 'نبود قیمت پایه به‌تنهایی مانع نمایش کالا نیست.'}</span>
                        <span>محدودیت‌های اختصاصی مشتری و ویزیتور هنگام سفارش‌گیری بررسی می‌شوند.</span>
                    </Space>} />}
                {selected && <div style={{ marginBottom: 12 }}>
                    <div>ایجاد · {selected.CreatedByName ?? '—'} · <bdi>{gregorianToJalaliDateTimeDisplay(selected.CreatedAt)}</bdi></div>
                    <div>آخرین ویرایش · {selected.UpdatedAt ? <>{selected.UpdatedByName ?? '—'} · <bdi>{gregorianToJalaliDateTimeDisplay(selected.UpdatedAt)}</bdi></> : 'ثبت نشده'}</div>
                </div>}
                {canSave && <Button type="primary" htmlType="submit" loading={busy} disabled={!lookups.ready}>ذخیره اطلاعات کالا</Button>}
            </Form> },
            { key: 'packaging', label: 'بسته‌بندی', disabled: !id, children: detail && <ProductPackaging detail={detail} canEdit={access.edit} busy={busy} save={(values) => perform(async () => {
                const { data } = await api.put<Detail>(endpoint + '/' + id + '/packaging', values);
                accept(data);
            })} /> },
            { key: 'files', label: 'تصاویر', disabled: !id, children: detail && <ProductImages detail={detail} access={access} busy={busy} change={(action) => perform(async () => {
                accept(await action());
            })} /> },
        ]} />
    </Modal>;
}

function ProductPackaging({ detail, canEdit, busy, save }: {
    detail: Detail; canEdit: boolean; busy: boolean;
    save: (values: { template?: number; replace: boolean; orderable: number[] }) => Promise<boolean>;
}) {
    const [templates, setTemplates] = useState<Template[]>([]);
    const [loadError, setLoadError] = useState(false);
    const [replacement, setReplacement] = useState<number>();
    const [orderable, setOrderable] = useState<number[]>(detail.levels.filter((row) => toBool(row.CanOrder)).map((row) => row.Position));

    useEffect(() => {
        if (!canEdit) return;
        const abort = new AbortController();
        api.get(endpoint + '/templates', { signal: abort.signal })
            .then(({ data }) => { if (!abort.signal.aborted) setTemplates(data.templates); })
            .catch(() => { if (!abort.signal.aborted) setLoadError(true); });
        return () => abort.abort();
    }, [canEdit]);
    useEffect(() => {
        setReplacement(undefined);
        setOrderable(detail.levels.filter((row) => toBool(row.CanOrder)).map((row) => row.Position));
    }, [detail.levels]);

    const levels = replacement === 0 ? detail.levels.filter((row) => row.Position === 0)
        : templates.find((item) => item.id === replacement)?.levels.map((row, index, all) => ({ ...row, Position: all.length - index - 1 }))
        ?? detail.levels;
    let total = 1;
    const chain = levels.map((level) => {
        const label = number.format(total) + ' ' + level.Name;
        total *= level.Factor;
        return label;
    }).join(' = ');

    return <Space direction="vertical" style={{ width: '100%' }}>
        {loadError && <Alert type="error" message="دریافت الگوهای بسته‌بندی انجام نشد." />}
        {canEdit && <Select<number> aria-label="الگوی بسته‌بندی" placeholder="انتخاب الگوی جدید" allowClear showSearch optionFilterProp="label" style={{ width: '100%' }} disabled={busy}
            value={replacement}
            options={[{ value: 0, label: 'فقط واحد پایه' }, ...templates.map((item) => ({ value: item.id, label: item.name }))]}
            onChange={(value) => {
                setReplacement(value);
                setOrderable(value === undefined ? detail.levels.filter((row) => toBool(row.CanOrder)).map((row) => row.Position) : [0]);
            }} />}
        <bdi dir="rtl">{chain}</bdi>
        <span>کل واحد پایه در بزرگ‌ترین بسته · {number.format(total)}</span>
        <Checkbox.Group value={orderable} disabled={busy || !canEdit} onChange={(values) => setOrderable(values)}
            options={levels.map((row) => ({ label: row.Name + ' · مجاز برای سفارش', value: row.Position }))} />
        {canEdit && <Button type="primary" loading={busy} onClick={() => void save({ replace: replacement !== undefined, template: replacement || undefined, orderable })}>ذخیره بسته‌بندی</Button>}
    </Space>;
}

function ProductImages({ detail, access, busy, change }: {
    detail: Detail; access: ProductAccess;
    busy: boolean;
    change: (action: () => Promise<Detail>) => Promise<boolean>;
}) {
    const path = endpoint + '/' + detail.product.ProductID;
    const images = detail.files.filter((file) => toBool(file.IsImage));
    const primary = images.find((file) => toBool(file.IsPrimary))?.FileID;
    const [modal, holder] = Modal.useModal();
    const [uploadError, setUploadError] = useState('');
    const [pending, setPending] = useState<AttachmentDraft[]>([]);

    async function upload() {
        if (!pending.length || busy) return;
        setUploadError('');
        const form = new FormData();
        appendAttachmentDrafts(form, pending, 'files');
        if (await change(async () => (await api.post<Detail>(path + '/files', form)).data)) setPending([]);
    }

    function arrange(ids: number[], selected: number) {
        return change(async () => (await api.put<Detail>(path + '/images/order', { images: ids, primary: selected })).data);
    }

    function move(index: number, position: number) {
        if (primary === undefined || index === position) return;
        const ids = images.map((file) => file.FileID);
        const [id] = ids.splice(index, 1);
        ids.splice(position, 0, id);
        void arrange(ids, primary);
    }

    function remove(file: ProductFile) {
        modal.confirm({
            title: 'حذف تصویر', content: file.OriginalName, okText: 'حذف', cancelText: 'انصراف', centered: true,
            onOk: () => change(async () => (await api.delete<Detail>(path + '/files/' + file.FileID)).data),
        });
    }

    const descriptionEditor = (file: ProductFile) => (
        <AttachmentDescription value={file.Description} disabled={busy} onSave={access.edit ? async (description, expectedDescription) => {
            if (!await change(async () => (await api.put<Detail>(path + '/files/' + file.FileID + '/description', {
                description, expectedDescription,
            })).data)) throw new Error('ذخیرهٔ توضیح انجام نشد.');
        } : undefined} />
    );

    return <Space direction="vertical" size="large" style={{ width: '100%' }}>
        {holder}
        <Card size="small" title="نمایش در صفحه اصلی فروشگاه">
            <Space wrap size="middle">
                {([['featured', 'نمایش در محصولات منتخب'], ['recent', 'نمایش در جدیدترین محصولات']] as const).map(([key, label]) =>
                    <Checkbox key={key} checked={detail.shopVisibility[key]} disabled={busy || !access.manageShop}
                        onChange={(event) => {
                            const visibility = detail.shopVisibility;
                            const checked = event.target.checked;
                            void change(async () => (await api.put<Detail>(path + '/shop-visibility', {
                                ...visibility, [key]: checked, expectedFeatured: visibility.featured, expectedRecent: visibility.recent,
                            })).data);
                        }}>{label}</Checkbox>)}
            </Space>
        </Card>
        <section>
            <h3>تصاویر ({number.format(images.length)} از ۱۰)</h3>
            {access.edit && <p id="product-image-limits">فرمت‌های مجاز JPG، JPEG، PNG و WebP هستند. حجم هر تصویر باید کمتر از ۵۰۰ کیلوبایت باشد.</p>}
            {uploadError && <Alert type="error" showIcon message={uploadError} />}
            {access.edit && <>
                <AttachmentQueue items={pending} onChange={setPending} onError={(error) => setUploadError(error ?? '')}
                    accept=".jpg,.jpeg,.png,.webp" label="افزودن تصاویر" maxFiles={10 - images.length} maxDescription={1000} disabled={busy}
                    validateFile={(file) => file.size >= 500 * 1024 || !/\.(jpe?g|png|webp)$/i.test(file.name) ? `فرمت یا حجم «${file.name}» مجاز نیست.` : null} />
                {pending.length > 0 && <Space wrap style={{ marginTop: 8 }}>
                    <Button type="primary" loading={busy} onClick={() => void upload()}>ثبت تصاویر</Button>
                    <Button disabled={busy} onClick={() => { setPending([]); setUploadError(''); }}>انصراف</Button>
                </Space>}
            </>}
            {images.map((file, index) => <Card key={file.FileID} size="small" style={{ marginTop: 8 }}>
                <Space wrap>
                    <Image src={path + '/files/' + file.FileID} alt={file.OriginalName} width={60} />
                    <span>{file.OriginalName}</span>
                    <Typography.Text type="secondary">{attachmentFileSize(Number(file.SizeBytes))} · {file.MimeType}</Typography.Text>
                    {toBool(file.IsPrimary) ? <Tag color="blue">تصویر اصلی</Tag> : access.edit && <Button disabled={busy} onClick={() => void arrange(images.map((item) => item.FileID), file.FileID)}>تصویر اصلی شود</Button>}
                    {access.edit && <label>ترتیب نمایش{' '}
                        <Select aria-label={'ترتیب نمایش ' + file.OriginalName} value={index} disabled={busy || images.length < 2 || primary === undefined}
                            options={images.map((_, position) => ({ value: position, label: number.format(position + 1) }))}
                            onChange={(position) => move(index, position)} />
                    </label>}
                    {access.deleteFile && <Button danger disabled={busy} onClick={() => remove(file)}>حذف</Button>}
                </Space>
                <div style={{ marginTop: 6 }}>
                    {descriptionEditor(file)}
                </div>
            </Card>)}
            {detail.files.filter((file) => !toBool(file.IsImage)).map((file) => (
                <Card key={file.FileID} size="small" style={{ marginTop: 8 }}>
                    <Space wrap>
                        <a href={path + '/files/' + file.FileID}>{file.OriginalName}</a>
                        <Typography.Text type="secondary">{attachmentFileSize(Number(file.SizeBytes))} · {file.MimeType}</Typography.Text>
                        {access.deleteFile && <Button danger disabled={busy} onClick={() => remove(file)}>حذف</Button>}
                    </Space>
                    {descriptionEditor(file)}
                </Card>
            ))}
        </section>
    </Space>;
}
