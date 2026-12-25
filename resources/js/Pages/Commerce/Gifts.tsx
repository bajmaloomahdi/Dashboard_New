import PreferenceTable from '../../Components/PreferenceTable';
import { DocumentAuditHeader, documentAuditColumns, emptyAuditFilters, provinceLabels, type DocumentAudit, type RuleProvince } from './RuleDocumentCreation';
import OrderSimulator, { type RulePreview } from './OrderSimulator';
import { DocumentFilterHeader, emptyDocumentFilters, type DocumentFilterOptions } from './DocumentFilterHeader';
import { GiftOutlined, PlusOutlined } from '@ant-design/icons';
import { Head } from '@inertiajs/react';
import { Alert, Button, Card, Descriptions, Form, Input, InputNumber, Modal, Select, Space, Steps, Switch, Tabs, Tag, TreeSelect, message } from 'antd';
import Table from '../../Components/GridTable';
import type { TableProps } from 'antd';
import axios from 'axios';
import { registerIdleHttpClient } from '../../Utils/idleSession';
import { useEffect, useState } from 'react';
import DatePicker from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import persianFa from 'react-date-object/locales/persian_fa';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, filterHeaderCss } from '../../Components/Crm/tableFilters';
import PageHeader from '../../Components/PageHeader';
import MainLayout from '../../Layouts/MainLayout';
import { dateToGregorianISO, gregorianToJalaliDisplay, toEnglishDigits } from '../../Utils/jalali';
import { giftPurchaseQuantityLabel } from '../../Utils/giftTierQuantity';
import { toBool } from '../../Utils/bool';
import { useRuleEditorGuard } from './useRuleEditorGuard';
import SupplierRuleSelect, { supplierSelectionForSave, type RuleSupplier } from './SupplierRuleSelect';
import PartyAutocomplete from '../../Components/PartyAutocomplete';

const api = axios.create({ baseURL: '/commerce/gifts', headers: { Accept: 'application/json' } });
registerIdleHttpClient(api);
const paymentOptions = [{ value: 'CASH', label: 'نقدی' }, { value: 'NON_CASH', label: 'غیرنقدی' }];
const statuses = { DRAFT: 'پیش‌نویس', APPROVED: 'تأییدشده', CANCELLED: 'ابطال‌شده' };
const methods = { TIERED: 'پلکانی', MULTIPLE: 'ضریبی' };
type Status = keyof typeof statuses;
type Method = keyof typeof methods;
type Option = { value: number; label: string };
type Model = { ModelID: number; Title: string; IsActive: boolean; ModelVersionID: number; VersionNumber: number; Method: Method;
    Tiers: { MinQuantity: number; GiftQuantity: number; MaxQuantity?: number | null }[] };
type GiftDocument = DocumentAudit & { DocumentID: number; Description: string; StartsOn: string; EndsOn: string | null; Notes?: string; Status: Status; Priorities?: string | null };
type Rule = { RuleID: number; ModelVersionID: number; ModelTitle: string; VersionNumber: number; Scope: 'SINGLE' | 'BASKET' | 'GROUP'; ProductCategoryID?: number; CategoryName?: string;
    RuleSuppliers?: RuleSupplier[]; RuleProvinces?: RuleProvince[]; RuleBrands: { BrandID: number; Name: string }[]; RuleCategories: { ProductCategoryID: number; DisplayName: string }[];
    PaymentMethod?: string; BrandID?: number; PurchaseUnitID: number; GiftProductID: number | null; GiftProductName: string; GiftUnitID: number;
    PurchaseUnit: string; GiftUnit: string; Priority: number; IsActive: boolean;
    Products: { ProductID: number; Name: string }[]; Types: { PartyTypeID: number }[]; Activities: { ActivityID: number }[] };
type Detail = { document: GiftDocument; rules: Rule[] };
type Lookups = {
    products: { ProductID: number; ProductCode: string; Name: string }[];
    brands: { BrandID: number; Name: string }[]; suppliers?: RuleSupplier[];
    types: { PartyTypeID: number; DisplayName: string }[];
    activities: { ActivityID: number; DisplayName: string }[];
    categories: { ProductCategoryID: number; ParentCategoryID: number | null; DisplayName: string }[];
    units: { ProductID: number; PackagingTypeID: number; Name: string; IsBase: boolean }[];
};
type HeaderInput = { description: string; startsOn: string; endsOn?: string; notes?: string };
type ModelTierInput = { min: number; max?: number | null; gift: number };
type ModelInput = { model?: number; title: string; method: Method; tiers: ModelTierInput[] };
type RuleInput = { version?: number; scope: 'SINGLE' | 'BASKET'; brands?: number[]; categories?: number[]; suppliers?: number[]; provinces?: number[]; payment?: string; giftSource?: 'SAME' | 'FIXED'; products: Option[]; giftProduct?: Option;
    purchaseUnit?: number; giftUnit?: number; priority: number; active: boolean; types: number[]; activities: number[] };
const emptyLookups: Lookups = { products: [], categories: [], brands: [], types: [], activities: [], units: [] };
const required = [{ required: true, message: 'این فیلد الزامی است.' }];
const number = new Intl.NumberFormat('fa-IR');
const maxQuantity = 2147483647;
const quantityRules = [...required, {
    validator: (_: unknown, value: number | null | undefined) => value == null
        || (Number.isInteger(value) && value >= 1 && value <= maxQuantity)
        ? Promise.resolve() : Promise.reject(new Error('یک عدد صحیح مثبت در محدوده مجاز وارد کنید.')),
}];
const tierQuantityInput = {
    formatter: (value: number | string | undefined, info: { userTyping: boolean; input: string }) =>
        info.userTyping ? info.input : value == null || value === '' ? '' : number.format(Number(value)),
    parser: (value: string | undefined) => toEnglishDigits(value ?? '').replace(/[,٬\s]/g, '').replace('٫', '.'),
};
const tierSummary = (tier: Model['Tiers'][number], method: Method) =>
    giftPurchaseQuantityLabel(tier.MinQuantity, tier.MaxQuantity, method) + ' خرید ← ' + number.format(tier.GiftQuantity) + ' جایزه';
const dateLabel = (value?: string | null) => value ? gregorianToJalaliDisplay(value.slice(0, 10)) : '—';

function errorText(error: unknown) {
    if (axios.isAxiosError(error)) {
        const status = error.response?.status;
        if (status === 403) return 'مجوز انجام این عملیات را ندارید.';
        if (error.response?.data?.errors) return 'فیلدهای فرم را بررسی کنید.';
        if (error.response?.data?.message) return error.response.data.message;
    }
    return 'عملیات انجام نشد. دوباره تلاش کنید.';
}

function PersianDate({ value, onChange, label, optional }: {
    value?: string; onChange?: (value?: string) => void; label: string; optional?: boolean;
}) {
    return <DatePicker calendar={persian} locale={persianFa} format="YYYY/MM/DD"
        value={value ? new Date(value.slice(0, 10) + 'T12:00:00') : null}
        onChange={(date) => onChange?.(dateToGregorianISO(date?.toDate() ?? null) ?? '')}
        calendarPosition="bottom-right" zIndex={1200}
        render={(display: string, open: () => void) => <Input readOnly value={display}
            aria-label={label} aria-required={!optional} placeholder="انتخاب تاریخ" onClick={open}
            onKeyDown={(event) => {
                if (event.key === 'Enter' || event.key === ' ') {
                    event.preventDefault();
                    open();
                }
            }}
            suffix={optional && value ? <Button type="text" size="small" aria-label="پاک‌کردن تاریخ پایان"
                onClick={(event) => { event.stopPropagation(); onChange?.(''); }}>×</Button> : undefined} />} />;
}

export default function Gifts({ permissions, canSimulate = false, canSearchParties = false, provinces = [] }: { permissions: string[]; canSimulate?: boolean; canSearchParties?: boolean; provinces?: RuleProvince[] }) {
    const canEdit = permissions.includes('COMMERCE_GIFT_EDIT');
    const [documents, setDocuments] = useState<GiftDocument[]>([]);
    const [models, setModels] = useState<Model[]>([]);
    const [detail, setDetail] = useState<Detail>();
    const [rulePreview, setRulePreview] = useState<RulePreview>();
    const [editor, setEditor] = useState<'header' | 'model' | 'rule'>();
    const [ruleId, setRuleId] = useState<number>();
    const [savedSuppliers, setSavedSuppliers] = useState<RuleSupplier[]>([]);
    const [query, setQuery] = useState({ page: 1, size: 20, search: '', statuses: [] as string[], ...emptyDocumentFilters, ...emptyAuditFilters, sort: 'id', direction: 'descend' });
    const [filterOptions, setFilterOptions] = useState<DocumentFilterOptions>(emptyDocumentFilters);
    const [rulePriorities, setRulePriorities] = useState<string[]>([]);
    const [total, setTotal] = useState(0);
    const [refresh, setRefresh] = useState(0);
    const [loading, setLoading] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [search, setSearch] = useState('');
    const [giftSearch, setGiftSearch] = useState('');
    const [giftProducts, setGiftProducts] = useState<Lookups['products']>([]);
    const [giftPackaging, setGiftPackaging] = useState<{ productId: number; units: Lookups['units'] }>();
    const [lookups, setLookups] = useState(emptyLookups);
    const [header] = Form.useForm<HeaderInput>();
    const [model] = Form.useForm<ModelInput>();
    const [rule] = Form.useForm<RuleInput>();
    const scope = Form.useWatch('scope', rule);
    const giftSource = Form.useWatch('giftSource', rule);
    const method = Form.useWatch('method', model);
    const members = Form.useWatch('products', rule);
    const giftChoice = Form.useWatch('giftProduct', rule);
    const brandIds = (Form.useWatch('brands', rule) ?? []).join(',');
    const categoryIds = (Form.useWatch('categories', rule) ?? []).join(',');
    const supplierIds = (Form.useWatch('suppliers', rule) ?? []).join(',');
    const groupBasket = scope === 'BASKET' && Boolean(categoryIds) && !members?.length;
    const memberIds = (members ?? []).map((item: Option) => item.value).join(',');
    const purchasedId = scope === 'SINGLE' ? members?.[0]?.value : undefined;
    const giftId = giftChoice ? Number(giftChoice.value) : undefined;
    const guard = useRuleEditorGuard(Boolean(editor), busy, () => setEditor(undefined));
    const [modal, modalHolder] = Modal.useModal();
    const [toast, toastHolder] = message.useMessage();

    useEffect(() => {
        const abort = new AbortController();
        setLoading(true);
        const timeout = setTimeout(() => {
            api.get('/documents', { params: query, signal: abort.signal }).then(({ data }) => {
                setDocuments(data.items); setTotal(data.total);
                setFilterOptions({ priorities: data.priorities.map(String), endDates: data.endDates.map((date: string | null) => date ?? 'NONE'), startDates: data.startDates });
            }).catch((failure) => { if (!abort.signal.aborted) setError(errorText(failure)); })
                .finally(() => { if (!abort.signal.aborted) setLoading(false); });
        }, 180);
        return () => { clearTimeout(timeout); abort.abort(); };
    }, [query, refresh]);

    useEffect(() => {
        const abort = new AbortController();
        api.get('/models', { signal: abort.signal }).then(({ data }) => setModels(data.items))
            .catch((failure) => { if (!abort.signal.aborted) setError(errorText(failure)); });
        return () => abort.abort();
    }, [refresh]);

    useEffect(() => {
        if (editor !== 'rule') return;
        const abort = new AbortController();
        const timeout = setTimeout(() => {
            const params = new URLSearchParams({ search, includeSelected: '1' });
            brandIds.split(',').filter(Boolean).forEach((id) => params.append('brands[]', id));
            categoryIds.split(',').filter(Boolean).forEach((id) => params.append('categories[]', id));
            supplierIds.split(',').filter(Boolean).forEach((id) => params.append('suppliers[]', id));
            memberIds.split(',').filter(Boolean)
                .forEach((id) => params.append('selected[]', id));
            api.get<Lookups>('/lookups', { params, signal: abort.signal }).then(({ data }) => {
                if (abort.signal.aborted) return;
                setLookups(data);
                const validProducts = new Set(data.products.map((item) => Number(item.ProductID)));
                const current = rule.getFieldValue('products') ?? [];
                const valid = current.filter((item: Option) => validProducts.has(Number(item.value)));
                if (valid.length !== current.length) rule.setFieldsValue({ products: valid, purchaseUnit: undefined });
                const chosen = (rule.getFieldValue('categories') ?? []) as number[];
                const validCategories = chosen.filter((id) => data.categories.some((item) => Number(item.ProductCategoryID) === Number(id)));
                if (validCategories.length !== chosen.length) rule.setFieldValue('categories', validCategories);
            }).catch((failure) => { if (!abort.signal.aborted) toast.error(errorText(failure)); });
        }, 180);
        return () => { clearTimeout(timeout); abort.abort(); };
    }, [editor, search, brandIds, categoryIds, supplierIds, memberIds, rule, toast]);

    useEffect(() => {
        if (editor !== 'rule') return;
        const abort = new AbortController();
        const timeout = setTimeout(() => {
            const params = new URLSearchParams({ search: giftSearch, includeSelected: '1' });
            if (giftId) params.append('selected[]', String(giftId));
            api.get<Lookups>('/lookups', { params, signal: abort.signal })
                .then(({ data }) => {
                    if (abort.signal.aborted) return;
                    setGiftProducts(data.products);
                    if (!giftId || Number(rule.getFieldValue('giftProduct')?.value) !== giftId) return;
                    const units = data.units.filter((unit) => Number(unit.ProductID) === giftId);
                    setGiftPackaging({ productId: giftId, units });
                    const base = units.find((unit) => toBool(unit.IsBase));
                    if (rule.getFieldValue('giftUnit') == null && base) {
                        rule.setFieldValue('giftUnit', Number(base.PackagingTypeID));
                    }
                })
                .catch((failure) => { if (!abort.signal.aborted) toast.error(errorText(failure)); });
        }, 180);
        return () => { clearTimeout(timeout); abort.abort(); };
    }, [editor, giftSearch, giftId, rule, toast]);

    async function run(operation: () => Promise<void>) {
        setBusy(true); setError('');
        try { await operation(); } catch (failure) { toast.error(errorText(failure)); } finally { setBusy(false); }
    }

    async function loadDocument(id: number) {
        const { data } = await api.get<Detail>('/documents/' + id);
        setRulePriorities([]);
        setDetail(data);
    }

    function openHeader(selected?: GiftDocument) {
        guard.reset(); header.resetFields();
        if (selected) header.setFieldsValue({ description: selected.Description, startsOn: selected.StartsOn.slice(0, 10),
            endsOn: selected.EndsOn?.slice(0, 10), notes: selected.Notes });
        setEditor('header');
    }

    function openModel(selected?: Model) {
        guard.reset(); model.resetFields();
        model.setFieldsValue({ model: selected?.ModelID, title: selected?.Title, method: selected?.Method ?? 'TIERED',
            tiers: selected?.Tiers.map((tier) => ({ min: tier.MinQuantity, max: tier.MaxQuantity ?? null, gift: tier.GiftQuantity })) ?? [{ min: 1, gift: 1 }] });
        setEditor('model');
    }

    async function showRuleDetails(row: Rule) {
        const { data } = await api.get('/lookups');
        const modelVersion = models.find((item) => Number(item.ModelVersionID) === Number(row.ModelVersionID));
        const identifier = (value: number | string) => new Intl.NumberFormat('fa-IR', { useGrouping: false, maximumFractionDigits: 4 }).format(Number(value));
        const fields = [
            ['شماره قانون', identifier(row.RuleID)],
            ['مدل و نسخه', row.ModelTitle + ' · ' + identifier(row.VersionNumber)],
            ['وضعیت', toBool(row.IsActive) ? 'فعال' : 'غیرفعال'],
            ['اولویت', identifier(row.Priority)],
            ['تأمین‌کنندگان', row.RuleSuppliers?.map((item) => item.Name).join('، ') || 'همه تأمین‌کنندگان'],
            ['استان‌ها', row.RuleProvinces?.map((item) => item.DisplayName).join('، ') || 'همه استان‌ها'],
            ['برند', row.RuleBrands?.length ? row.RuleBrands.map((item) => item.Name).join('، ') : row.BrandID == null ? 'همه برندها' : data.brands.find((item: { BrandID: number }) => Number(item.BrandID) === Number(row.BrandID))?.Name ?? identifier(row.BrandID)],
            ['نحوه پرداخت', row.PaymentMethod === 'CASH' ? 'نقدی' : row.PaymentMethod === 'NON_CASH' ? 'غیرنقدی' : 'همه روش‌ها'],
            ['کالاهای مشمول', row.Products.map((item) => item.Name).join('، ') || 'طبق گروه انتخاب‌شده'],
            ['نوع طرف‌حساب', row.Types.map(({ PartyTypeID }) => data.types.find((item: { PartyTypeID: number }) => Number(item.PartyTypeID) === Number(PartyTypeID))?.DisplayName ?? identifier(PartyTypeID)).join('، ') || 'بدون محدودیت'],
            ['فعالیت طرف‌حساب', row.Activities.map(({ ActivityID }) => data.activities.find((item: { ActivityID: number }) => Number(item.ActivityID) === Number(ActivityID))?.DisplayName ?? identifier(ActivityID)).join('، ') || 'بدون محدودیت'],

            ['نوع قانون', row.Scope === 'SINGLE' ? 'تک‌کالایی' : 'سبد کالا'],
            ['گروه مشمول', row.RuleCategories?.length ? row.RuleCategories.map((item) => item.DisplayName).join('، ') : row.CategoryName ?? (row.ProductCategoryID ? identifier(row.ProductCategoryID) : '—')],
            ['واحد خرید', row.PurchaseUnit],
            ['کالای جایزه', row.GiftProductName],
            ['بسته‌بندی جایزه', row.GiftUnit],
            ['روش مدل', modelVersion ? methods[modelVersion.Method] : '—'],
            ['پله‌ها و نسبت‌ها', modelVersion?.Tiers.map((tier) => tierSummary(tier, modelVersion.Method)).join('، ') ?? '—'],
        ];
        modal.info({
            centered: true, width: 690, title: 'جزئیات شرایط قانون', okText: 'بستن',
            content: <Descriptions size="small" column={1} bordered
                items={fields.map(([label, value]) => ({ key: label, label, children: value }))} />,
        });
    }

    function openRule(selected?: Rule) {
        guard.reset(); rule.resetFields();
        setRuleId(selected?.RuleID); setSavedSuppliers(selected?.RuleSuppliers ?? []);
        setSearch(''); setGiftSearch(''); setLookups(emptyLookups); setGiftProducts([]); setGiftPackaging(undefined);
        rule.setFieldsValue(selected ? {
            version: selected.ModelVersionID, scope: selected.Scope === 'SINGLE' ? 'SINGLE' : 'BASKET', brands: selected.RuleBrands?.length ? selected.RuleBrands.map((item) => Number(item.BrandID)) : selected.BrandID ? [Number(selected.BrandID)] : [],
            suppliers: selected.RuleSuppliers?.map((item) => Number(item.SupplierPartyID)) ?? [],
            provinces: selected.RuleProvinces?.map((item) => Number(item.ProvinceID)) ?? [],
            products: selected.Products.map((item) => ({ value: item.ProductID, label: item.Name })),
            categories: selected.RuleCategories?.length ? selected.RuleCategories.map((item) => Number(item.ProductCategoryID)) : selected.ProductCategoryID ? [Number(selected.ProductCategoryID)] : [], payment: selected.PaymentMethod ?? undefined,
            giftSource: selected.GiftProductID === null ? 'SAME' : 'FIXED',
            giftProduct: selected.GiftProductID === null ? undefined : { value: Number(selected.GiftProductID), label: selected.GiftProductName },
            purchaseUnit: Number(selected.PurchaseUnitID), giftUnit: selected.GiftProductID === null ? undefined : Number(selected.GiftUnitID), priority: selected.Priority,
            active: toBool(selected.IsActive), types: selected.Types.map((item) => item.PartyTypeID),
            activities: selected.Activities.map((item) => item.ActivityID),
        } : { scope: 'SINGLE', giftSource: 'FIXED', products: [], suppliers: [], provinces: [], priority: 1, active: true, types: [], activities: [] });
        setEditor('rule');
    }

    const documentPath = detail ? '/documents/' + detail.document.DocumentID : '';
    const draft = detail?.document.Status === 'DRAFT' && canEdit;
    const listedProductOptions = lookups.products.map((item) => ({ value: item.ProductID, label: item.ProductCode + ' · ' + item.Name }));
    const productOptions = (current: Option[]) => [...current, ...listedProductOptions.filter((item) => !current.some((option) => option.value === item.value))];
    const unitOptions = (product?: number) => lookups.units.filter((unit) => Number(unit.ProductID) === Number(product))
        .map((unit) => ({ value: Number(unit.PackagingTypeID), label: unit.Name }));
    const giftUnits = giftPackaging?.productId === giftId ? giftPackaging?.units ?? [] : [];
    const giftUnitOptions = giftUnits.map((unit) => ({ value: Number(unit.PackagingTypeID), label: unit.Name }));
    const onGridChange: TableProps<GiftDocument>['onChange'] = (page, _, sort) => {
        const field = Array.isArray(sort) ? sort[0] : sort;
        setQuery((old) => ({ ...old, page: page.current ?? 1, size: page.pageSize ?? 20,
            sort: field?.order ? String(field.columnKey) : 'id', direction: field?.order ?? 'descend' }));
    };

    const documentFilter = (kind: keyof DocumentFilterOptions, label: string) =>
        <DocumentFilterHeader kind={kind} label={label} value={query[kind]} values={filterOptions[kind]}
            onChange={(values) => setQuery((old) => ({ ...old, page: 1, [kind]: values }))} />;

    return <MainLayout>
        <Head title="جوایز فروش" />
        <style>{filterHeaderCss}</style>
        <section dir="rtl">
            {modalHolder}{toastHolder}
            <PageHeader title="جوایز فروش" icon={<GiftOutlined />} />
            {error && <Alert type="error" showIcon message={error} />}
            {rulePreview && <Modal open width="min(1320px, 96vw)" title="تست قوانین بخشنامه" footer={<Button onClick={() => setRulePreview(undefined)}>بازگشت به بخشنامه</Button>} maskClosable={false} onCancel={() => setRulePreview(undefined)}>
                <OrderSimulator preview={rulePreview} />
            </Modal>}
            {detail ? <Card title="بخشنامه جوایز" extra={<Button disabled={busy} onClick={() => setDetail(undefined)}>بازگشت به فهرست</Button>}>
                <Steps current={1} size="small" items={[{ title: 'سربرگ بخشنامه' }, { title: 'شرایط اجرا' }]} />
                <Space wrap style={{ margin: '16px 0' }}>
                    <strong>{detail.document.Description}</strong>
                    <Tag>{statuses[detail.document.Status]}</Tag>
                    <span>{dateLabel(detail.document.StartsOn)} تا {dateLabel(detail.document.EndsOn)}</span>

                    {detail.document.Notes && <span>{detail.document.Notes}</span>}
                    {draft && <Button disabled={busy} onClick={() => openHeader(detail.document)}>ویرایش سربرگ</Button>}
                </Space>
                <div style={{ marginBottom: 12 }}><Space wrap>
                    {canSimulate && detail.document.Status === 'DRAFT' && <Button onClick={() => setRulePreview({ kind: 'gift', document: detail.document.DocumentID })}>تست تمام قوانین برگه</Button>}
                    {draft && <Button type="primary" icon={<PlusOutlined />} disabled={busy} onClick={() => openRule()}>افزودن قانون</Button>}
                    {(['APPROVED', 'CANCELLED'] as const).filter((status) => status === 'APPROVED'
                        ? detail.document.Status === 'DRAFT' && permissions.includes('COMMERCE_GIFT_APPROVE')
                        : detail.document.Status !== 'CANCELLED' && permissions.includes('COMMERCE_GIFT_CANCEL')).map((status) =>
                        <Button key={status} danger={status === 'CANCELLED'} disabled={busy} onClick={() => modal.confirm({
                            centered: true, title: status === 'APPROVED' ? 'تأیید بخشنامه؟' : 'ابطال بخشنامه؟',
                            okText: 'تأیید', cancelText: 'انصراف',
                            onOk: () => run(async () => {
                                await api.post(documentPath + '/status', { status });
                                await loadDocument(detail.document.DocumentID); setRefresh((value) => value + 1);
                                toast.success('وضعیت بخشنامه تغییر کرد.');
                            }),
                        })}>{status === 'APPROVED' ? 'تأیید بخشنامه' : 'ابطال بخشنامه'}</Button>)}
                </Space></div>
                <DocumentAuditHeader document={detail.document} />
                <Table rowKey="RuleID" size="small" scroll={{ x: 760 }} dataSource={detail.rules.filter((row) => !rulePriorities.length || rulePriorities.includes(String(row.Priority)))} columns={[
                    { title: 'مدل', render: (_, row) => row.ModelTitle + ' · نسخهٔ ' + number.format(row.VersionNumber) },
                    { title: 'خرید', render: (_, row) => (row.RuleCategories?.map((item) => item.DisplayName).join('، ') || row.CategoryName || row.Products.map((item) => item.Name).join('، ')) + ' · ' + row.PurchaseUnit },
                    { title: 'جایزه', render: (_, row) => row.GiftProductName + ' · ' + row.GiftUnit },
                    { title: <DocumentFilterHeader label="اولویت" kind="priorities" value={rulePriorities}
                        values={[...new Set(detail.rules.map((row) => String(row.Priority)))]} onChange={setRulePriorities} />, dataIndex: 'Priority', render: (value) => number.format(value) },
                    { title: 'نحوه پرداخت', render: (_, row) => paymentOptions.find((item) => item.value === row.PaymentMethod)?.label ?? 'همه روش‌ها' },
                    { title: 'وضعیت', render: (_, row) => <Tag color={toBool(row.IsActive) ? 'green' : undefined}>{toBool(row.IsActive) ? 'فعال' : 'غیرفعال'}</Tag> },
                    { title: 'عملیات', render: (_, row) => <Space wrap>
                        <Button size="small" disabled={busy} onClick={() => void run(() => showRuleDetails(row))}>جزئیات</Button>
                        {canSimulate && detail.document.Status === 'DRAFT' && <Button size="small" onClick={() => setRulePreview({ kind: 'gift', document: detail.document.DocumentID, rule: row.RuleID })}>تست قانون</Button>}
                        {draft && <>
                        <Button size="small" disabled={busy} onClick={() => openRule(row)}>ویرایش</Button>
                        <Button size="small" danger disabled={busy} onClick={() => modal.confirm({
                            centered: true, title: 'حذف قانون؟', okText: 'حذف', cancelText: 'انصراف',
                            onOk: () => run(async () => {
                                await api.delete(documentPath + '/rules/' + row.RuleID); await loadDocument(detail.document.DocumentID);
                                toast.success('قانون حذف شد.');
                            }),
                        })}>حذف</Button>
                            </>}
                    </Space> },
                ]} />
            </Card> : <Tabs items={[
                { key: 'documents', label: 'بخشنامه‌ها', children: <Card>
                    {canEdit && <Button type="primary" icon={<PlusOutlined />} onClick={() => openHeader()}>بخشنامه جدید</Button>}
                    <PreferenceTable<GiftDocument> gridKey="commerce.gifts.documents" rowKey="DocumentID" size="small" loading={loading} scroll={{ x: 1830 }} dataSource={documents} onChange={onGridChange}
                        pagination={{ current: query.page, pageSize: query.size, total, showSizeChanger: true }} columns={[
                        { key: 'row', title: 'ردیف', width: 65, render: (_, __, index) => number.format((query.page - 1) * query.size + index + 1) },
                        { key: 'id', sorter: true, title: 'شماره بخشنامه', dataIndex: 'DocumentID', width: 110 },
                            { key: 'description', title: <FilterHeader label="شرح"><TextFilterInput value={query.search} onChange={(search) => setQuery((old) => ({ ...old, search: search.slice(0, 200), page: 1 }))} /></FilterHeader>, dataIndex: 'Description', sorter: true },
                        { key: 'date', title: documentFilter('startDates', 'تاریخ شروع'), dataIndex: 'StartsOn', render: dateLabel, sorter: true },
                        ...documentAuditColumns<GiftDocument>(query, filters => setQuery(old => ({ ...old, ...filters, page: 1 }))),
                        { key: 'EndsOn', sorter: false, title: documentFilter('endDates', 'تاریخ پایان'), dataIndex: 'EndsOn', render: dateLabel },
                        { key: 'Priorities', sorter: false, title: documentFilter('priorities', 'اولویت قوانین'), dataIndex: 'Priorities',
                            render: (value: string | null) => value ? value.split(',').map((item) => number.format(Number(item))).join('، ') : '—' },
                        { key: 'Status', sorter: false, title: <FilterHeader label="وضعیت"><MultiSelectFilterInput label="وضعیت" value={query.statuses} options={Object.entries(statuses).map(([value, label]) => ({ value, label }))}
                            onChange={(statuses) => setQuery((old) => ({ ...old, statuses, page: 1 }))} /></FilterHeader>, dataIndex: 'Status',
                            render: (status: Status) => <Tag>{statuses[status]}</Tag> },
                        { key: 'actions', title: 'عملیات', render: (_, row) => <Button size="small" disabled={busy} onClick={() => void run(() => loadDocument(row.DocumentID))}>باز کردن</Button> },
                    ]} />
                    <Button disabled={!query.search && !query.statuses.length && !query.priorities.length && !query.endDates.length && !query.startDates.length && !Object.keys(emptyAuditFilters).some(key => query[key as keyof typeof emptyAuditFilters])} onClick={() => setQuery((old) => ({ ...old, search: '', statuses: [], ...emptyDocumentFilters, ...emptyAuditFilters, page: 1 }))}>پاک‌کردن فیلترهای جدول</Button>
                </Card> },
                { key: 'preview', label: 'تست جایزه', children: <GiftPreview canSearchParties={canSearchParties} /> },
                { key: 'models', label: 'مدل‌های جایزه', children: <Card>
                    {canEdit && <Button type="primary" icon={<PlusOutlined />} onClick={() => openModel()}>مدل جدید</Button>}
                    <Table rowKey="ModelVersionID" size="small" scroll={{ x: 650 }} dataSource={models} columns={[
                        { title: 'عنوان', dataIndex: 'Title' },
                        { title: 'نسخه', dataIndex: 'VersionNumber', render: (value) => number.format(value) },
                        { title: 'روش', dataIndex: 'Method', render: (value: Method) => methods[value] },
                        { title: 'نسبت‌ها و پله‌ها', render: (_, row) => row.Tiers.map((item) => tierSummary(item, row.Method)).join('، ') },
                        { title: 'وضعیت', render: (_, row) => toBool(row.IsActive) ? 'فعال' : 'غیرفعال' },
                        { title: 'عملیات', render: (_, row) => canEdit && <Space wrap>
                            <Button size="small" disabled={busy || !toBool(row.IsActive)} onClick={() => openModel(row)}>نسخه جدید</Button>
                            <Button size="small" disabled={busy} onClick={() => void run(async () => {
                                await api.post('/models/' + row.ModelID + '/status', { active: !toBool(row.IsActive) });
                                setRefresh((value) => value + 1); toast.success('وضعیت مدل تغییر کرد.');
                            })}>{toBool(row.IsActive) ? 'غیرفعال‌سازی' : 'فعال‌سازی'}</Button>
                        </Space> },
                    ]} />
                </Card> },
            ]} />}
            <Modal open={editor === 'header'} title={detail ? 'ویرایش سربرگ' : 'ثبت سربرگ بخشنامه'} centered
                okText={detail ? 'ذخیره' : 'ذخیره و ادامه'} cancelText="انصراف" confirmLoading={busy} onOk={() => header.submit()} mask={{ closable: false }} keyboard={false} onCancel={() => void guard.requestClose()}>
                <Form form={header} layout="vertical" onValuesChange={guard.markChanged} preserve={false} onFinish={(values) => void run(async () => {
                    const { data } = detail ? await api.put(documentPath, values) : await api.post('/documents', values);
                    await loadDocument(data.DocumentID); guard.reset(); setEditor(undefined); setRefresh((value) => value + 1);
                    toast.success('سربرگ ذخیره شد.');
                })}>
                    <Form.Item name="description" label="شرح بخشنامه" rules={required}><Input maxLength={200} /></Form.Item>
                    <Form.Item name="startsOn" label="تاریخ شروع اعتبار" rules={required}><PersianDate label="تاریخ شروع اعتبار" /></Form.Item>
                    <Form.Item name="endsOn" label="تاریخ پایان اعتبار"><PersianDate label="تاریخ پایان اعتبار" optional /></Form.Item>
                    <Form.Item name="notes" label="توضیحات"><Input.TextArea maxLength={2000} /></Form.Item>
                </Form>
            </Modal>
            <Modal open={editor === 'model'} title="مدل جایزه" centered okText="ذخیره نسخه" cancelText="انصراف"
                confirmLoading={busy} onOk={() => model.submit()} mask={{ closable: false }} keyboard={false} onCancel={() => void guard.requestClose()}>
                <Form form={model} layout="vertical" onValuesChange={guard.markChanged} onFinish={(values) => void run(async () => {
                    const tiers = values.method === 'MULTIPLE'
                        ? values.tiers.slice(0, 1).map(({ min, gift }) => ({ min, gift }))
                        : values.tiers;
                    await api.post('/models', { ...values, tiers });
                    guard.reset(); setEditor(undefined); setRefresh((value) => value + 1); toast.success('نسخهٔ مدل ذخیره شد.');
                })}>
                    <Form.Item name="model" hidden><Input /></Form.Item>
                    <Form.Item name="title" label="عنوان" rules={required}><Input disabled={Boolean(model.getFieldValue('model'))} maxLength={200} /></Form.Item>
                    <Form.Item name="method" label="روش محاسبه" rules={required}>
                        <Select options={Object.entries(methods).map(([value, label]) => ({ value, label }))}
                            onChange={(value) => { if (value === 'MULTIPLE') model.setFieldValue('tiers', model.getFieldValue('tiers').slice(0, 1)); }} />
                    </Form.Item>
                    <Form.List name="tiers" rules={[{ validator: async (_, tiers: ModelTierInput[] = []) => {
                        if (model.getFieldValue('method') !== 'TIERED') return;
                        const ranges = tiers.filter(tier => tier?.min != null && tier?.max != null)
                            .sort((a, b) => a.min - b.min);
                        let previousMax = 0;
                        for (const { min, max } of ranges) {
                            if (max == null) continue;
                            if (max < min) throw new Error('تا تعداد نباید از تعداد کمتر باشد.');
                            if (min <= previousMax) throw new Error('بازه‌های تعداد خرید نباید هم‌پوشانی داشته باشند.');
                            previousMax = max;
                        }
                    } }]}>{(fields, { add, remove }, { errors }) => <>
                        {fields.map(({ key, name }) => <Space key={key} wrap align="baseline">
                            <Form.Item name={[name, 'min']} label={method === 'TIERED' ? 'از تعداد' : 'حداقل خرید'} rules={quantityRules}><InputNumber {...tierQuantityInput} /></Form.Item>
                            {method === 'TIERED' && <Form.Item name={[name, 'max']} label="تا تعداد" rules={quantityRules}><InputNumber {...tierQuantityInput} /></Form.Item>}
                            <Form.Item name={[name, 'gift']} label="تعداد جایزه" rules={quantityRules}><InputNumber {...tierQuantityInput} /></Form.Item>
                            {fields.length > 1 && <Button danger onClick={() => remove(name)}>حذف پله</Button>}
                        </Space>)}
                        {method === 'TIERED' && fields.length < 100 && <Button onClick={() => add()}>افزودن پله</Button>}
                        <Form.ErrorList errors={errors} />
                    </>}</Form.List>
                </Form>
            </Modal>
            <Modal open={editor === 'rule'} title={ruleId ? 'ویرایش شرایط اجرا' : 'افزودن شرایط اجرا'} width={720} centered
                okText="ذخیره قانون" cancelText="انصراف" confirmLoading={busy} onOk={() => rule.submit()} mask={{ closable: false }} keyboard={false} onCancel={() => void guard.requestClose()}>
                <Form form={rule} layout="vertical" onValuesChange={guard.markChanged} onFinish={(values) => void run(async () => {
                    const path = documentPath + '/rules';
                    const products = values.products ?? [];
                    const group = values.scope === 'BASKET' && Boolean(values.categories?.length) && !products.length;
                    const same = group && values.giftSource === 'SAME';
                    const payload = { ...values, scope: group ? 'GROUP' : values.scope, products: products.map((item) => item.value),
                        brands: values.brands ?? [], categories: values.categories ?? [],
                        suppliers: supplierSelectionForSave(values.suppliers ?? [], savedSuppliers, !!ruleId),
                            provinces: values.provinces ?? [],
                        purchaseUnit: group ? undefined : values.scope === 'BASKET'
                            ? giftUnits.find((unit) => toBool(unit.IsBase))?.PackagingTypeID
                            : values.purchaseUnit,
                        giftProduct: same ? undefined : values.giftProduct?.value, giftUnit: same ? undefined : values.giftUnit };
                    if (!group && !payload.purchaseUnit) { toast.error('واحد محاسبه خرید را انتخاب کنید.'); return; }
                    if (ruleId) await api.put(path + '/' + ruleId, payload); else await api.post(path, payload);
                    await loadDocument(detail!.document.DocumentID); guard.reset(); setEditor(undefined); toast.success('قانون ذخیره شد.');
                })}>
                    <Form.Item name="version" label="مدل و نسخه" rules={required}><Select showSearch optionFilterProp="label"
                        options={models.filter((item) => toBool(item.IsActive) || item.ModelVersionID === rule.getFieldValue('version'))
                            .map((item) => ({ value: item.ModelVersionID, label: item.Title + ' · نسخهٔ ' + number.format(item.VersionNumber) }))} /></Form.Item>
                    <Form.Item name="scope" label="نوع قانون" rules={required}>
                        <Select options={[{ value: 'SINGLE', label: 'تک‌کالایی' }, { value: 'BASKET', label: 'سبد کالا' }]}
                            onChange={() => rule.setFieldsValue({ products: [], purchaseUnit: undefined, giftSource: 'FIXED' })} />
                    </Form.Item>
                    <Form.Item name="suppliers" label="تأمین‌کنندگان"><SupplierRuleSelect searchUrl="/commerce/gifts/lookups?suppliersOnly=1" saved={savedSuppliers} /></Form.Item>
                        <Form.Item name="provinces" label="استان‌های مشتری">
                            <Select mode="multiple" allowClear showSearch={{ optionFilterProp: 'label' }}
                                placeholder="همه استان‌ها" options={provinceLabels(provinces)} />
                        </Form.Item>
                    <Form.Item name="brands" label="برند"><Select mode="multiple" placeholder="همه برندها" allowClear showSearch optionFilterProp="label"
                        options={lookups.brands.map((item) => ({ value: item.BrandID, label: item.Name }))} /></Form.Item>
                    <Form.Item name="categories" label="گروه یا زیرگروه مشمول">
                        <TreeSelect multiple allowClear showSearch treeNodeFilterProp="title" treeDataSimpleMode placeholder="همه گروه‌ها"
                            treeData={lookups.categories.map((item) => ({ id: Number(item.ProductCategoryID), pId: Number(item.ParentCategoryID ?? 0), value: Number(item.ProductCategoryID), title: item.DisplayName }))} />
                    </Form.Item>
                    <Form.Item name="products" label="کالاهای مشمول"
                        extra={scope === 'BASKET' && categoryIds ? 'با خالی‌گذاشتن کالا، همهٔ کالاهای گروه‌های انتخاب‌شده مشمول‌اند.' : undefined}
                        rules={[{ validator: (_, value: Option[] | undefined) => {
                            const count = value?.length ?? 0;
                            if (scope === 'SINGLE') return count === 1 ? Promise.resolve() : Promise.reject(new Error('یک کالا انتخاب کنید.'));
                            return count >= 2 || (count === 0 && categoryIds) ? Promise.resolve()
                                : Promise.reject(new Error('دست‌کم دو کالا انتخاب کنید یا فقط گروه‌های مشمول را مشخص کنید.'));
                        } }]}>
                        <Select mode="multiple" labelInValue maxCount={scope === 'SINGLE' ? 1 : 500} showSearch filterOption={false}
                            options={productOptions(members ?? [])} onSearch={setSearch}
                            onChange={() => rule.setFieldValue('purchaseUnit', undefined)} />
                    </Form.Item>
                    {groupBasket && <Form.Item name="giftSource" label="نوع انتخاب کالای جایزه" rules={required}>
                        <Select options={[
                            { value: 'SAME', label: 'همان کالای خریداری‌شده' },
                            { value: 'FIXED', label: 'یک کالای مشخص' },
                        ]} />
                    </Form.Item>}
                    {scope === 'SINGLE' ? <Form.Item name="purchaseUnit" label="واحد محاسبه خرید" rules={required}>
                        <Select options={unitOptions(purchasedId)} /></Form.Item>
                        : <Alert message={groupBasket && giftSource === 'SAME'
                            ? 'حد نصاب و جایزه برای هر کالا جداگانه و به واحد «عدد» محاسبه می‌شود.'
                            : 'مجموع خرید به واحد پایه «عدد» محاسبه می‌شود.'} type="info" showIcon />}
                    {!(groupBasket && giftSource === 'SAME') && <>
                    <Form.Item name="giftProduct" label="کالای جایزه" rules={required}>
                        <Select labelInValue showSearch filterOption={false} options={[...(giftChoice ? [giftChoice] : []), ...giftProducts.filter((item) => Number(item.ProductID) !== giftId)
                            .map((item) => ({ value: Number(item.ProductID), label: item.ProductCode + ' · ' + item.Name }))]} onSearch={setGiftSearch}
                            onChange={() => { setGiftPackaging(undefined); rule.setFieldValue('giftUnit', undefined); }} />
                    </Form.Item>
                    <Form.Item name="giftUnit" label="بسته‌بندی جایزه" rules={[...required, {
                        validator: (_, value) => giftUnitOptions.some((unit) => unit.value === Number(value))
                            ? Promise.resolve() : Promise.reject(new Error('بسته‌بندی معتبر کالای جایزه را انتخاب کنید.')),
                    }]}><Select options={giftUnitOptions} disabled={!giftId || !giftUnits.length}
                        placeholder={giftId ? 'انتخاب بسته‌بندی' : 'ابتدا کالای جایزه را انتخاب کنید'} /></Form.Item>
                    </>}
                    <Form.Item name="payment" label="نحوه پرداخت">
                    <Select allowClear placeholder="همه روش‌ها" options={paymentOptions} style={{ minWidth: 150 }} />
                </Form.Item>

                    <Form.Item name="types" label="نوع طرف‌حساب"><Select mode="multiple" allowClear showSearch optionFilterProp="label"
                        options={lookups.types.map((item) => ({ value: item.PartyTypeID, label: item.DisplayName }))} /></Form.Item>
                    <Form.Item name="activities" label="فعالیت طرف‌حساب"><Select mode="multiple" allowClear showSearch optionFilterProp="label"
                        options={lookups.activities.map((item) => ({ value: item.ActivityID, label: item.DisplayName }))} /></Form.Item>
                    <Space wrap align="baseline">
                        <Form.Item name="priority" label="اولویت" rules={required}><InputNumber min={1} max={2147483647} precision={0} /></Form.Item>
                        <Form.Item name="active" label="فعال" valuePropName="checked"><Switch /></Form.Item>
                    </Space>
                </Form>
            </Modal>
        </section>
    </MainLayout>;
}


type PreviewItem = { productId?: number; unitId?: number; quantity: number };
type GiftPreviewResult = {
    awards: { RuleID: number; GiftProductID: number; DocumentID: number; TierID: number; GiftProductName: string; GiftUnit: string; GiftQuantity: string }[];
    delivery: { ProductID: number; ProductName: string; PurchaseQuantity: string; GiftQuantity: string; TotalDeliveryQuantity: string }[];
};

function GiftPreview({ canSearchParties }: { canSearchParties: boolean }) {
    const [form] = Form.useForm();
    const items = Form.useWatch('items', { form, preserve: true }) as PreviewItem[] | undefined;
    const selected = [...new Set((items ?? []).flatMap((item) => item?.productId ? [Number(item.productId)] : []))].join(',');
    const [lookups, setLookups] = useState(emptyLookups);
    const [products, setProducts] = useState<Option[]>([]);
    const [productSearch, setProductSearch] = useState('');
    const [result, setResult] = useState<GiftPreviewResult>();
    const [error, setError] = useState('');
    const [busy, setBusy] = useState(false);

    useEffect(() => {
        const abort = new AbortController();
        const timer = setTimeout(() => {
            const params = new URLSearchParams({ search: productSearch });
            const productIds = selected ? selected.split(',') : [];
            productIds.forEach((id) => params.append('selected[]', id));
            api.get<Lookups>('/lookups', {
                params,
                signal: abort.signal,
            }).then(({ data }) => {
                setLookups(data);
                setProducts((old) => {
                    const next = data.products.map((item) => ({ value: Number(item.ProductID), label: item.ProductCode + ' · ' + item.Name }));
                    return [...next, ...old.filter((item) => productIds.includes(String(item.value)) && !next.some((option) => option.value === item.value))];
                });
            }).catch((failure) => { if (!abort.signal.aborted) setError(errorText(failure)); });
        }, 180);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [productSearch, selected]);

    const identifier = new Intl.NumberFormat('fa-IR', { useGrouping: false });
    const quantity = (value: string | number) => number.format(BigInt(value));

    return <Card>
        {error && <Alert showIcon type="error" message={error} />}
        <Form form={form} layout="vertical" initialValues={{ items: [{ quantity: 1 }] }} onValuesChange={() => setResult(undefined)}
            onFinish={async (values) => {
                setBusy(true); setError(''); setResult(undefined);
                try { const response = await api.post<GiftPreviewResult>('/preview', values); setResult(response.data); }
                catch (failure) { setError(errorText(failure)); } finally { setBusy(false); }
            }}>
            <Space wrap align="baseline">
                <Form.Item name="party" label={canSearchParties ? 'طرف‌حساب' : 'کد طرف‌حساب'} rules={required}>
                    {canSearchParties
                        ? <PartyAutocomplete<number> searchUrl="/crm/party-options?ongoing=1" style={{ minWidth: 220 }} />
                        : <InputNumber min={1} precision={0} placeholder="کد طرف‌حساب" />}
                </Form.Item>
                <Form.Item name="date" label="تاریخ محاسبه" rules={required}><PersianDate label="تاریخ محاسبه" /></Form.Item>
                <Form.Item name="payment" label="نحوه پرداخت">
                    <Select allowClear placeholder="نامشخص" options={paymentOptions} style={{ minWidth: 150 }} />
                </Form.Item>
                <Form.Item name="brand" label="برند"><Select allowClear showSearch optionFilterProp="label" style={{ minWidth: 150 }}
                    options={lookups.brands.map((item) => ({ value: item.BrandID, label: item.Name }))} /></Form.Item>
            </Space>
            <Form.List name="items">{(fields, { add, remove }) => <>
                <Table rowKey="key" size="small" bordered pagination={false} scroll={{ x: 680 }}
                    dataSource={fields} style={{ marginBottom: 12 }} columns={[
                    { title: 'ردیف', width: 65, render: (_, __, index) => number.format(index + 1) },
                    { title: 'کالای خرید', width: 280, render: (_, { name }) =>
                        <Form.Item name={[name, 'productId']} rules={required} style={{ marginBottom: 0 }}>
                            <Select aria-label={'کالای ردیف ' + (name + 1)} showSearch filterOption={false} onSearch={setProductSearch}
                                options={products} placeholder="جست‌وجوی کالا"
                                onChange={() => form.setFieldValue(['items', name, 'unitId'], undefined)} />
                        </Form.Item> },
                    { title: 'بسته‌بندی', width: 160, render: (_, { name }) =>
                        <Form.Item name={[name, 'unitId']} rules={required} style={{ marginBottom: 0 }}>
                            <Select aria-label={'بسته‌بندی ردیف ' + (name + 1)} disabled={!items?.[name]?.productId}
                                options={lookups.units.filter((unit) => Number(unit.ProductID) === Number(items?.[name]?.productId))
                                    .map((unit) => ({ value: Number(unit.PackagingTypeID), label: unit.Name }))} />
                        </Form.Item> },
                    { title: 'تعداد', width: 100, render: (_, { name }) =>
                        <Form.Item name={[name, 'quantity']} rules={required} style={{ marginBottom: 0 }}>
                            <InputNumber aria-label={'تعداد ردیف ' + (name + 1)} min={1} max={2147483647} precision={0} style={{ width: '100%' }} />
                        </Form.Item> },
                    { title: 'عملیات', width: 90, render: (_, { name }) =>
                        <Button size="small" danger disabled={fields.length === 1 || busy} onClick={() => { remove(name); setResult(undefined); }}>حذف</Button> },
                ]} />
                <div><Space wrap>
                    <Button disabled={fields.length >= 500} onClick={() => add({ quantity: 1 })}>افزودن قلم خرید</Button>
                    <Button type="primary" htmlType="submit" loading={busy}>محاسبه جایزه</Button>
                    <Button disabled={busy} onClick={() => {
                        form.resetFields();
                        setResult(undefined);
                        setError('');
                        setProductSearch('');
                    }}>بازنشانی</Button>
                </Space></div>
            </>}</Form.List>
        </Form>
        {result && <Space direction="vertical" size="middle" style={{ width: '100%', marginTop: 16 }}>
            <Table rowKey="ProductID" size="small" pagination={false} scroll={{ x: 560 }} dataSource={result.delivery} columns={[
                { title: 'کالا', dataIndex: 'ProductName' },
                { title: 'خرید (عدد)', dataIndex: 'PurchaseQuantity', render: quantity },
                { title: 'جایزه (عدد)', dataIndex: 'GiftQuantity', render: quantity },
                { title: 'کل تحویل (عدد)', dataIndex: 'TotalDeliveryQuantity', render: quantity },
            ]} />
            {result.awards.length === 0 ? <Alert type="info" message="برای این خرید جایزه‌ای تعلق نگرفت." /> :
                <Table rowKey={(award) => award.RuleID + '-' + award.GiftProductID} size="small" pagination={false} scroll={{ x: 580 }} dataSource={result.awards} columns={[
                    { title: 'کالای جایزه', dataIndex: 'GiftProductName' },
                    { title: 'بسته‌بندی', dataIndex: 'GiftUnit' },
                    { title: 'تعداد جایزه', dataIndex: 'GiftQuantity', render: quantity },
                    { title: 'بخشنامه', dataIndex: 'DocumentID', render: (value) => identifier.format(value) },
                    { title: 'قانون', dataIndex: 'RuleID', render: (value) => identifier.format(value) },
                    { title: 'پله', dataIndex: 'TierID', render: (value) => identifier.format(value) },
                ]} />}
        </Space>}
    </Card>;
}
