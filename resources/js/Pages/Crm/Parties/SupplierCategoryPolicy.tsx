import { Alert, Button, Card, Space, Spin } from 'antd';
import { useEffect, useState } from 'react';
import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import { crmApi } from '../../../Components/Crm/crmApi';
import CommercialCategorySelector, { sameCategoryIds, type CommercialCategory } from './CommercialCategorySelector';

type Policy = { categories: number[]; version: string | null };
type Preview = { conflictCount: number; conflicts: { ProductID: number; ProductCode: string }[] };

export default function SupplierCategoryPolicy({ partyId, canManage }: { partyId: number; canManage: boolean }) {
    const url = `/crm/parties/${partyId}/supplier-category-policy`;
    const [policy, setPolicy] = useState<Policy>();
    const [options, setOptions] = useState<CommercialCategory[]>([]);
    const [selected, setSelected] = useState<number[]>([]);
    const [preview, setPreview] = useState<Preview>();
    const [loading, setLoading] = useState(true);
    const [busy, setBusy] = useState(false);
    const [feedback, setFeedback] = useState<{ type: 'error' | 'success'; message: string }>();
    const dirty = policy && !sameCategoryIds(policy.categories, selected);

    async function read(signal?: AbortSignal) {
        setLoading(true);
        setFeedback(undefined);
        setPreview(undefined);
        try {
            const [settings, categories] = await Promise.all([
                crmApi(url, 'GET', undefined, signal),
                crmApi('/crm/product-categories-list', 'GET', undefined, signal),
            ]);
            if (signal?.aborted) return;
            if (!settings.ok || !settings.success || !categories.ok || !categories.success) {
                throw new Error(settings.message || categories.message);
            }
            setPolicy({ categories: settings.categories, version: settings.version });
            setSelected(settings.categories);
            setOptions(categories.items);
        } catch (error) {
            if (!signal?.aborted) setFeedback({ type: 'error', message: error instanceof Error ? error.message : 'خواندن تنظیمات ممکن نشد.' });
        } finally {
            if (!signal?.aborted) setLoading(false);
        }
    }

    useEffect(() => {
        const controller = new AbortController();
        void read(controller.signal);
        return () => controller.abort();
    }, [url]);

    function choose(ids: number[]) {
        setSelected(ids);
        setPreview(undefined);
        setFeedback(undefined);
    }

    async function checkOrSave() {
        if (!policy || !dirty || busy) return;
        setBusy(true);
        setFeedback(undefined);
        try {
            if (!preview) {
                const result = await crmApi(`${url}/preview`, 'POST', { categories: selected });
                if (!result.ok || !result.success) throw new Error(result.message);
                if (result.version !== policy.version) throw new Error('تنظیمات تغییر کرده است. ابتدا اطلاعات را تازه‌سازی کنید.');
                setPreview({ conflicts: result.conflicts, conflictCount: result.conflictCount });
                return;
            }
            const result = await crmApi(url, 'POST', { categories: selected, version: policy.version });
            if (!result.ok || !result.success) {
                setPreview(result.conflictCount ? { conflicts: result.conflicts, conflictCount: result.conflictCount } : undefined);
                throw new Error(result.message);
            }
            setPolicy({ categories: selected, version: result.version });
            setPreview(undefined);
            setFeedback({ type: 'success', message: result.message });
        } catch (error) {
            setFeedback({ type: 'error', message: error instanceof Error ? error.message : 'ذخیره تنظیمات ممکن نشد.' });
        } finally {
            setBusy(false);
        }
    }

    return <Card size="small" title="دسته‌بندی کالاها">
        <Space orientation="vertical" style={{ width: '100%' }}>
            <PartyTabActions>
                {canManage && policy && <>
                    <Button type="primary" disabled={!dirty || loading || Boolean(preview?.conflictCount)} loading={busy}
                        onClick={() => void checkOrSave()}>{preview ? 'ذخیره نهایی' : 'بررسی پیش از ذخیره'}</Button>
                    <Button disabled={!selected.length || busy || loading} onClick={() => choose([])}>پاک کردن محدودیت‌ها</Button>
                    <Button disabled={!dirty || busy || loading} onClick={() => choose(policy.categories)}>انصراف از تغییرات</Button>
                </>}
                <Button disabled={busy || loading || Boolean(dirty)} onClick={() => void read()}>تازه‌سازی</Button>
            </PartyTabActions>
            {feedback && <Alert showIcon type={feedback.type} message={feedback.message} />}
            {preview && <Alert showIcon type={preview.conflictCount ? 'warning' : 'info'}
                message={preview.conflictCount
                    ? `${preview.conflictCount.toLocaleString('fa-IR')} کالای فعال با محدودیت پیشنهادی ناسازگار است.`
                    : 'تعارضی با دسته‌بندی کالاهای فعال یافت نشد. برای اعمال تنظیمات، ذخیره نهایی را بزنید.'}
                description={preview.conflicts.length > 0 && <ul style={{ maxHeight: 180, overflowY: 'auto', marginBlock: 4 }}>
                    {preview.conflicts.map(row => <li key={row.ProductID}><bdi>{row.ProductCode}</bdi></li>)}
                </ul>} />}
            {loading ? <Spin /> : policy && <CommercialCategorySelector key={policy.version ?? 'initial'}
                value={selected} categories={options} disabled={!canManage || busy} onChange={choose} />}
        </Space>
    </Card>;
}
