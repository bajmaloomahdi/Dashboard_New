import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import { useEffect, useState } from 'react';
import { Alert, Button, Card, Radio, Select, Space, Spin, TreeSelect, Typography } from 'antd';
import { crmApi } from '../../../Components/Crm/crmApi';
import { toTreeSelectData, type ProductCategoryRow } from '../../../Components/Crm/productCategoryTree';
import { toBool } from '../../../Utils/bool';
import type { BrandLink } from './CommercialBrandsPanel';

type Selection = { brands: number[]; categories: number[] };
type Configuration = Selection & { restrictBrands: boolean; restrictCategories: boolean; version: string | null };
type Brand = { BrandID: number | string; Name: string; IsActive: boolean | number | string };
const sameIds = (left: number[], right: number[]) => left.length === right.length && left.every(id => right.includes(id));

export default function CustomerProductConfiguration({ partyId, purchase, canManage, onChanged, marketLinks = [] }: {
    partyId: number; purchase: boolean; canManage: boolean; onChanged?: () => void; marketLinks?: BrandLink[];
}) {
    const url = `/crm/parties/${partyId}/${purchase ? 'purchase-policy' : 'customer-market'}`;
    const [saved, setSaved] = useState<Configuration | null>(null);
    const [draft, setDraft] = useState<Configuration | null>(null);
    const [brands, setBrands] = useState<Brand[]>([]);
    const [categories, setCategories] = useState<ProductCategoryRow[]>([]);
    const [loading, setLoading] = useState(true);
    const [saving, setSaving] = useState(false);
    const [feedback, setFeedback] = useState<{ type: 'error' | 'success'; message: string } | null>(null);

    async function read(signal?: AbortSignal) {
        const [config, brandOptions, categoryOptions] = await Promise.all([
            crmApi(url, 'GET', undefined, signal), crmApi('/crm/brands', 'GET', undefined, signal), crmApi('/crm/product-categories-list', 'GET', undefined, signal),
        ]);
        if (signal?.aborted) return;
        const failed = [config, brandOptions, categoryOptions].find(response => !response.ok || !response.success);
        if (failed) throw new Error(failed.message || 'خواندن تنظیمات ممکن نشد.');
        const value: Configuration = {
            brands: config.brands || [], categories: config.categories || [],
            restrictBrands: toBool(config.restrictBrands), restrictCategories: toBool(config.restrictCategories), version: config.version ?? null,
        };
        setSaved(value);
        setDraft(value);
        setBrands(brandOptions.items || []);
        setCategories(categoryOptions.items || []);
    }

    const marketRevision = purchase ? '' : marketLinks.map(link => `${link.PartyBrandID}:${link.CommercialVersion}`).join(',');
    useEffect(() => {
        const controller = new AbortController();
        setLoading(true);
        setSaved(null);
        setDraft(null);
        setFeedback(null);
        read(controller.signal).catch(error => {
            if (!controller.signal.aborted) setFeedback({ type: 'error', message: error.message });
        }).finally(() => { if (!controller.signal.aborted) setLoading(false); });
        return () => controller.abort();
    }, [url, marketRevision]);

    const change = (patch: Partial<Configuration>) => setDraft(value => value && ({ ...value, ...patch }));
    const refresh = async () => {
        setLoading(true);
        setFeedback(null);
        try { await read(); }
        catch (error) { setFeedback({ type: 'error', message: error instanceof Error ? error.message : 'خواندن اطلاعات ممکن نشد.' }); }
        finally { setLoading(false); }
    };

    async function save() {
        if (!draft || !saved || saving) return;
        setSaving(true);
        setFeedback(null);
        try {
            const payload = purchase ? {
                restrictBrands: draft.restrictBrands, restrictCategories: draft.restrictCategories,
                brands: draft.restrictBrands ? draft.brands : [], categories: draft.restrictCategories ? draft.categories : [], version: saved.version,
            } : { brands: draft.brands, categories: draft.categories, expectedBrands: saved.brands, expectedCategories: saved.categories };
            const response = await crmApi(url, 'POST', payload);
            if (!response.ok || !response.success) { setFeedback({ type: 'error', message: response.message }); return; }
            await read();
            onChanged?.();
            setFeedback({ type: 'success', message: response.message || 'ذخیره شد.' });
        } catch { setFeedback({ type: 'error', message: 'ارتباط با سرور برقرار نشد. تنظیمات را تازه‌سازی کنید.' }); }
        finally { setSaving(false); }
    }

    const changed = !!draft && !!saved && (!sameIds(draft.brands, saved.brands) || !sameIds(draft.categories, saved.categories)
        || draft.restrictBrands !== saved.restrictBrands || draft.restrictCategories !== saved.restrictCategories);
    const valid = !!draft && (!purchase || ((!draft.restrictBrands || draft.brands.length > 0) && (!draft.restrictCategories || draft.categories.length > 0)));
    const brandOptions = brands.filter(brand => (toBool(brand.IsActive) || draft?.brands.includes(Number(brand.BrandID)))
        && (purchase || !marketLinks.some(link => Number(link.BrandID) === Number(brand.BrandID) && !toBool(link.IsMarketAssociation))))
        .map(brand => ({ value: Number(brand.BrandID), label: toBool(brand.IsActive) ? brand.Name : `${brand.Name} (غیرفعال)`, disabled: !toBool(brand.IsActive) }));

    return <Space direction="vertical" size="middle" style={{ width: '100%' }}>
        <Typography.Title level={5}>{purchase ? 'محدودیت‌های خرید' : 'برندها و دسته‌بندی محصولات'}</Typography.Title>
        <PartyTabActions>
            {!loading && draft && canManage && <Button type="primary" loading={saving} disabled={!changed || !valid} onClick={() => void save()}>ذخیره تغییرات</Button>}
            <Button disabled={loading || saving} onClick={() => void refresh()}>تازه‌سازی</Button>
        </PartyTabActions>
        {purchase ? <Alert type="info" showIcon message="این تنظیمات برای تمام سفارش‌گیرندگان این مشتری اعمال می‌شود. در صورت فعال بودن هر دو محدودیت، هر دو شرط باید برقرار باشند." />
            : <Typography.Text type="secondary">این انتخاب‌ها برای اطلاعات تحلیلی CRM و شناخت بازار استفاده می‌شوند. جزئیات برندهای دارای ارتباط تجاری در گرید زیر قابل ثبت است.</Typography.Text>}
        {feedback && <Alert showIcon type={feedback.type} message={feedback.message} />}
        {loading ? <Spin /> : draft && <>
            <Card size="small" title="دسته‌بندی محصولات">
                {purchase && <Radio.Group style={{ marginBottom: 12 }} value={draft.restrictCategories} disabled={!canManage || saving} onChange={(event) => change({ restrictCategories: event.target.value })}>
                    <Radio value={false}>بدون محدودیت</Radio><Radio value={true}>محدود به دسته‌بندی‌های انتخاب‌شده</Radio>
                </Radio.Group>}
                {(!purchase || draft.restrictCategories) && <TreeSelect multiple allowClear showSearch treeNodeFilterProp="title" maxTagCount="responsive"
                    style={{ width: '100%' }} placeholder="انتخاب دسته‌بندی‌ها" value={draft.categories} treeData={toTreeSelectData(categories)}
                    disabled={!canManage || saving} onChange={(values: number[]) => change({ categories: values })} />}
            </Card>
            <Card size="small" title="برندها">
                {purchase && <Radio.Group style={{ marginBottom: 12 }} value={draft.restrictBrands} disabled={!canManage || saving} onChange={(event) => change({ restrictBrands: event.target.value })}>
                    <Radio value={false}>بدون محدودیت</Radio><Radio value={true}>محدود به برندهای انتخاب‌شده</Radio>
                </Radio.Group>}
                {(!purchase || draft.restrictBrands) && <Select mode="multiple" allowClear showSearch optionFilterProp="label" maxTagCount="responsive"
                    style={{ width: '100%' }} placeholder="انتخاب برندها" value={draft.brands} options={brandOptions} disabled={!canManage || saving}
                    onChange={(values: number[]) => change({ brands: values })} />}
            </Card>
            {purchase && !valid && <Typography.Text type="warning">برای هر محدودیت فعال حداقل یک گزینه انتخاب کنید.</Typography.Text>}
        </>}
    </Space>;
}
