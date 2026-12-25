import { Head } from '@inertiajs/react';
import { toBool } from '../../Utils/bool';
import { giftPurchaseQuantityLabel } from '../../Utils/giftTierQuantity';
import { CalculatorOutlined, PlusOutlined, ShoppingCartOutlined } from '@ant-design/icons';
import { Alert, Button, Card, Descriptions, Form, Input, Modal, Select, Space, Tabs, Tag } from 'antd';
import Table from '../../Components/GridTable';
import axios from 'axios';
import { registerIdleHttpClient } from '../../Utils/idleSession';
import { useEffect, useRef, useState } from 'react';
import DatePicker from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import persianFa from 'react-date-object/locales/persian_fa';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import PartyAutocomplete from '../../Components/PartyAutocomplete';
import QuantitySelect from '../../Components/QuantitySelect';
import { dateToGregorianISO, gregorianToJalaliDisplay } from '../../Utils/jalali';

const api = axios.create({ baseURL: '/commerce/order-simulator', headers: { Accept: 'application/json' } });
registerIdleHttpClient(api);
const checkoutApi = axios.create({ baseURL: '/commerce/checkout', headers: { Accept: 'application/json' } });
registerIdleHttpClient(checkoutApi);
const required = [{ required: true, message: 'انتخاب این مقدار الزامی است.' }];
const number = new Intl.NumberFormat('fa-IR');
const decimal = new Intl.NumberFormat('fa-IR', { maximumFractionDigits: 4 });
const amount = (value?: string | number | bigint | null) => value == null ? '—' : number.format(BigInt(value));
const ruleLabel = { SALE_BASE: 'قیمت پایه', CUSTOMER: 'شرط مشتری', QUANTITY: 'شرط تعداد', COMBINED: 'شرط مشتری و تعداد' };
type Option = { value: number; label: string };
type InputLine = { product?: Option; unitId?: number; quantity?: number };
type Lookup = {
    products: { ProductID: number; ProductCode: string; Name: string }[];
    parties: { PartyID: number; DisplayName: string }[];
    brands: { BrandID: number; Name: string }[];
    units: { ProductID: number; PackagingTypeID: number; Name: string }[];
};
type Price = { Status: string; SaleDocumentID?: number; SaleItemID?: number; PriceReason?: keyof typeof ruleLabel; BaseQuantity: string };
type Line = { LineID: number; ProductID: number; ProductName: string; UnitName: string; Quantity: number; UnitPrice: string | null; Price: Price;
    Financial: { Gross: string; LineDiscount: string; NetRial: string } | null };
type Award = { RuleID: number; DocumentID: number; ModelVersionID: number; TierID: number; GiftProductID: number; GiftUnitID: number;
    GiftProductName: string; GiftUnit: string; GiftQuantity: string; ParticipatingBaseQuantity: string; ModelTitle: string; VersionNumber: number; Priority: number };
type Discount = { RuleID: number; DocumentID: number; ModelVersionID: number; TierID: number; Kind: 'RIAL' | 'PERCENT'; AppliesTo: 'LINE' | 'ORDER';
    CalculationBase: string; DiscountRial: string; DefinedValue: string; ModelTitle: string; VersionNumber: number; Priority: number };
type Allocation = { RuleID: number; LineID: number; LineBasis: string; AllocatedRial: string | null };
type GiftParticipation = { RuleID: number; ProductID: number; PurchaseQuantity: string };
export type RulePreview = { kind: 'gift' | 'discount'; document: number; rule?: number };
type RuleEvaluation = { Outcome: string; MatchedQuantity?: string; MatchedAmount?: string; RequiredQuantity?: string; RequiredAmount?: string; TierID?: number; Threshold?: string; MaxThreshold?: string; DefinedValue?: string; GiftProductID?: number };
type RuleDiagnostic = {
    RuleID: number; DocumentID: number; Priority: number; ModelTitle: string; VersionNumber: number; HeaderEligible: boolean;
    ActiveOK: boolean; DateOK: boolean; PaymentOK: boolean; BrandScopeOK: boolean; CustomerTypeOK: boolean; CustomerActivityOK: boolean;
    ProvinceOK?: boolean; ProvinceMissing?: boolean;
    RequiredQuantity?: string; RequiredAmount?: string;
    ProductConditions: { ProductID: number; ProductName: string; SupplierOK: boolean; BrandOK: boolean; CategoryOK: boolean; ProductOK: boolean }[];
    Evaluations: RuleEvaluation[];
};
type Calculation = { diagnostics?: RuleDiagnostic[]; complete: boolean; lines: Line[]; awards: Award[]; discounts: Discount[]; allocations: Allocation[];
    giftParticipation: GiftParticipation[];
    giftTotals: Pick<Award, 'GiftProductID' | 'GiftUnitID' | 'GiftProductName' | 'GiftUnit' | 'GiftQuantity'>[];
    summary: { GrossRial: string; LineDiscountRial: string; OrderDiscountRial: string; TotalDiscountRial: string; PayableRial: string } | null };
type OrderInput = { party: Option; brand?: number; date?: string; payment: 'CASH' | 'NON_CASH'; notes?: string; items: InputLine[] };
type CheckoutOptions = {
    products: (Lookup['products'][number] & { units: Omit<Lookup['units'][number], 'ProductID'>[] })[];
    customers: Lookup['parties'];
    brands: { BrandID: number; BrandName: string }[];
};
type CheckoutGroup = Omit<Calculation, 'giftTotals'> & {
    group: { BrandID: number; BrandName: string; SupplierName: string; ResponsibleName: string };
    financial: NonNullable<Line['Financial']>[];
};
type CheckoutPreview = { orders: CheckoutGroup[]; quote: string | null; requestId: string };
type CheckoutConfirmation = Pick<CheckoutPreview, 'quote' | 'requestId'> & {
    input: { party: number; payment: OrderInput['payment']; notes?: string; items: { productId: number; unitId?: number; quantity?: number }[] };
};

function checkoutCalculation(order: CheckoutGroup): Calculation {
    const giftTotals = new Map<string, Calculation['giftTotals'][number]>();
    for (const gift of order.awards) {
        const key = gift.GiftProductID + ':' + gift.GiftUnitID;
        const previous = giftTotals.get(key);
        giftTotals.set(key, { ...gift, GiftQuantity: String(BigInt(gift.GiftQuantity) + BigInt(previous?.GiftQuantity ?? 0)) });
    }
    return {
        ...order,
        lines: order.lines.map((line, index) => ({ ...line, Financial: order.financial[index] ?? null })),
        allocations: order.allocations.map(entry => ({ ...entry, LineID: order.lines[Number(entry.LineID) - 1]?.LineID ?? entry.LineID })),
        giftTotals: [...giftTotals.values()],
        summary: order.summary && { ...order.summary,
            TotalDiscountRial: String(BigInt(order.summary.LineDiscountRial) + BigInt(order.summary.OrderDiscountRial)) },
    };
}

function checkoutOverview(calculations: Calculation[]): Calculation {
    const totals = calculations.every(row => row.summary !== null) ? {
        GrossRial: '0', LineDiscountRial: '0', OrderDiscountRial: '0', TotalDiscountRial: '0', PayableRial: '0',
    } : null;
    if (totals) {
        for (const calculation of calculations) {
            for (const key of Object.keys(totals) as (keyof typeof totals)[]) {
                totals[key] = String(BigInt(totals[key]) + BigInt(calculation.summary![key]));
            }
        }
    }
    return {
        complete: calculations.every(row => row.complete), summary: totals, awards: [], discounts: [], giftTotals: [], giftParticipation: [], allocations: [],
        lines: calculations.flatMap(row => row.lines),
    };
}
type ConditionKind = 'price' | 'gift' | 'discount';
type ConditionData = {
    document: { Description?: string; StartsOn?: string; EndsOn?: string; EffectiveFrom?: string; EffectiveTo?: string };
    model?: { Title: string; VersionNumber: number; Method: string; Basis?: string; Kind?: string;
        Tiers: { MinQuantity?: string; MaxQuantity?: string | number | null; GiftQuantity?: string; Threshold?: string; DiscountValue?: string }[] };
    rule: {
        Scope?: 'SINGLE' | 'BASKET' | 'GROUP'; AppliesTo?: 'LINE' | 'ORDER'; Priority?: number; PaymentMethod?: string;
        BrandID?: number; CategoryName?: string; PurchaseUnit?: string; GiftProductName?: string; GiftUnit?: string;
        RuleType?: keyof typeof ruleLabel; QuantityOperator?: 'GT' | 'GTE'; MinQuantity?: string; MinAmount?: string; Amount?: string;
        Products: { Name: string }[]; RuleBrands: { Name: string }[]; RuleSuppliers?: { Name: string }[]; RuleCategories: { DisplayName: string }[];
        Types: { PartyTypeID: number }[]; Activities: { ActivityID: number }[]; CustomerTypes: { PartyTypeID: number }[];
    };
    brands: { BrandID: number; Name: string }[];
    types: { PartyTypeID: number; DisplayName: string }[];
    activities: { ActivityID: number; DisplayName: string }[];
};
const empty: Lookup = { products: [], parties: [], brands: [], units: [] };
const baseUnit = (units: Lookup['units'], productId?: number) =>
    units.find((unit) => Number(unit.ProductID) === productId && unit.Name.trim() === 'عدد');
const statusText = (error: unknown) => axios.isAxiosError(error)
    ? error.response?.status === 403 ? 'مجوز مشاهدهٔ شبیه‌ساز یا یکی از موتورهای فروش را ندارید.'
        : error.response?.data?.message ?? 'ارتباط با سرور برقرار نشد.'
    : 'محاسبه انجام نشد.';

function SimulationDate({ value, onChange }: { value?: string; onChange?: (value: string) => void }) {
    return <DatePicker calendar={persian} locale={persianFa} format="YYYY/MM/DD" calendarPosition="bottom-right" zIndex={1200}
        value={value ? new Date(value + 'T12:00:00') : null}
        onChange={(date) => onChange?.(dateToGregorianISO(date?.toDate() ?? null) ?? '')}
        render={(display, open) => <Input readOnly value={display} aria-label="تاریخ سفارش" placeholder="انتخاب تاریخ" onClick={open}
            onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); open(); } }} />} />;
}

export default function OrderSimulator({ checkoutDate, preview }: { checkoutDate?: string; preview?: RulePreview } = {}) {
    const checkout = checkoutDate !== undefined;
    const title = checkout ? 'ثبت سفارش مشتری' : 'شبیه‌ساز سفارش فروش';
    const [form] = Form.useForm();
    const [lookup, setLookup] = useState(empty);
    const [lookupBrand, setLookupBrand] = useState<number>();
    const [lookupParty, setLookupParty] = useState<number>();
    const [productSearch, setProductSearch] = useState('');
    const [selectionRevision, setSelectionRevision] = useState(0);
    const defaults = useRef(new Map<number, number>());
    const [error, setError] = useState('');
    const [lookupError, setLookupError] = useState('');
    const [busy, setBusy] = useState(false);
    const [result, setResult] = useState<Calculation>();
    const [orderResults, setOrderResults] = useState<{ group: { BrandID: number; BrandName: string; SupplierName?: string; ResponsibleName?: string }; result: Calculation }[]>([]);
    const [confirmation, setConfirmation] = useState<CheckoutConfirmation>();
    const [confirming, setConfirming] = useState(false);
    const [receipt, setReceipt] = useState('');
    const checkoutUnits = useRef(new Map<number, Lookup['units']>());
    const request = useRef<AbortController | null>(null);
    const autoTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
    const inputRevision = useRef(0);
    const items = Form.useWatch('items', { form, preserve: true }) as InputLine[] | undefined;
    const party = Form.useWatch('party', form) as Option | undefined;
    const brand = Form.useWatch('brand', form) as number | undefined;
    const selected = [...new Set((items ?? []).flatMap((item) => item?.product ? [item.product.value] : []))].join(',');

    useEffect(() => {
        const controller = new AbortController();
        const timer = setTimeout(() => {
            const params = new URLSearchParams({ productSearch });
            if (brand != null) params.set('brand', String(brand));
            if (selected) selected.split(',').forEach((id) => params.append('selected[]', id));
            const lookupRequest = checkout
                ? checkoutApi.get<CheckoutOptions>('/options', {
                    params: { brand, party: party?.value, productSearch }, signal: controller.signal,
                }).then(({ data }) => {
                    if (!controller.signal.aborted) {
                        for (const product of data.products) {
                            checkoutUnits.current.set(Number(product.ProductID), product.units.map(unit => ({ ...unit, ProductID: product.ProductID })));
                        }
                        const keep = new Set([...data.products.map(row => Number(row.ProductID)), ...selected.split(',').map(Number)]);
                        for (const id of checkoutUnits.current.keys()) {
                            if (!keep.has(id)) checkoutUnits.current.delete(id);
                        }
                    }
                    return { data: {
                        products: data.products, parties: data.customers,
                        brands: data.brands.map(row => ({ BrandID: row.BrandID, Name: row.BrandName })),
                        units: [...checkoutUnits.current.values()].flat(),
                    } };
                })
                : api.get<Lookup>('/lookups', { params, signal: controller.signal });
            lookupRequest.then(async ({ data }) => {
                if (controller.signal.aborted) return;
                setLookup(data);
                setLookupBrand(brand);
                setLookupParty(party?.value);
                setLookupError('');
                let changed = false;
                const eligibleProducts = new Set(data.units.map((unit) => Number(unit.ProductID)));
                const pending = (form.getFieldValue('items') ?? []) as InputLine[];
                const ids = [...new Set(pending.flatMap((item) => item?.product && item.quantity == null
                    && eligibleProducts.has(item.product.value) && !defaults.current.has(item.product.value) ? [item.product.value] : []))];
                await Promise.all((checkout ? [] : ids).map(async (id) => {
                    const { data: response } = await api.get<{ quantity: number }>('/products/' + id + '/defaults', { signal: controller.signal });
                    if (!controller.signal.aborted) defaults.current.set(id, response.quantity);
                }));
                if (controller.signal.aborted) return;
                const currentItems = (form.getFieldValue('items') ?? []) as InputLine[];
                currentItems.forEach((item, index) => {
                    if (!item?.product) return;
                    if (!checkout && brand != null && selected.split(',').includes(String(item.product.value)) && !eligibleProducts.has(item.product.value)) {
                        form.setFieldValue(['items', index, 'product'], undefined);
                        form.setFieldValue(['items', index, 'unitId'], undefined);
                        changed = true;
                        return;
                    }
                    const defaultUnit = baseUnit(data.units, item.product.value) ?? (checkout
                        ? data.units.find(unit => Number(unit.ProductID) === item.product?.value) : undefined);
                    if (item.quantity == null && defaults.current.has(item.product.value)) {
                        const useBase = defaultUnit && (item.unitId == null || Number(item.unitId) === Number(defaultUnit.PackagingTypeID));
                        form.setFieldValue(['items', index, 'quantity'], useBase ? defaults.current.get(item.product.value) : 1);
                        changed = true;
                    }
                    if (item.unitId != null) return;
                    if (!defaultUnit) return;
                    form.setFieldValue(['items', index, 'unitId'], Number(defaultUnit.PackagingTypeID));
                    changed = true;
                });
                if (changed) scheduleCalculation();
            }).catch((failure) => { if (!controller.signal.aborted) setLookupError(requestError(failure)); });
        }, 180);
        return () => { clearTimeout(timer); controller.abort(); };
    }, [productSearch, selected, brand, party?.value, form, selectionRevision, checkout]);
    useEffect(() => () => {
        request.current?.abort();
        if (autoTimer.current !== null) clearTimeout(autoTimer.current);
        inputRevision.current += 1;
    }, []);

    function invalidate() {
        inputRevision.current += 1;
        if (autoTimer.current !== null) clearTimeout(autoTimer.current);
        autoTimer.current = null;
        request.current?.abort();
        request.current = null;
        setBusy(false);
        setResult(undefined);
        setOrderResults([]);
        setConfirmation(undefined);
        setError('');
    }

    function scheduleCalculation() {
        setReceipt('');
        invalidate();
        const revision = inputRevision.current;
        autoTimer.current = setTimeout(() => {
            autoTimer.current = null;
            void form.validateFields({ validateOnly: true }).then((values) => {
                if (inputRevision.current === revision) void calculate(values);
            }).catch(() => {
                // Incomplete drafts wait for the user to finish the required fields.
            });
        }, 450);
    }

    function withSelected(options: Option[], option?: Option) {
        return option && !options.some((entry) => entry.value === option.value) ? [option, ...options] : options;
    }

    const requestError = (error: unknown) => checkout && axios.isAxiosError(error)
        ? error.response?.data?.message ?? 'ارتباط با سرور برقرار نشد.' : statusText(error);

    async function calculate(values: OrderInput) {
        invalidate();
        const controller = new AbortController();
        request.current = controller;
        setBusy(true);
        try {
            const items = values.items.map(item => ({ productId: item.product!.value, unitId: item.unitId, quantity: item.quantity }));
            if (checkout) {
                const input = { party: values.party.value, payment: values.payment, notes: values.notes, items };
                const { data } = await checkoutApi.post<CheckoutPreview>('/calculate', input, { signal: controller.signal });
                if (controller.signal.aborted) return;
                const orders = data.orders.map(order => ({ group: order.group, result: checkoutCalculation(order) }));
                setOrderResults(orders);
                setResult(checkoutOverview(orders.map(order => order.result)));
                setConfirmation({ input, quote: data.quote, requestId: data.requestId });
            } else if (preview) {
                const { data } = await api.post<{ previewGroups: typeof orderResults }>('/calculate',
                    { ...values, party: values.party.value, items, preview }, { signal: controller.signal });
                if (controller.signal.aborted) return;
                setOrderResults(data.previewGroups);
                setResult(checkoutOverview(data.previewGroups.map(order => order.result)));
            } else {
                const response = await api.post<Calculation>('/calculate', { ...values, party: values.party.value, items }, { signal: controller.signal });
                if (!controller.signal.aborted) setResult(response.data);
            }
        } catch (failure) {
            if (!controller.signal.aborted) setError(requestError(failure));
        } finally {
            if (request.current === controller) { request.current = null; setBusy(false); }
        }
    }

    async function confirmOrder() {
        if (!confirmation?.quote || confirming || busy) return;
        setConfirming(true);
        setError('');
        try {
            const { data } = await checkoutApi.post<{ orders: { OrderID: string }[] }>('/confirm', {
                ...confirmation.input, quote: confirmation.quote, requestId: confirmation.requestId,
            });
            form.setFieldValue('items', [{ quantity: 1 }]);
            form.setFieldValue('notes', undefined);
            invalidate();
            setReceipt('سفارش‌های ثبت‌شده ' + data.orders.map(order => order.OrderID).join('، '));
        } catch (failure) {
            setError(requestError(failure));
        } finally {
            setConfirming(false);
        }
    }

    const productOptionsReady = lookupBrand === brand && (!checkout || lookupParty === party?.value);
    const productOptions = productOptionsReady
        ? lookup.products.map((item) => ({ value: Number(item.ProductID), label: item.ProductCode + ' · ' + item.Name }))
        : [];
    const byLine = new Map(result?.lines.map((line) => [Number(line.LineID), line]));
    const byRule = new Map(result?.discounts.map((discount) => [Number(discount.RuleID), discount]));
    const percentageForLine = (lineId: number) => {
        const order = orderResults.find(item => item.result.lines.some(line => Number(line.LineID) === lineId))?.result;
        return (order ?? result)?.allocations.flatMap((entry) => {
            const discount = order ? order.discounts.find(row => Number(row.RuleID) === Number(entry.RuleID)) : byRule.get(Number(entry.RuleID));
            return Number(entry.LineID) === lineId && entry.AllocatedRial != null && discount?.Kind === 'PERCENT' && discount.DefinedValue != null
                ? [decimal.format(Number(discount.DefinedValue)) + '٪'] : [];
        }).join('، ');
    };

    const partyField = <Form.Item name="party" label="مشتری" rules={required}>
        <PartyAutocomplete<Option> labelInValue style={{ minWidth: 240 }}
            searchUrl={(checkout ? '/commerce/checkout/options' : '/commerce/order-simulator/lookups')
                + '?customersOnly=1' + (brand == null ? '' : `&brand=${brand}`)}
            queryParam={checkout ? 'customerSearch' : 'partySearch'}
            selectedOptions={party ? [party] : []} />
    </Form.Item>;

    const contents = <section dir="rtl">
            {!preview && <PageHeader title={title} icon={checkout ? <ShoppingCartOutlined /> : <CalculatorOutlined />} />}
            {preview && <Alert type="info" showIcon message={'آزمایش بخشنامه ' + number.format(preview.document) + (preview.rule ? ' · قانون ' + number.format(preview.rule) : ' · تمام قوانین')} description="قوانین معتبر و برگه انتخاب‌شده با اولویت واقعی بررسی می‌شوند. هیچ سفارشی ثبت نمی‌شود." style={{ marginBottom: 12 }} />}
            <Space direction="vertical" size="middle" style={{ width: '100%' }}>
                {lookupError && <Alert type="error" showIcon message={lookupError} />}
                {error && <Alert type="error" showIcon message={error} />}
                {receipt && <Alert type="success" showIcon message={receipt} />}
                <Card title={checkout ? 'سفارش مشتری' : 'سفارش آزمایشی'}>
                    <Form form={form} layout="vertical" initialValues={{ items: [{ quantity: 1 }] }}
                        disabled={confirming} onValuesChange={changed => {
                            if (checkout && ('party' in changed || 'brand' in changed)) {
                                checkoutUnits.current.clear();
                                form.setFieldValue('items', [{ quantity: 1 }]);
                                setProductSearch('');
                            }
                            scheduleCalculation();
                        }} onFinish={calculate}>
                        <Space wrap align="baseline">
                            {!checkout && partyField}
                            <Form.Item name="brand" label="برند"><Select allowClear showSearch optionFilterProp="label" style={{ minWidth: 150 }}
                                onChange={() => { if (checkout) { form.setFieldValue('party', undefined); setProductSearch(''); } }}
                                options={lookup.brands.map((row) => ({ value: Number(row.BrandID), label: row.Name }))} /></Form.Item>
                            {checkout && partyField}
                            {checkout ? <Form.Item label="تاریخ سفارش"><Input aria-label="تاریخ سفارش" readOnly value={gregorianToJalaliDisplay(checkoutDate)} /></Form.Item>
                                : <Form.Item name="date" label="تاریخ سفارش" rules={required}><SimulationDate /></Form.Item>}
                            <Form.Item name="payment" label="نحوه پرداخت" rules={[{ required: true, message: 'نحوه پرداخت را انتخاب کنید.' }]}>
                                <Select placeholder="انتخاب کنید" style={{ minWidth: 135 }}
                                options={[{ value: 'CASH', label: 'نقدی' }, { value: 'NON_CASH', label: 'غیرنقدی' }]} /></Form.Item>
                        </Space>
                        {checkout && <Form.Item name="notes" label="توضیحات"><Input.TextArea maxLength={1000} autoSize={{ minRows: 1, maxRows: 4 }} /></Form.Item>}
                        <Form.List name="items">{(fields, { add, remove }) => <>
                            <Table dataSource={fields} rowKey="key" size="small" pagination={false} scroll={{ x: 1160 }}
                                summary={() => <Table.Summary.Row style={{ fontWeight: 700 }}>
                                    <Table.Summary.Cell index={0} colSpan={5}>جمع ردیف‌های خرید</Table.Summary.Cell>
                                    <Table.Summary.Cell index={5}>{amount(result?.summary?.GrossRial)}</Table.Summary.Cell>
                                    <Table.Summary.Cell index={6}>{amount(result?.summary?.LineDiscountRial)}</Table.Summary.Cell>
                                    <Table.Summary.Cell index={7}>—</Table.Summary.Cell>
                                    <Table.Summary.Cell index={8}>{result?.summary
                                        ? amount(BigInt(result.summary.PayableRial) + BigInt(result.summary.OrderDiscountRial)) : '—'}</Table.Summary.Cell>
                                    <Table.Summary.Cell index={9} />
                                </Table.Summary.Row>}
                                onRow={(_, index) => ({ style: byLine.get((index ?? 0) + 1)?.UnitPrice === null ? { background: 'rgba(255, 160, 58, 0.16)' } : undefined })}
                                columns={[
                                    { title: 'ردیف', width: 55, render: (_, __, index) => number.format(index + 1) },
                                    { title: 'کالا', width: 215, render: (_, { name }) => <Form.Item name={[name, 'product']} rules={required} style={{ margin: 0 }}>
                                        <Select labelInValue showSearch filterOption={false} onSearch={setProductSearch} placeholder="جست‌وجوی کالا" disabled={!productOptionsReady}
                                            options={withSelected(productOptions, items?.[name]?.product)}
                                            onChange={(product: Option) => {
                                                const unit = baseUnit(lookup.units, product.value) ?? (checkout
                                                    ? lookup.units.find(row => Number(row.ProductID) === product.value) : undefined);
                                                form.setFieldValue(['items', name, 'unitId'], unit ? Number(unit.PackagingTypeID) : undefined);
                                                form.setFieldValue(['items', name, 'quantity'], checkout ? 1 : undefined);
                                                setSelectionRevision((revision) => revision + 1);
                                                scheduleCalculation();
                                            }} />
                                    </Form.Item> },
                                    { title: 'بسته‌بندی', width: 130, render: (_, { name }) => <Form.Item name={[name, 'unitId']} rules={required} style={{ margin: 0 }}>
                                        <Select aria-label={'بسته‌بندی ردیف ' + (name + 1)} disabled={!items?.[name]?.product}
                                            options={lookup.units.filter((unit) => Number(unit.ProductID) === items?.[name]?.product?.value)
                                                .map((unit) => ({ value: Number(unit.PackagingTypeID), label: unit.Name }))} />
                                    </Form.Item> },
                                    { title: 'تعداد', width: 85, render: (_, { name }) => <Form.Item name={[name, 'quantity']} rules={required} style={{ margin: 0 }}>
                                        <QuantitySelect max={100} label={'تعداد ردیف ' + (name + 1)} disabled={confirming} />
                                    </Form.Item> },
                                    { title: 'قیمت واحد (ریال)', width: 130, render: (_, __, index) => {
                                        const line = byLine.get(index + 1);
                                        return line && line.UnitPrice == null ? <Tag color="orange">بدون قیمت معتبر</Tag> : amount(line?.UnitPrice);
                                    } },
                                    { title: 'ناخالص (ریال)', render: (_, __, index) => amount(byLine.get(index + 1)?.Financial?.Gross) },
                                    { title: 'تخفیف (ریال)', render: (_, __, index) => amount(byLine.get(index + 1)?.Financial?.LineDiscount) },
                                    { title: 'درصد تخفیف', render: (_, __, index) => percentageForLine(index + 1) || '—' },
                                    { title: 'خالص ردیف (ریال)', render: (_, __, index) => amount(byLine.get(index + 1)?.Financial?.NetRial) },
                                    { title: 'عملیات', width: 80, render: (_, { name }) => <Button size="small" danger disabled={fields.length === 1}
                                        onClick={() => { remove(name); scheduleCalculation(); }}>حذف</Button> },
                                ]} />
                            <Space wrap style={{ marginTop: 12 }}>
                                <Button icon={<PlusOutlined />} disabled={fields.length >= 500} onClick={() => { add({ quantity: 1 }); scheduleCalculation(); }}>افزودن قلم</Button>
                                <Button type="primary" htmlType="submit" loading={busy}>محاسبه سفارش</Button>
                                <Button onClick={() => { form.resetFields(); setProductSearch(''); setReceipt(''); invalidate(); }}>بازنشانی</Button>
                                {checkout && <Button disabled={!confirmation?.quote || busy} loading={confirming} onClick={() => void confirmOrder()}>تأیید و ثبت سفارش‌ها</Button>}
                            </Space>
                        </>}</Form.List>
                    </Form>
                </Card>
                {preview && result?.summary && <Card title="نتیجه ترکیبی نهایی"><Descriptions size="small" items={[
                    { key: 'gross', label: 'مبلغ اولیه (ریال)', children: amount(result.summary.GrossRial) },
                    { key: 'discount', label: 'مجموع تخفیف (ریال)', children: amount(result.summary.TotalDiscountRial) },
                    { key: 'payable', label: 'مبلغ نهایی (ریال)', children: amount(result.summary.PayableRial) },
                ]} /></Card>}
                {checkout || preview ? orderResults.map(({ group, result }) => <Card key={group.BrandID} title={group.BrandName}
                    extra={checkout ? group.SupplierName + ' · ' + group.ResponsibleName : undefined}>
                    <Space direction="vertical" style={{ width: '100%' }}>
                        {preview && <RuleDiagnostics calculation={result} preview={preview} />}
                        <SimulationResult calculation={result} showConditions={!checkout} />
                    </Space>
                </Card>) : result && <SimulationResult calculation={result} />}
            </Space>
        </section>;
    return preview ? contents : <MainLayout><Head title={title} />{contents}</MainLayout>;
}

const outcomeLabels: Record<string, string> = {
    APPLIED: 'قانون اعمال شد', NO_MATCH: 'هیچ قلم مشمول تمام شروط نیست', NO_REMAINING_MATCH: 'قلم مشمول باقی نمانده است؛ شروط و اولویت قوانین را بررسی کنید',
    PRIORITY: 'قانون با اولویت بالاتر اقلام را مصرف کرده است', BELOW_TIER: 'حد نصاب پله محقق نشده است', MIN_QUANTITY: 'حداقل تعداد محقق نشده است',
    OUTSIDE_TIER_RANGES: 'تعداد خرید خارج از بازه‌های تعریف‌شده است',
    MIN_AMOUNT: 'حداقل مبلغ محقق نشده است', ZERO_BASE: 'مبنای محاسبه صفر است', ZERO_DISCOUNT: 'تخفیف محاسبه‌شده صفر است', PACKAGING_UNAVAILABLE: 'بسته‌بندی خرید یا جایزه معتبر نیست',
};

function RuleDiagnostics({ calculation, preview }: { calculation: Calculation; preview: RulePreview }) {
    const check = (label: string, value: boolean) => <Tag key={label} color={toBool(value) ? 'green' : 'red'}>{label} · {toBool(value) ? 'احراز شد' : 'احراز نشد'}</Tag>;
    const rules = [...(calculation.diagnostics ?? [])].sort((a, b) => Number(b.RuleID === preview.rule) - Number(a.RuleID === preview.rule) || a.Priority - b.Priority || a.RuleID - b.RuleID);
    if (!rules.length) return <Alert type="warning" message={!calculation.complete && preview.kind === 'discount' ? 'قیمت معتبر برای همه اقلام موجود نیست؛ تخفیف محاسبه نشد.' : 'قانونی در برگه برای بررسی وجود ندارد.'} />;
    return <Card size="small" title="نتیجه قوانین برگه" style={{ width: '100%' }}><Space direction="vertical" style={{ width: '100%' }}>
        {rules.map(rule => <Card key={rule.RuleID} size="small" title={<Space wrap>قانون {number.format(rule.RuleID)} · {rule.ModelTitle} {rule.RuleID === preview.rule && <Tag color="blue">قانون انتخاب‌شده</Tag>}</Space>} extra={'اولویت ' + number.format(rule.Priority)}>
            <Space wrap>{check('فعال بودن', rule.ActiveOK)}{check('تاریخ', rule.DateOK)}{check('پرداخت', rule.PaymentOK)}{check('برند سفارش', rule.BrandScopeOK)}{check('نوع مشتری', rule.CustomerTypeOK)}{check('فعالیت مشتری', rule.CustomerActivityOK)}</Space>
            {rule.ProvinceOK !== undefined && <Space wrap>
                {check('استان مشتری', rule.ProvinceOK)}
                {!toBool(rule.ProvinceOK) && <span>{toBool(rule.ProvinceMissing)
                    ? 'استان نشانی اصلی مشتری ثبت نشده است.'
                    : 'استان نشانی اصلی مشتری در شرایط این قانون نیست.'}</span>}
            </Space>}
            <Table size="small" pagination={false} rowKey="ProductID" dataSource={rule.ProductConditions} columns={[
                { title: 'کالا', dataIndex: 'ProductName' }, { title: 'تأمین‌کننده', render: (_, item) => check('تأمین‌کننده', item.SupplierOK) },
                { title: 'برند', render: (_, item) => check('برند', item.BrandOK) }, { title: 'گروه کالا', render: (_, item) => check('گروه', item.CategoryOK) },
                { title: 'شرط کالا', render: (_, item) => check('کالا', item.ProductOK) },
            ]} />
            {!rule.Evaluations.length ? <Alert type="warning" message={!toBool(rule.HeaderEligible) ? 'شرایط عمومی قانون احراز نشده است.' : 'قانون به دلیل اعمال قانون سفارش با اولویت بالاتر بررسی نشد.'} /> : rule.Evaluations.map((evaluation, index) => <Descriptions key={index} size="small" bordered column={2} items={[
                { key: 'status', label: 'نتیجه', children: <Tag color={evaluation.Outcome === 'APPLIED' ? 'green' : 'orange'}>{outcomeLabels[evaluation.Outcome] ?? evaluation.Outcome}</Tag> },
                { key: 'qty', label: 'تعداد مشمول (عدد)', children: amount(evaluation.MatchedQuantity) },
                { key: 'base', label: 'مبلغ مشمول (ریال)', children: amount(evaluation.MatchedAmount) },
                { key: 'minQty', label: 'حداقل تعداد (عدد)', children: amount(evaluation.RequiredQuantity ?? rule.RequiredQuantity) },
                { key: 'minAmount', label: 'حداقل مبلغ (ریال)', children: amount(evaluation.RequiredAmount ?? rule.RequiredAmount) },
                { key: 'tier', label: 'پله اعمال‌شده', children: evaluation.TierID ? number.format(evaluation.TierID) + ' · ' + (evaluation.MaxThreshold != null
                    ? giftPurchaseQuantityLabel(evaluation.Threshold, evaluation.MaxThreshold, 'TIERED') + ' عدد'
                    : 'آستانه ' + amount(evaluation.Threshold)) : '—' },
            ]} />)}
            {calculation.discounts.filter(row => preview.kind === 'discount' && row.RuleID === rule.RuleID).map(row => <Tag key={row.RuleID} color="green">{row.Kind === 'PERCENT' ? decimal.format(Number(row.DefinedValue)) + '٪ · ' : ''}{amount(row.DiscountRial)} ریال تخفیف</Tag>)}
            {calculation.awards.filter(row => preview.kind === 'gift' && row.RuleID === rule.RuleID).map(row => <Tag key={row.GiftProductID} color="green">{row.GiftProductName} · {amount(row.GiftQuantity)} {row.GiftUnit}</Tag>)}
        </Card>)}
        <Alert type="info" message="قوانین معتبر دیگر در جدول تخفیفات و جوایز زیر با شماره بخشنامه مشخص شده‌اند و در مبلغ نهایی لحاظ شده‌اند." />
    </Space></Card>;
}

function SimulationResult({ calculation, showConditions = true }: { calculation: Calculation; showConditions?: boolean }) {
    const { summary, awards, discounts, allocations, giftTotals, giftParticipation, lines } = calculation;
    const [openGift, setOpenGift] = useState<React.Key>();
    const [openDiscount, setOpenDiscount] = useState<React.Key>();
    const [condition, setCondition] = useState<{ kind: ConditionKind; document: number; rule: number }>();
    const giftKey = (row: Award) => row.RuleID + '-' + row.GiftProductID;
    const lineNames = new Map(lines.map((line) => [Number(line.LineID), line.ProductName]));
    const productNames = new Map(lines.map((line) => [Number(line.ProductID), line.ProductName]));

    function giftDetails(row: Award) {
        const sameRuleHasMultipleAwards = awards.some((award) => award.RuleID === row.RuleID && giftKey(award) !== giftKey(row));
        const purchased = giftParticipation.filter((item) => item.RuleID === row.RuleID &&
            (!sameRuleHasMultipleAwards || Number(item.ProductID) === Number(row.GiftProductID)));
        return <Space direction="vertical" style={{ width: '100%' }}>
            <Descriptions size="small" items={[
                { key: 'purchase', label: 'خرید مؤثر (عدد)', children: amount(row.ParticipatingBaseQuantity) },
                { key: 'award', label: 'جایزه', children: amount(row.GiftQuantity) + ' ' + row.GiftUnit },
                { key: 'version', label: 'شناسه نسخهٔ مدل', children: row.ModelVersionID },
            ]} />
            <Table dataSource={purchased} rowKey="ProductID" size="small" pagination={false} columns={[
                { title: 'کالای مشمول', render: (_, item) => productNames.get(Number(item.ProductID)) ?? item.ProductID },
                { title: 'تعداد خرید مؤثر (عدد)', dataIndex: 'PurchaseQuantity', render: amount },
            ]} />
        </Space>;
    }

    function discountDetails(row: Discount) {
        return <Table dataSource={allocations.filter((item) => item.RuleID === row.RuleID)}
            rowKey="LineID" size="small" pagination={false} columns={[
                { title: 'ردیف', dataIndex: 'LineID' },
                { title: 'کالای مشمول', render: (_, item) => lineNames.get(Number(item.LineID)) ?? '—' },
                { title: 'مبلغ مبنای ردیف (ریال)', dataIndex: 'LineBasis', render: amount },
                ...(row.AppliesTo === 'LINE' ? [{ title: 'سهم تخفیف (ریال)', dataIndex: 'AllocatedRial', render: amount }] : []),
            ]} />;
    }
    return <>
        {condition && <ConditionModal {...condition} close={() => setCondition(undefined)} />}
        {!calculation.complete && <Alert type="warning" showIcon message="محاسبه مالی ناقص"
            description="برای تکمیل تخفیفات و مبلغ قابل پرداخت، همهٔ ردیف‌های خرید باید قیمت معتبر داشته باشند." />}
        <Card title="نتایج محاسبه">
            <Tabs items={[
                { key: 'gifts', label: 'جوایز', children: <Table dataSource={awards} rowKey={giftKey}
                    expandable={{ expandedRowRender: giftDetails, expandedRowKeys: openGift === undefined ? [] : [openGift], showExpandColumn: false }}
                    size="small" pagination={false} scroll={{ x: 850 }} columns={[
                        { title: 'کالای جایزه', dataIndex: 'GiftProductName' }, { title: 'واحد', dataIndex: 'GiftUnit' },
                        { title: 'تعداد', dataIndex: 'GiftQuantity', render: amount }, { title: 'بخشنامه', render: (_, row) => showConditions ? <Button type="link" onClick={() => setCondition({ kind: 'gift', document: row.DocumentID, rule: row.RuleID })}>{row.DocumentID}</Button> : row.DocumentID },
                        { title: 'مدل و نسخه', render: (_, row) => row.ModelTitle ? row.ModelTitle + ' · ' + row.VersionNumber : row.ModelVersionID },
                        { title: 'قانون', dataIndex: 'RuleID' }, { title: 'پله', dataIndex: 'TierID' }, { title: 'اولویت', dataIndex: 'Priority' },
                        { title: 'عملیات', render: (_, row) => <Button size="small" onClick={() => setOpenGift(openGift === giftKey(row) ? undefined : giftKey(row))}>
                            {openGift === giftKey(row) ? 'بستن جزئیات' : 'جزئیات'}
                        </Button> },
                    ]} /> },
                { key: 'discounts', label: 'تخفیفات', children: !calculation.complete ? <Alert type="info" message="تخفیفات پس از تکمیل قیمت‌ها محاسبه می‌شوند." /> :
                    <Space direction="vertical" style={{ width: '100%' }}>
                        <Table dataSource={discounts} rowKey="RuleID" size="small" scroll={{ x: 1050 }} pagination={false} columns={[
                            { title: 'نوع', render: (_, row) => row.Kind === 'PERCENT' ? 'درصدی' : 'ریالی' },
                            { title: 'محل', render: (_, row) => row.AppliesTo === 'LINE' ? 'ردیفی' : 'کل سفارش' },
                            { title: 'مبنای محاسبه (ریال)', dataIndex: 'CalculationBase', render: amount },
                            { title: 'مقدار تعریف‌شده', render: (_, row) => row.DefinedValue == null ? '—' : row.Kind === 'PERCENT'
                                ? decimal.format(Number(row.DefinedValue)) + '٪' : amount(row.DefinedValue.split('.')[0]) + ' ریال' },
                            { title: 'تخفیف (ریال)', dataIndex: 'DiscountRial', render: amount }, { title: 'بخشنامه', render: (_, row) => showConditions ? <Button type="link" onClick={() => setCondition({ kind: 'discount', document: row.DocumentID, rule: row.RuleID })}>{row.DocumentID}</Button> : row.DocumentID },
                            { title: 'مدل و نسخه', render: (_, row) => row.ModelTitle ? row.ModelTitle + ' · ' + row.VersionNumber : row.ModelVersionID },
                            { title: 'قانون', dataIndex: 'RuleID' }, { title: 'پله', dataIndex: 'TierID' }, { title: 'اولویت', dataIndex: 'Priority' },
                            { title: 'عملیات', render: (_, row) => <Button size="small" onClick={() => setOpenDiscount(openDiscount === row.RuleID ? undefined : row.RuleID)}>
                                {openDiscount === row.RuleID ? 'بستن جزئیات' : 'جزئیات'}
                            </Button> },
                        ]} expandable={{ expandedRowRender: discountDetails, expandedRowKeys: openDiscount === undefined ? [] : [openDiscount], showExpandColumn: false }} />
                        <Table dataSource={allocations.filter((row) => row.AllocatedRial != null)} rowKey={(row) => row.RuleID + '-' + row.LineID}
                            title={() => 'توزیع تخفیف بین ردیف‌ها'} size="small" pagination={false} columns={[
                                { title: 'قانون', dataIndex: 'RuleID' }, { title: 'ردیف', dataIndex: 'LineID' },
                                { title: 'مبلغ مبنای ردیف (ریال)', dataIndex: 'LineBasis', render: amount },
                                { title: 'سهم تخفیف (ریال)', dataIndex: 'AllocatedRial', render: amount },
                            ]} />
                    </Space> },
                { key: 'trace', label: 'جزئیات محاسبات', children: <Space direction="vertical" style={{ width: '100%' }}><Table dataSource={lines} rowKey="LineID" size="small"
                    pagination={false} scroll={{ x: 700 }} columns={[
                        { title: 'ردیف', dataIndex: 'LineID' }, { title: 'کالا', dataIndex: 'ProductName' },
                        { title: 'نتیجه قیمت‌گذاری', render: (_, row) => row.UnitPrice == null ? <Tag color="orange">قیمت معتبر موجود نیست</Tag>
                            : ruleLabel[row.Price?.PriceReason!] || 'قیمت معتبر' },
                        { title: 'بخشنامه قیمت', render: (_, row) => showConditions && row.Price?.SaleDocumentID && row.Price?.SaleItemID
                            ? <Button type="link" onClick={() => setCondition({ kind: 'price', document: row.Price.SaleDocumentID!, rule: row.Price.SaleItemID! })}>{row.Price.SaleDocumentID}</Button> : row.Price?.SaleDocumentID ?? '—' },
                        { title: 'قلم قیمت', render: (_, row) => row.Price?.SaleItemID ?? '—' },
                        { title: 'مجموع تعداد کالا برای قیمت‌گذاری', render: (_, row) => amount(row.Price?.BaseQuantity) },
                    ]} />
                    {showConditions && (awards.length > 0 || discounts.length > 0) && <Space wrap>
                        {awards.map((row) => <Button key={'gift-' + giftKey(row)} onClick={() => setCondition({ kind: 'gift', document: row.DocumentID, rule: row.RuleID })}>
                            شرایط جایزه · بخشنامه {row.DocumentID} · قانون {row.RuleID}
                        </Button>)}
                        {discounts.map((row) => <Button key={'discount-' + row.RuleID} onClick={() => setCondition({ kind: 'discount', document: row.DocumentID, rule: row.RuleID })}>
                            شرایط تخفیف · بخشنامه {row.DocumentID} · قانون {row.RuleID}
                        </Button>)}
                    </Space>}
                    </Space> },
            ]} />
        </Card>
        <Card title="خلاصه سفارش">
            {summary && <Space wrap>
                <Tag>ناخالص {amount(summary.GrossRial)} ریال</Tag>
                <Tag>تخفیف ردیف‌ها {amount(summary.LineDiscountRial)} ریال</Tag>
                <Tag>تخفیف سفارش {amount(summary.OrderDiscountRial)} ریال</Tag>
                <Tag>کل تخفیفات {amount(summary.TotalDiscountRial)} ریال</Tag>
                <Tag color="green">قابل پرداخت {amount(summary.PayableRial)} ریال</Tag>
            </Space>}
            <Table title={() => 'مجموع جوایز'} dataSource={giftTotals} rowKey={(row) => row.GiftProductID + '-' + row.GiftUnitID}
                size="small" pagination={false} columns={[
                    { title: 'کالا', dataIndex: 'GiftProductName' }, { title: 'واحد', dataIndex: 'GiftUnit' },
                    { title: 'تعداد جایزه', dataIndex: 'GiftQuantity', render: amount },
                ]} />
        </Card>
    </>;
}


function ConditionModal({ kind, document, rule, close }: { kind: ConditionKind; document: number; rule: number; close: () => void }) {
    const [data, setData] = useState<ConditionData>();
    const [error, setError] = useState('');
    useEffect(() => {
        const controller = new AbortController();
        api.get<ConditionData>('/conditions/' + kind + '/' + document + '/' + rule, { signal: controller.signal })
            .then(({ data }) => { if (!controller.signal.aborted) setData(data); })
            .catch((failure) => { if (!controller.signal.aborted) setError(statusText(failure)); });
        return () => controller.abort();
    }, [kind, document, rule]);

    const fields: [string, string | number | undefined][] = [];
    if (data) {
        const row = data.rule;
        const typeIds = [...row.Types.map((item) => item.PartyTypeID), ...row.CustomerTypes.map((item) => item.PartyTypeID).filter((id) => id > 0)];
        const activityIds = [...row.Activities.map((item) => item.ActivityID), ...row.CustomerTypes.map((item) => item.PartyTypeID).filter((id) => id < 0).map((id) => -id)];
        const date = (value?: string) => value ? gregorianToJalaliDisplay(value.slice(0, 10)) : '—';
        fields.push(
            ['شرح بخشنامه', data.document.Description],
            ['شروع اعتبار', date(data.document.StartsOn ?? data.document.EffectiveFrom)],
            ['پایان اعتبار', date(data.document.EndsOn ?? data.document.EffectiveTo)],
            [kind === 'price' ? 'شناسه قلم قیمت' : 'شماره قانون', rule],
            ['نوع مشتری', typeIds.map((id) => data.types.find((item) => Number(item.PartyTypeID) === Number(id))?.DisplayName ?? id).join('، ') || 'همه'],
            ['فعالیت مشتری', activityIds.map((id) => data.activities.find((item) => Number(item.ActivityID) === Number(id))?.DisplayName ?? id).join('، ') || 'همه'],
        );
        if (kind === 'price') {
            fields.push(['نوع شرط', row.RuleType ? ruleLabel[row.RuleType] : 'قیمت پایه'], ['قیمت واحد پایه (ریال)', amount(row.Amount)]);
        } else {
            const brand = data.brands.find((item) => Number(item.BrandID) === Number(row.BrandID));
            fields.push(
                ['برند', row.RuleBrands.map((item) => item.Name).join('، ') || brand?.Name || (row.BrandID ? String(row.BrandID) : 'همه')],
                ['تأمین‌کننده', row.RuleSuppliers?.map((item) => item.Name).join('، ') || 'همه'],
                ['گروه کالا', row.RuleCategories.map((item) => item.DisplayName).join('، ') || row.CategoryName || 'همه'],
                ['کالاهای مشخص‌شده', row.Products.map((item) => item.Name).join('، ') || 'طبق سایر شرایط قانون'],
                ['نحوه پرداخت', row.PaymentMethod === 'CASH' ? 'نقدی' : row.PaymentMethod === 'NON_CASH' ? 'غیرنقدی' : 'همه روش‌ها'],
                ['اولویت', row.Priority],
            );
            if (kind === 'gift') fields.push(['نوع قانون', row.Scope === 'SINGLE' ? 'تک‌کالایی' : 'سبد کالا'],
                ['واحد خرید', row.PurchaseUnit], ['کالای جایزه', row.GiftProductName], ['بسته‌بندی جایزه', row.GiftUnit]);
            else fields.push(['محل اعمال', row.AppliesTo === 'LINE' ? 'ردیفی' : 'کل سفارش']);
        }
        if (row.MinQuantity != null) fields.push(['شرط تعداد', (row.QuantityOperator === 'GT' ? 'بیشتر از ' : 'حداقل ') + amount(row.MinQuantity)]);
        if (row.MinAmount != null) fields.push(['حداقل مبلغ (ریال)', amount(row.MinAmount)]);
        if (data.model) {
            const model = data.model;
            const methods: Record<string, string> = { FIXED: 'ثابت', PER_UNIT: 'به‌ازای واحد', TIERED: 'پلکانی', MULTIPLE: 'ضریبی' };
            fields.push(['مدل و نسخه', model.Title + ' · ' + model.VersionNumber], ['روش محاسبه', methods[model.Method]]);
            fields.push(['پله‌ها و نسبت‌ها', model.Tiers.map((tier) => kind === 'gift'
                ? giftPurchaseQuantityLabel(tier.MinQuantity, tier.MaxQuantity, model.Method) + ' خرید ← ' + amount(tier.GiftQuantity) + ' جایزه'
                : amount(tier.Threshold) + (model.Basis === 'AMOUNT' ? ' ریال' : ' عدد') + ' ← ' +
                    (model.Kind === 'PERCENT' ? decimal.format(Number(tier.DiscountValue)) + '٪' : amount(String(tier.DiscountValue).split('.')[0]) + ' ریال')).join('، ')]);
        }
    }

    return <Modal open centered width={590} title={'شرایط بخشنامه ' + document} onCancel={close} footer={<Button onClick={close}>بستن</Button>}>
        {error ? <Alert type="error" showIcon message={error} /> : data
            ? <Descriptions bordered size="small" column={1} items={fields.map(([label, value]) => ({ key: label, label, children: value ?? '—' }))} />
            : <p>در حال دریافت شرایط…</p>}
    </Modal>;
}
