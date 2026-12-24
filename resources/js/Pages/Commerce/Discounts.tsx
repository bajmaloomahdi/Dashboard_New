import type { TableProps } from 'antd';
import PreferenceTable from '../../Components/PreferenceTable';
import { CreationDateFilter, CreationTimeFilter, creationDate, creationTime, emptyCreationFilters, provinceLabels, type RuleProvince } from './RuleDocumentCreation';
import OrderSimulator, { type RulePreview } from './OrderSimulator';
import { DocumentFilterHeader, emptyDocumentFilters, type DocumentFilterOptions } from './DocumentFilterHeader';
import { Head } from '@inertiajs/react';
import { PercentageOutlined } from '@ant-design/icons';
import { Alert, Button, Card, Descriptions, Form, Input, InputNumber, Modal, Select, Space, Switch, Tabs, Tag, TreeSelect } from 'antd';
import Table from '../../Components/GridTable';
import axios from 'axios';
import { registerIdleHttpClient } from '../../Utils/idleSession';
import { useEffect, useState } from 'react';
import DatePicker from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import persianFa from 'react-date-object/locales/persian_fa';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import { dateToGregorianISO, gregorianToJalaliDisplay } from '../../Utils/jalali';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, filterHeaderCss } from '../../Components/Crm/tableFilters';
import { toBool } from '../../Utils/bool';
import { useRuleEditorGuard } from './useRuleEditorGuard';
import SupplierRuleSelect, { supplierSelectionForSave, type RuleSupplier } from './SupplierRuleSelect';
import PartyAutocomplete from '../../Components/PartyAutocomplete';

const api = axios.create({ baseURL: '/commerce/discounts', headers: { Accept: 'application/json' } });
registerIdleHttpClient(api);
const statuses = { DRAFT: 'پیش‌نویس', APPROVED: 'تأییدشده', CANCELLED: 'ابطال‌شده' };
const methods = { FIXED: 'ثابت', PER_UNIT: 'به‌ازای واحد', TIERED: 'پلکانی', MULTIPLE: 'ضریبی' };
const kinds = { RIAL: 'ریالی', PERCENT: 'درصدی' };
const places = { LINE: 'ردیفی', ORDER: 'کل سفارش' };
const payments = { CASH: 'نقدی', NON_CASH: 'غیرنقدی' };
const options = (labels: Record<string, string>) => Object.entries(labels).map(([value, label]) => ({ value, label }));
const required = [{ required: true, message: 'این فیلد الزامی است.' }];
const money = (value: string | number) => new Intl.NumberFormat('fa-IR').format(BigInt(value));
const jalali = (value?: string) => value ? gregorianToJalaliDisplay(value.slice(0, 10)) : '—';

function PersianDate({ value, onChange }: { value?: string; onChange?: (date: string) => void }) {
    return <DatePicker calendar={persian} locale={persianFa} format="YYYY/MM/DD" calendarPosition="bottom-right" zIndex={1200}
        value={value ? new Date(value.slice(0, 10) + 'T12:00:00') : null}
        onChange={(date) => onChange?.(dateToGregorianISO(date?.toDate() ?? null) ?? '')}
        render={(display, open) => <Input readOnly value={display} placeholder="انتخاب تاریخ" onClick={open}
            onKeyDown={(event) => { if (['Enter', ' '].includes(event.key)) { event.preventDefault(); open(); } }}
            suffix={value ? <Button type="text" size="small" aria-label="پاک‌کردن تاریخ"
                onClick={(event) => { event.stopPropagation(); onChange?.(''); }}>×</Button> : undefined} />} />;
}
type Choice = { value: number; label: string };
type Model = { ModelID: number; ModelVersionID: number; Title: string; VersionNumber: number; Method: keyof typeof methods;
    Kind: keyof typeof kinds; Basis: string; IsActive: boolean; Tiers: { Threshold: number; DiscountValue: number }[] };
type Document = { DocumentID: number; Description: string; StartsOn: string; EndsOn?: string; Notes?: string; Status: keyof typeof statuses; Priorities?: string | null; CreatedAt?: string | null };
type Rule = { RuleID: number; ModelVersionID: number; ModelTitle: string; VersionNumber: number; AppliesTo: keyof typeof places;
    RuleSuppliers?: RuleSupplier[]; RuleProvinces?: RuleProvince[]; RuleBrands: { BrandID: number; Name: string }[]; RuleCategories: { ProductCategoryID: number; DisplayName: string }[];
    BrandID?: number; PaymentMethod?: keyof typeof payments; MinQuantity?: number; MinAmount?: string | number; Priority: number; IsActive: boolean;
    Products: { ProductID: number; Name: string }[]; Types: { PartyTypeID: number }[]; Activities: { ActivityID: number }[] };
type Detail = { document: Document; rules: Rule[] };
type Lookup = { products: { ProductID: number; ProductCode: string; Name: string }[];
    categories: { ProductCategoryID: number; ParentCategoryID: number | null; DisplayName: string }[];
    brands: { BrandID: number; Name: string }[]; suppliers?: RuleSupplier[]; types: { PartyTypeID: number; DisplayName: string }[];
    activities: { ActivityID: number; DisplayName: string }[];
    units: { ProductID: number; PackagingTypeID: number; Name: string }[] };
type Preview = { discounts: { RuleID: number; DocumentID: number; ModelVersionID: number; TierID: number;
    Kind: keyof typeof kinds; AppliesTo: keyof typeof places; CalculationBase: string; DiscountRial: string }[];
    lines: { LineID: number; Gross: string; LineDiscount: string; NetRial: string }[];
    summary: { GrossRial: string; LineDiscountRial: string; OrderDiscountRial: string; PayableRial: string }[] };
const empty: Lookup = { products: [], categories: [], brands: [], types: [], activities: [], units: [] };

export default function Discounts({ permissions, canSimulate = false, canSearchParties = false, provinces = [] }: { permissions: string[]; canSimulate?: boolean; canSearchParties?: boolean; provinces?: RuleProvince[] }) {
    const can = (permission: string) => permissions.includes('COMMERCE_DISCOUNT_' + permission);
    const [form] = Form.useForm();
    const [preview] = Form.useForm();
    const [modal, holder] = Modal.useModal();
    const [models, setModels] = useState<Model[]>([]);
    const [documents, setDocuments] = useState<Document[]>([]);
    const [detail, setDetail] = useState<Detail>();
    const [rulePreview, setRulePreview] = useState<RulePreview>();
    const [editor, setEditor] = useState<'header' | 'model' | 'rule'>();
    const [ruleId, setRuleId] = useState<number>();
    const [savedSuppliers, setSavedSuppliers] = useState<RuleSupplier[]>([]);
    const [tab, setTab] = useState('documents');
    const [lookup, setLookup] = useState(empty);
    const [productSearch, setProductSearch] = useState('');
    const [query, setQuery] = useState({ page: 1, size: 20, search: '', statuses: [] as string[], ...emptyDocumentFilters, ...emptyCreationFilters, sort: 'id', direction: 'descend' });
    const [filterOptions, setFilterOptions] = useState<DocumentFilterOptions>(emptyDocumentFilters);
    const [rulePriorities, setRulePriorities] = useState<string[]>([]);
    const [total, setTotal] = useState(0);
    const [revision, refresh] = useState(0);
    const [busy, setBusy] = useState(false);
    const guard = useRuleEditorGuard(Boolean(editor), busy, () => setEditor(undefined));
    const [error, setError] = useState('');
    const [result, setResult] = useState<Preview>();
    const kind = Form.useWatch('kind', form);
    const method = Form.useWatch('method', form);
    const appliesTo = Form.useWatch('appliesTo', form);
    const scope = Form.useWatch('scope', form);
    const members = (Form.useWatch('products', form) ?? []) as Choice[];
    const brandIds: string = (Form.useWatch('brands', form) ?? []).join(',');
    const categoryIds: string = (Form.useWatch('categories', form) ?? []).join(',');
    const supplierIds: string = (Form.useWatch('suppliers', form) ?? []).join(',');
    const memberIds = members.map((item) => item.value).join(',');
    const previewItems = Form.useWatch('items', { form: preview, preserve: true }) as { product?: Choice }[] | undefined;
    const selected = [...new Set((previewItems ?? []).flatMap((item) => item?.product ? [item.product.value] : []))].join(',');
    const path = detail ? '/documents/' + detail.document.DocumentID : '';
    const draft = detail?.document.Status === 'DRAFT' && can('EDIT');

    function showError(failure: unknown) {
        if (axios.isAxiosError(failure)) {
            setError(failure.response?.data?.message ?? 'دریافت اطلاعات انجام نشد.');
        } else setError('عملیات انجام نشد.');
    }

    async function run(action: () => Promise<void>) {
        setBusy(true); setError('');
        try { await action(); } catch (failure) { showError(failure); } finally { setBusy(false); }
    }

    useEffect(() => {
        const controller = new AbortController();
        const timer = setTimeout(() => {
            api.get('/documents', { params: query, signal: controller.signal }).then(({ data }) => {
                setDocuments(data.items); setTotal(data.total);
                setFilterOptions({ priorities: data.priorities.map(String), endDates: data.endDates.map((date: string | null) => date ?? 'NONE'), startDates: data.startDates });
            }).catch((failure) => { if (!controller.signal.aborted) showError(failure); });
        }, 180);
        return () => { clearTimeout(timer); controller.abort(); };
    }, [query, revision]);

    useEffect(() => {
        const controller = new AbortController();
        api.get('/models', { signal: controller.signal }).then(({ data }) => setModels(data.items))
            .catch((failure) => { if (!controller.signal.aborted) showError(failure); });
        return () => controller.abort();
    }, [revision]);

    useEffect(() => {
        if (editor !== 'rule' && tab !== 'preview') return;
        const controller = new AbortController();
        const timer = setTimeout(() => {
            const params = new URLSearchParams({ search: productSearch });
            const ruleOpen = editor === 'rule';
            const chosen = ruleOpen ? memberIds : selected;
            if (chosen) chosen.split(',').forEach((id) => params.append('selected[]', id));
            if (ruleOpen) {
                params.set('includeSelected', '1');
                brandIds.split(',').filter(Boolean).forEach((id) => params.append('brands[]', id));
                categoryIds.split(',').filter(Boolean).forEach((id) => params.append('categories[]', id));
                supplierIds.split(',').filter(Boolean).forEach((id) => params.append('suppliers[]', id));
            }
            api.get('/lookups', { params, signal: controller.signal }).then(({ data }: { data: Lookup }) => {
                if (controller.signal.aborted) return;
                setLookup(data);
                if (ruleOpen) {
                    const valid = new Set(data.products.map((item) => Number(item.ProductID)));
                    const current = (form.getFieldValue('products') ?? []) as Choice[];
                    const products = current.filter((item) => valid.has(Number(item.value)));
                    if (products.length !== current.length) form.setFieldValue('products', products);
                    const chosen = (form.getFieldValue('categories') ?? []) as number[];
                    const validCategories = chosen.filter((id) => data.categories.some((item) => Number(item.ProductCategoryID) === Number(id)));
                    if (validCategories.length !== chosen.length) form.setFieldValue('categories', validCategories);
                }
            })
                .catch((failure) => { if (!controller.signal.aborted) showError(failure); });
        }, 160);
        return () => { clearTimeout(timer); controller.abort(); };
    }, [editor, tab, productSearch, selected, brandIds, categoryIds, supplierIds, memberIds, form]);

    function productOptions(chosen: Choice[]) {
        return [...chosen, ...lookup.products.filter((item) => !chosen.some((choice) => choice.value === Number(item.ProductID)))
            .map((item) => ({ value: Number(item.ProductID), label: item.ProductCode + ' · ' + item.Name }))];
    }

    async function loadDocument(id: number) {
        setRulePriorities([]);
        setDetail((await api.get<Detail>('/documents/' + id)).data);
    }

    function openHeader() {
        guard.reset(); form.resetFields();
        const row = detail?.document;
        if (row) form.setFieldsValue({ description: row.Description, startsOn: row.StartsOn.slice(0, 10), endsOn: row.EndsOn?.slice(0, 10), notes: row.Notes });
        setEditor('header');
    }

    function openModel(row?: Model) {
        guard.reset(); form.resetFields();
        form.setFieldsValue({ model: row?.ModelID, title: row?.Title, kind: row?.Kind ?? 'RIAL', method: row?.Method ?? 'FIXED',
            basis: row?.Basis ?? 'QUANTITY', tiers: row?.Tiers.map((tier) => ({ threshold: Number(tier.Threshold), value: Number(tier.DiscountValue) })) ?? [{ value: 0 }] });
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
            ['کالاهای مشمول', row.Products.map((item) => item.Name).join('، ') || 'همه اقلام سفارش'],
            ['نوع طرف‌حساب', row.Types.map(({ PartyTypeID }) => data.types.find((item: { PartyTypeID: number }) => Number(item.PartyTypeID) === Number(PartyTypeID))?.DisplayName ?? identifier(PartyTypeID)).join('، ') || 'بدون محدودیت'],
            ['فعالیت طرف‌حساب', row.Activities.map(({ ActivityID }) => data.activities.find((item: { ActivityID: number }) => Number(item.ActivityID) === Number(ActivityID))?.DisplayName ?? identifier(ActivityID)).join('، ') || 'بدون محدودیت'],

            ['محل اعمال', places[row.AppliesTo]],
            ['نوع قانون', row.Products.length === 1 ? 'تک‌کالایی' : 'سبد کالا'],
            ['گروه‌های مشمول', row.RuleCategories?.map((item) => item.DisplayName).join('، ') || 'همه گروه‌ها'],
            ['حداقل تعداد', row.MinQuantity ?? 'بدون شرط'],
            ['حداقل مبلغ (ریال)', row.MinAmount ?? 'بدون شرط'],
            ['نوع و روش مدل', modelVersion ? kinds[modelVersion.Kind] + ' · ' + methods[modelVersion.Method] : '—'],
            ['مبنای مدل', modelVersion?.Basis === 'AMOUNT' ? 'مبلغ خرید' : modelVersion ? 'تعداد واحد پایه' : '—'],
            ['پله‌ها و نسبت‌ها', modelVersion?.Tiers.map((tier) => identifier(tier.Threshold) + ' ← ' + identifier(tier.DiscountValue)).join('، ') ?? '—'],
        ];
        modal.info({
            centered: true, width: 690, title: 'جزئیات شرایط قانون', okText: 'بستن',
            content: <Descriptions size="small" column={1} bordered
                items={fields.map(([label, value]) => ({ key: label, label, children: value }))} />,
        });
    }

    function openRule(row?: Rule) {
        guard.reset(); form.resetFields(); setRuleId(row?.RuleID); setSavedSuppliers(row?.RuleSuppliers ?? []); setProductSearch('');
        form.setFieldsValue({ version: row?.ModelVersionID, appliesTo: row?.AppliesTo ?? 'LINE',
            scope: row?.Products.length === 1 ? 'SINGLE' : 'BASKET', priority: row?.Priority ?? 1,
            active: row ? toBool(row.IsActive) : true,
            brands: row?.RuleBrands?.length ? row.RuleBrands.map((item) => Number(item.BrandID)) : row?.BrandID ? [Number(row.BrandID)] : [],
            categories: row?.RuleCategories?.map((item) => Number(item.ProductCategoryID)) ?? [], suppliers: row?.RuleSuppliers?.map((item) => Number(item.SupplierPartyID)) ?? [], provinces: row?.RuleProvinces?.map((item) => Number(item.ProvinceID)) ?? [], payment: row?.PaymentMethod,
            minQuantity: row?.MinQuantity, minAmount: row?.MinAmount == null ? undefined : String(row.MinAmount),
            products: row?.Products.map((item) => ({ value: item.ProductID, label: item.Name })) ?? [],
            types: row?.Types.map((item) => item.PartyTypeID) ?? [], activities: row?.Activities.map((item) => item.ActivityID) ?? [] });
        setEditor('rule');
    }

    const confirm = (title: string, action: () => Promise<void>) => modal.confirm({
        centered: true, title, okText: 'تأیید', cancelText: 'انصراف', onOk: () => run(action),
    });

    const onGridChange: TableProps<Document>['onChange'] = (page, _, sort) => {
        const field = Array.isArray(sort) ? sort[0] : sort;
        setQuery(old => ({ ...old, page: page.current ?? 1, size: page.pageSize ?? 20,
            sort: field?.order ? String(field.columnKey) : 'id', direction: field?.order ?? 'descend' }));
    };

    const documentFilter = (kind: keyof DocumentFilterOptions, label: string) =>
        <DocumentFilterHeader kind={kind} label={label} value={query[kind]} values={filterOptions[kind]}
            onChange={(values) => setQuery((old) => ({ ...old, page: 1, [kind]: values }))} />;

    return <MainLayout>
        <Head title="تخفیفات فروش" />
        <style>{filterHeaderCss}</style>
        <section dir="rtl">
            {holder}
            <PageHeader title="تخفیفات فروش" icon={<PercentageOutlined />} />
            {error && <Alert type="error" showIcon closable onClose={() => setError('')} message={error} />}
            {rulePreview && <Modal open width="min(1320px, 96vw)" title="تست قوانین بخشنامه" footer={<Button onClick={() => setRulePreview(undefined)}>بازگشت به بخشنامه</Button>} maskClosable={false} onCancel={() => setRulePreview(undefined)}>
                <OrderSimulator preview={rulePreview} />
            </Modal>}
            {detail ? <Card title={detail.document.Description} extra={<Button onClick={() => setDetail(undefined)}>بازگشت به فهرست</Button>}>
                <Space wrap style={{ marginBottom: 16 }}>
                    <Tag>{statuses[detail.document.Status]}</Tag>
                    {jalali(detail.document.StartsOn)} تا {jalali(detail.document.EndsOn)}
                    <span>تاریخ ایجاد <bdi>{creationDate(detail.document.CreatedAt)}</bdi> · ساعت ایجاد <bdi>{creationTime(detail.document.CreatedAt)}</bdi></span>
                    {detail.document.Notes}
                    {canSimulate && detail.document.Status === 'DRAFT' && <Button onClick={() => setRulePreview({ kind: 'discount', document: detail.document.DocumentID })}>تست تمام قوانین برگه</Button>}
                    {draft && <><Button onClick={openHeader}>ویرایش سربرگ</Button><Button type="primary" onClick={() => openRule()}>افزودن قانون</Button></>}
                    {detail.document.Status === 'DRAFT' && can('APPROVE') && <Button onClick={() => confirm('بخشنامه تأیید شود؟', async () => {
                        await api.post(path + '/status', { status: 'APPROVED' }); await loadDocument(detail.document.DocumentID); refresh((n) => n + 1);
                    })}>تأیید بخشنامه</Button>}
                    {detail.document.Status !== 'CANCELLED' && can('CANCEL') && <Button danger onClick={() => confirm('بخشنامه ابطال شود؟', async () => {
                        await api.post(path + '/status', { status: 'CANCELLED' }); await loadDocument(detail.document.DocumentID); refresh((n) => n + 1);
                    })}>ابطال بخشنامه</Button>}
                </Space>
                <Table rowKey="RuleID" size="small" scroll={{ x: 700 }} dataSource={detail.rules.filter((row) => !rulePriorities.length || rulePriorities.includes(String(row.Priority)))} columns={[
                    { title: 'مدل', render: (_, row) => row.ModelTitle + ' · نسخه ' + row.VersionNumber },
                    { title: 'محل اعمال', render: (_, row) => places[row.AppliesTo] },
                    { title: 'نوع قانون', render: (_, row) => row.Products.length === 1 ? 'تک‌کالایی' : 'سبد کالا' },
                    { title: 'کالاها', render: (_, row) => row.Products.map((product) => product.Name).join('، ') || 'همه اقلام' },
                    { title: 'پرداخت', render: (_, row) => row.PaymentMethod ? payments[row.PaymentMethod] : 'همه روش‌ها' },
                    { title: <DocumentFilterHeader label="اولویت" kind="priorities" value={rulePriorities}
                        values={[...new Set(detail.rules.map((row) => String(row.Priority)))]} onChange={setRulePriorities} />, dataIndex: 'Priority' },
                    { title: 'وضعیت', render: (_, row) => toBool(row.IsActive) ? 'فعال' : 'غیرفعال' },
                    { title: 'عملیات', render: (_, row) => <Space wrap>
                        <Button size="small" disabled={busy} onClick={() => void run(() => showRuleDetails(row))}>جزئیات</Button>
                        {canSimulate && detail.document.Status === 'DRAFT' && <Button size="small" onClick={() => setRulePreview({ kind: 'discount', document: detail.document.DocumentID, rule: row.RuleID })}>تست قانون</Button>}
                        {draft && <><Button size="small" onClick={() => openRule(row)}>ویرایش</Button>
                        <Button danger size="small" onClick={() => confirm('قانون حذف شود؟', async () => {
                            await api.delete(path + '/rules/' + row.RuleID); await loadDocument(detail.document.DocumentID);
                        })}>حذف</Button></>}</Space> },
                ]} />
            </Card> : <Tabs activeKey={tab} onChange={(key) => { setTab(key); setProductSearch(''); }} items={[
                { key: 'documents', label: 'بخشنامه‌ها', children: <Card>
                    <Space wrap>{can('EDIT') && <Button type="primary" onClick={openHeader}>بخشنامه جدید</Button>}
                        <Button onClick={() => setQuery((old) => ({ ...old, page: 1, search: '', statuses: [], ...emptyDocumentFilters, ...emptyCreationFilters }))}>پاک‌کردن فیلترها</Button></Space>
                    <PreferenceTable<Document> gridKey="commerce.discounts.documents" rowKey="DocumentID" size="small" dataSource={documents} scroll={{ x: 1030 }} onChange={onGridChange}
                        pagination={{ current: query.page, pageSize: query.size, total, showSizeChanger: true }}
                        columns={[
                            { key: 'id', sorter: true, title: 'شماره بخشنامه', dataIndex: 'DocumentID', width: 110 },
                            { key: 'description', sorter: true, title: <FilterHeader label="شرح"><TextFilterInput value={query.search} onChange={(search) => setQuery((old) => ({ ...old, page: 1, search }))} /></FilterHeader>, dataIndex: 'Description' },
                            { key: 'date', sorter: true, title: documentFilter('startDates', 'تاریخ شروع'), dataIndex: 'StartsOn', render: jalali },
                            {
                            key: 'created', dataIndex: 'CreatedAt', width: 144, sorter: true,
                            title: <CreationDateFilter value={query} onChange={value => setQuery(old => ({ ...old, ...value, page: 1 }))} />,
                            render: value => <bdi>{creationDate(value)}</bdi>,
                        },
                        {
                            key: 'createdTime', dataIndex: 'CreatedAt', width: 146, sorter: true,
                            title: <CreationTimeFilter value={query.createdTime} onChange={createdTime => setQuery(old => ({ ...old, createdTime, page: 1 }))} />,
                            render: value => <bdi>{creationTime(value)}</bdi>,
                        },
                        { key: 'EndsOn', sorter: false, title: documentFilter('endDates', 'تاریخ پایان'), dataIndex: 'EndsOn', render: jalali },
                            { key: 'Priorities', sorter: false, title: documentFilter('priorities', 'اولویت قوانین'), dataIndex: 'Priorities',
                                render: (value: string | null) => value ? value.split(',').map((item) => money(item)).join('، ') : '—' },
                            { key: 'Status', sorter: false, title: <FilterHeader label="وضعیت"><MultiSelectFilterInput label="وضعیت" value={query.statuses} options={options(statuses)} onChange={(statuses) => setQuery((old) => ({ ...old, page: 1, statuses }))} /></FilterHeader>,
                                render: (_, row) => statuses[row.Status] },
                            { key: 'actions', title: 'عملیات', render: (_, row) => <Button size="small" onClick={() => void run(() => loadDocument(row.DocumentID))}>باز کردن</Button> },
                        ]} />
                </Card> },
                { key: 'models', label: 'مدل‌های تخفیف', children: <Card>
                    {can('EDIT') && <Button type="primary" onClick={() => openModel()}>مدل جدید</Button>}
                    <Table rowKey="ModelVersionID" size="small" dataSource={models} columns={[
                        { title: 'عنوان', dataIndex: 'Title' }, { title: 'نسخه', dataIndex: 'VersionNumber' },
                        { title: 'روش', render: (_, row) => kinds[row.Kind] + ' · ' + methods[row.Method] },
                        { title: 'پله‌ها', render: (_, row) => row.Tiers.map((tier) => tier.Threshold + ' ← ' + tier.DiscountValue).join('، ') },
                        { title: 'وضعیت', render: (_, row) => toBool(row.IsActive) ? 'فعال' : 'غیرفعال' },
                        { title: 'عملیات', render: (_, row) => can('EDIT') && <Space>
                            <Button size="small" disabled={!toBool(row.IsActive)} onClick={() => openModel(row)}>نسخه جدید</Button>
                            <Button size="small" onClick={() => void run(async () => {
                                await api.post('/models/' + row.ModelID + '/status', { active: !toBool(row.IsActive) }); refresh((n) => n + 1);
                            })}>{toBool(row.IsActive) ? 'غیرفعال‌سازی' : 'فعال‌سازی'}</Button>
                        </Space> },
                    ]} />
                </Card> },
                { key: 'preview', label: 'تست تخفیف', children: <Card>
                    <Form form={preview} layout="vertical" initialValues={{ items: [{ quantity: 1 }] }} onValuesChange={() => setResult(undefined)}
                        onFinish={(values) => void run(async () => {
                            setResult(undefined);
                            const items = values.items.map(({ product, ...item }: { product: Choice }) => ({ ...item, productId: product.value }));
                            setResult((await api.post('/preview', { ...values, items })).data);
                        })}>
                        <Space wrap align="baseline">
                            <Form.Item name="party" label={canSearchParties ? 'طرف‌حساب' : 'کد طرف‌حساب'} rules={required}>
                                {canSearchParties
                                    ? <PartyAutocomplete<number> searchUrl="/crm/party-options?ongoing=1" style={{ width: 230 }} />
                                    : <InputNumber min={1} precision={0} placeholder="کد طرف‌حساب" />}
                            </Form.Item>
                            <Form.Item name="date" label="تاریخ محاسبه" rules={required}><PersianDate /></Form.Item>
                            <Form.Item name="brand" label="برند"><Select allowClear showSearch optionFilterProp="label" style={{ width: 150 }}
                                options={lookup.brands.map((row) => ({ value: row.BrandID, label: row.Name }))} /></Form.Item>
                            <Form.Item name="payment" label="نحوه پرداخت"><Select allowClear placeholder="نامشخص" style={{ width: 150 }} options={options(payments)} /></Form.Item>
                        </Space>
                        <Form.List name="items">{(fields, { add, remove }) => <>
                            {fields.map(({ key, name }) => <div key={key}><Space wrap align="baseline">
                                <Form.Item name={[name, 'product']} label="کالا" rules={required}>
                                    <Select labelInValue showSearch filterOption={false} onSearch={setProductSearch} style={{ width: 230 }}
                                        options={productOptions(previewItems?.[name]?.product ? [previewItems[name].product!] : [])}
                                        onChange={() => preview.setFieldValue(['items', name, 'unitId'], undefined)} />
                                </Form.Item>
                                <Form.Item name={[name, 'unitId']} label="بسته‌بندی" rules={required}><Select style={{ width: 130 }}
                                    options={lookup.units.filter((unit) => Number(unit.ProductID) === previewItems?.[name]?.product?.value)
                                        .map((unit) => ({ value: Number(unit.PackagingTypeID), label: unit.Name }))} /></Form.Item>
                                <Form.Item name={[name, 'quantity']} label="تعداد" rules={required}><InputNumber min={1} precision={0} /></Form.Item>
                                <Form.Item name={[name, 'unitPrice']} label="قیمت واحد انتخابی (ریال)" rules={required}><InputNumber stringMode min={0} precision={0} /></Form.Item>
                                <Button danger disabled={fields.length === 1 || busy} onClick={() => remove(name)}>حذف</Button>
                            </Space></div>)}
                            <Space wrap><Button disabled={fields.length >= 500} onClick={() => add({ quantity: 1 })}>افزودن قلم</Button>
                                <Button type="primary" loading={busy} htmlType="submit">محاسبه تخفیف</Button>
                                <Button disabled={busy} onClick={() => { preview.resetFields(); setResult(undefined); setError(''); }}>بازنشانی</Button></Space>
                        </>}</Form.List>
                    </Form>
                    {result && <Space direction="vertical" style={{ width: '100%', marginTop: 16 }}>
                        {result.summary[0] && <Space wrap><Tag>جمع خرید {money(result.summary[0].GrossRial)} ریال</Tag>
                            <Tag>تخفیف ردیفی {money(result.summary[0].LineDiscountRial)} ریال</Tag><Tag>تخفیف سفارش {money(result.summary[0].OrderDiscountRial)} ریال</Tag>
                            <Tag color="green">پرداختی {money(result.summary[0].PayableRial)} ریال</Tag></Space>}
                        <Table rowKey="LineID" size="small" pagination={false} dataSource={result.lines} columns={[
                            { title: 'ردیف', dataIndex: 'LineID' }, { title: 'مبلغ خرید', dataIndex: 'Gross', render: money },
                            { title: 'تخفیف ردیف', dataIndex: 'LineDiscount', render: money }, { title: 'مبلغ خالص ردیف', dataIndex: 'NetRial', render: money },
                        ]} />
                        <Table rowKey="RuleID" size="small" pagination={false} scroll={{ x: 650 }} dataSource={result.discounts} columns={[
                            { title: 'بخشنامه', dataIndex: 'DocumentID' }, { title: 'قانون', dataIndex: 'RuleID' }, { title: 'نسخه', dataIndex: 'ModelVersionID' },
                            { title: 'پله', dataIndex: 'TierID' }, { title: 'نوع', render: (_, row) => kinds[row.Kind] },
                            { title: 'محل', render: (_, row) => places[row.AppliesTo] }, { title: 'مبلغ مبنا', dataIndex: 'CalculationBase', render: money },
                            { title: 'تخفیف (ریال)', dataIndex: 'DiscountRial', render: money },
                        ]} />
                    </Space>}
                </Card> },
            ]} />}
            <Modal open={Boolean(editor)} centered width={680} title={{ header: 'سربرگ بخشنامه تخفیف', model: 'مدل تخفیف', rule: 'شرایط اجرای تخفیف' }[editor!]}
                okText={editor === 'header' && !detail ? 'ذخیره و ادامه' : 'ذخیره'} cancelText="انصراف"
                confirmLoading={busy} onOk={() => form.submit()} mask={{ closable: false }} keyboard={false} onCancel={() => void guard.requestClose()}>
                {error && <Alert type="error" showIcon message={error} />}
                <Form form={form} layout="vertical" onValuesChange={guard.markChanged} onFinish={(values) => void run(async () => {
                    if (editor === 'header') {
                        const { data } = detail ? await api.put(path, values) : await api.post('/documents', values);
                        await loadDocument(data.DocumentID);
                    } else if (editor === 'model') {
                        const simple = values.method === 'FIXED' || values.method === 'PER_UNIT';
                        const tiers = (values.method === 'TIERED' ? values.tiers : values.tiers.slice(0, 1))
                            .map((tier: { threshold?: number; value: number }) => ({ ...tier, threshold: simple ? 0 : tier.threshold }));
                        await api.post('/models', { ...values, basis: simple ? 'QUANTITY' : values.basis, tiers });
                    } else {
                        const payload = { ...values, products: (values.products ?? []).map((item: Choice) => item.value),
                            brands: values.brands ?? [], categories: values.categories ?? [],
                            suppliers: supplierSelectionForSave(values.suppliers ?? [], savedSuppliers, !!ruleId),
                            provinces: values.provinces ?? [],
                            types: values.types ?? [], activities: values.activities ?? [] };
                        if (ruleId) await api.put(path + '/rules/' + ruleId, payload);
                        else await api.post(path + '/rules', payload);
                        await loadDocument(detail!.document.DocumentID);
                    }
                    guard.reset(); setEditor(undefined); refresh((n) => n + 1);
                })}>
                    {editor === 'header' && <>
                        <Form.Item name="description" label="شرح بخشنامه" rules={required}><Input maxLength={200} /></Form.Item>
                        <Form.Item name="startsOn" label="شروع اعتبار" rules={required}><PersianDate /></Form.Item>
                        <Form.Item name="endsOn" label="پایان اعتبار"><PersianDate /></Form.Item>
                        <Form.Item name="notes" label="توضیحات"><Input.TextArea maxLength={2000} /></Form.Item>
                    </>}
                    {editor === 'model' && <>
                        <Form.Item name="model" hidden><Input /></Form.Item>
                        <Form.Item name="title" label="عنوان" rules={required}><Input disabled={Boolean(form.getFieldValue('model'))} maxLength={200} /></Form.Item>
                        <Form.Item name="kind" label="نوع تخفیف" rules={required}><Select options={options(kinds)} onChange={() => form.setFieldValue('method', 'FIXED')} /></Form.Item>
                        <Form.Item name="method" label="روش محاسبه" rules={required}><Select options={options(methods).filter(({ value }) => kind !== 'PERCENT' || ['FIXED', 'TIERED'].includes(value))} /></Form.Item>
                        <Form.Item name="basis" label="مبنای آستانه" hidden={!['TIERED', 'MULTIPLE'].includes(method)} rules={required}>
                            <Select options={options({ QUANTITY: 'تعداد واحد پایه', AMOUNT: 'مبلغ خرید (ریال)' })} />
                        </Form.Item>
                        <Form.List name="tiers">{(fields, { add, remove }) => <>
                            {(method === 'TIERED' ? fields : fields.slice(0, 1)).map(({ key, name }) => <div key={key}><Space wrap align="baseline">
                                {['TIERED', 'MULTIPLE'].includes(method) && <Form.Item name={[name, 'threshold']} label="آستانه" rules={required}><InputNumber min={1} precision={0} /></Form.Item>}
                                <Form.Item name={[name, 'value']} label={kind === 'PERCENT' ? 'درصد' : 'مبلغ (ریال)'} rules={required}>
                                    <InputNumber min={0} max={kind === 'PERCENT' ? 100 : undefined} precision={kind === 'PERCENT' ? 4 : 0} />
                                </Form.Item>
                                {method === 'TIERED' && fields.length > 1 && <Button danger onClick={() => remove(name)}>حذف پله</Button>}
                            </Space></div>)}
                            {method === 'TIERED' && fields.length < 100 && <Button onClick={() => add()}>افزودن پله</Button>}
                        </>}</Form.List>
                    </>}
                    {editor === 'rule' && <>
                        <Form.Item name="version" label="مدل و نسخه" rules={required}>
                            <Select showSearch optionFilterProp="label" options={models.filter((row) => toBool(row.IsActive) || row.ModelVersionID === form.getFieldValue('version'))
                                .map((row) => ({ value: row.ModelVersionID, label: row.Title + ' · نسخه ' + row.VersionNumber }))} />
                        </Form.Item>
                        <Form.Item name="appliesTo" label="محل اعمال" rules={required}><Select options={options(places)} /></Form.Item>
                        <Form.Item name="scope" label="نوع قانون" rules={required}>
                            <Select options={[{ value: 'SINGLE', label: 'تک‌کالایی' }, { value: 'BASKET', label: 'سبد کالا' }]}
                                onChange={() => form.setFieldValue('products', [])} />
                        </Form.Item>
                        <Form.Item name="suppliers" label="تأمین‌کنندگان"><SupplierRuleSelect searchUrl="/commerce/discounts/lookups?suppliersOnly=1" saved={savedSuppliers} /></Form.Item>
                        <Form.Item name="provinces" label="استان‌های مشتری">
                            <Select mode="multiple" allowClear showSearch={{ optionFilterProp: 'label' }}
                                placeholder="همه استان‌ها" options={provinceLabels(provinces)} />
                        </Form.Item>
                        <Form.Item name="brands" label="برند"><Select mode="multiple" placeholder="همه برندها" allowClear showSearch optionFilterProp="label"
                            options={lookup.brands.map((row) => ({ value: row.BrandID, label: row.Name }))} /></Form.Item>
                        <Form.Item name="categories" label="گروه یا زیرگروه مشمول">
                            <TreeSelect multiple treeDataSimpleMode allowClear showSearch treeNodeFilterProp="title"
                                placeholder="همه گروه‌ها" treeData={lookup.categories.map((item) => ({ id: Number(item.ProductCategoryID),
                                    pId: Number(item.ParentCategoryID ?? 0), value: Number(item.ProductCategoryID), title: item.DisplayName }))} />
                        </Form.Item>
                        <Form.Item name="products" label="کالاهای مشمول"
                            extra={scope === 'BASKET' && categoryIds ? 'با خالی‌گذاشتن کالا، همهٔ کالاهای گروه‌های انتخاب‌شده مشمول‌اند.' : undefined}
                            rules={[{ validator: (_, value: Choice[] | undefined) => {
                                const count = value?.length ?? 0;
                                if (scope === 'SINGLE') return count === 1 ? Promise.resolve() : Promise.reject(new Error('یک کالا انتخاب کنید.'));
                                return count >= 2 || (count === 0 && (categoryIds || appliesTo === 'ORDER')) ? Promise.resolve()
                                    : Promise.reject(new Error('دست‌کم دو کالا انتخاب کنید یا فقط گروه‌های مشمول را مشخص کنید.'));
                            } }]}>
                            <Select mode="multiple" labelInValue maxCount={scope === 'SINGLE' ? 1 : 500} showSearch filterOption={false} onSearch={setProductSearch}
                                options={productOptions(members)} placeholder={scope === 'BASKET' && appliesTo === 'ORDER' && !categoryIds ? 'همه اقلام سفارش' : 'انتخاب کالا'} />
                        </Form.Item>

                        <Form.Item name="payment" label="نحوه پرداخت"><Select allowClear placeholder="همه روش‌ها" options={options(payments)} /></Form.Item>
                        <Form.Item name="types" label="نوع مشتری"><Select mode="multiple" allowClear showSearch optionFilterProp="label"
                            options={lookup.types.map((row) => ({ value: row.PartyTypeID, label: row.DisplayName }))} /></Form.Item>
                        <Form.Item name="activities" label="فعالیت مشتری"><Select mode="multiple" allowClear showSearch optionFilterProp="label"
                            options={lookup.activities.map((row) => ({ value: row.ActivityID, label: row.DisplayName }))} /></Form.Item>
                        <Space wrap><Form.Item name="minQuantity" label="حداقل تعداد"><InputNumber min={1} precision={0} /></Form.Item>
                            <Form.Item name="minAmount" label="حداقل مبلغ (ریال)"><InputNumber<string> stringMode min="1" max="9223372036854775807" precision={0}
                                style={{ width: 270, maxWidth: '100%' }}
                                formatter={(value) => String(value ?? '').replace(/\B(?=(\d{3})+(?!\d))/g, ',')}
                                parser={(value) => (value ?? '').replace(/,/g, '')} /></Form.Item>
                            <Form.Item name="priority" label="اولویت" rules={required}><InputNumber min={1} precision={0} /></Form.Item>
                            <Form.Item name="active" label="فعال" valuePropName="checked"><Switch /></Form.Item></Space>
                    </>}
                </Form>
            </Modal>
        </section>
    </MainLayout>;
}
