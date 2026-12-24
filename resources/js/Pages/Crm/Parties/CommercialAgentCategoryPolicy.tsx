import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import { Alert, Button, Card, Space, Spin } from 'antd';
import { useEffect, useState } from 'react';
import { crmApi } from '../../../Components/Crm/crmApi';
import CommercialCategorySelector, { sameCategoryIds, type CommercialCategory } from './CommercialCategorySelector';

type Policy = { categories: number[]; version: string | null };

export default function CommercialAgentCategoryPolicy({ partyId, canManage }: { partyId: number; canManage: boolean }) {
    const url = `/crm/parties/${partyId}/agent-category-policy`;
    const [policy, setPolicy] = useState<Policy>();
    const [categories, setCategories] = useState<CommercialCategory[]>([]);
    const [selected, setSelected] = useState<number[]>([]);
    const [busy, setBusy] = useState(false);
    const [loading, setLoading] = useState(true);
    const [feedback, setFeedback] = useState<{ type: 'error' | 'success'; message: string }>();

    async function read(signal?: AbortSignal) {
        setLoading(true);
        try {
            const [settings, options] = await Promise.all([crmApi(url, 'GET', undefined, signal), crmApi('/crm/product-categories-list', 'GET', undefined, signal)]);
            if (signal?.aborted) return;
            if (!settings.ok || !settings.success || !options.ok || !options.success) throw new Error(settings.message || options.message);
            setPolicy({ categories: settings.categories, version: settings.version });
            setSelected(settings.categories);
            setCategories(options.items);
            return true;
        } catch (error) {
            if (!signal?.aborted) setFeedback({ type: 'error', message: error instanceof Error ? error.message : 'خواندن تنظیمات ممکن نشد.' });
            return false;
        } finally { if (!signal?.aborted) setLoading(false); }
    }

    useEffect(() => {
        const controller = new AbortController();
        void read(controller.signal);
        return () => controller.abort();
    }, [url]);

    async function save() {
        if (!policy || busy) return;
        setBusy(true);
        setFeedback(undefined);
        try {
            const response = await crmApi(url, 'POST', { categories: selected, version: policy.version });
            if (!response.ok || !response.success) throw new Error(response.message);
            if (await read()) setFeedback({ type: 'success', message: response.message || 'تنظیمات ذخیره شد.' });
        } catch (error) { setFeedback({ type: 'error', message: error instanceof Error ? error.message : 'ذخیره تنظیمات ممکن نشد.' }); }
        finally { setBusy(false); }
    }

    return <Card size="small" title="گروه‌های کالایی مجاز نماینده">
        <Space orientation="vertical" style={{ width: '100%' }}>
            <PartyTabActions>
                {!loading && policy && canManage && <Button type="primary" disabled={sameCategoryIds(policy.categories, selected)} loading={busy} onClick={() => void save()}>ذخیره گروه‌های نماینده</Button>}
                <Button disabled={busy || loading} onClick={() => { setFeedback(undefined); void read(); }}>تازه‌سازی گروه‌ها</Button>
            </PartyTabActions>
            {feedback && <Alert showIcon type={feedback.type} message={feedback.message} />}
            {loading ? <Spin /> : policy && <CommercialCategorySelector value={selected} categories={categories} disabled={!canManage || busy} onChange={setSelected} />}
        </Space>
    </Card>;
}
