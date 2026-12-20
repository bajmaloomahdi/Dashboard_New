import { Alert, Button, Card, Modal, Radio, Select, Space, Tag } from 'antd';
import Table from '../../../Components/GridTable';
import { useEffect, useState } from 'react';
import { crmApi, type CrmApiResult } from '../../../Components/Crm/crmApi';
import { toBool } from '../../../Utils/bool';
import CommercialOperatorAccess, { type CommercialAccountPermissions } from './CommercialOperatorAccess';

const modes = {
    OWN: 'روش قبلی · غیرفعال',
    SELECTED: 'طرف‌حساب‌های انتخابی',
    CLASSIFIED: 'بر اساس نوع و فعالیت',
    ALL: 'همه مشتریان در محدوده فروش',
};
type Mode = keyof typeof modes;
type Customer = { PartyID: number; DisplayName: string };
type CriterionKind = 'CUSTOMER' | 'TYPE' | 'ACTIVITY';
type SavedCriterion = { DisplayName: string; IsActive: boolean | number };
type Criterion = SavedCriterion & { kind: CriterionKind; id: number };
type Rule = { RuleID: number; BrandID: number | null; BrandName: string; AccessMode: Mode; IsActive: boolean | number; RequiresSeller?: boolean | number; Types: (SavedCriterion & { PartyTypeID: number })[]; Activities: (SavedCriterion & { ActivityID: number })[]; Customers: (Customer & SavedCriterion)[] };
type Master = { rules: Rule[]; brands: { BrandID: number; Name: string }[];
    types: { PartyTypeID: number; DisplayName: string }[]; activities: { ActivityID: number; DisplayName: string }[] };
const empty: Master = { rules: [], brands: [], types: [], activities: [] };
const newRule = () => ({ brands: [] as number[], mode: 'SELECTED' as Mode,
    types: [] as number[], activities: [] as number[], active: true });

export default function OrderCustomerAccess({ partyId, personId, relationId, name, permissions, onClose }: {
    partyId: number; personId: number; relationId: number; name: string; permissions: CommercialAccountPermissions; onClose: () => void;
}) {
    const path = '/crm/parties/' + partyId + '/people/' + personId + '/order-customers';
    const readPath = path + (permissions.view ? '' : '?operation=1');
    const [data, setData] = useState(empty);
    const [draft, setDraft] = useState(newRule);
    const [customers, setCustomers] = useState<Customer[]>([]);
    const [candidates, setCandidates] = useState<Customer[]>([]);
    const [search, setSearch] = useState('');
    const [ready, setReady] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [scope, setScope] = useState({ sales: false, existing: false, canConfigureRules: false, loaded: false });
    const canReadRules = permissions.view || permissions.edit || (permissions.create && permissions.toggle && scope.loaded && !scope.existing);
    const [modal, holder] = Modal.useModal();

    function apply(result: CrmApiResult) {
        if (!result.ok) throw new Error(result.message);
        setData(result as unknown as Master);
        setReady(true);
    }

    useEffect(() => {
        if (!canReadRules) return;
        const abort = new AbortController();
        crmApi(readPath, 'GET', undefined, abort.signal).then((result) => {
            if (!abort.signal.aborted) apply(result);
        }).catch((failure) => {
            if (!abort.signal.aborted) setError(failure.message);
        });
        return () => abort.abort();
    }, [readPath, canReadRules]);

    useEffect(() => {
        setCandidates([]);
        if (!scope.sales || !scope.canConfigureRules || draft.mode !== 'SELECTED') return;
        const abort = new AbortController();
        const timer = setTimeout(() => {
            const params = new URLSearchParams({ search, ...(permissions.view ? {} : { operation: '1' }) });
            crmApi(path + '/candidates?' + params, 'GET', undefined, abort.signal).then((result) => {
                if (abort.signal.aborted) return;
                if (!result.ok) throw new Error(result.message);
                setCandidates(result.items);
            }).catch((failure) => { if (!abort.signal.aborted) setError(failure.message); });
        }, 200);
        return () => { clearTimeout(timer); abort.abort(); };
    }, [draft.mode, path, search, scope.sales, scope.canConfigureRules, permissions.view]);

    async function change(endpoint: string, payload: { action: 'SAVE' | 'TOGGLE' | 'DELETE' | 'SETITEM' | 'REMOVE' | 'ASSIGN'; [key: string]: unknown }, reset = false) {
        setBusy(true);
        setError('');
        try {
            const result = await crmApi(path + endpoint, 'POST', payload);
            if (!result.ok) throw new Error(result.message);
            const refreshed = await crmApi(readPath);
            apply(refreshed);
            if (reset) {
                setDraft({ ...newRule(), brands: draft.brands, mode: draft.mode });
                setCustomers([]);
                setSearch('');
            }
        } catch (failure) {
            setError(failure instanceof Error ? failure.message : 'عملیات انجام نشد.');
        } finally { setBusy(false); }
    }

    const status = (value: boolean | number) => toBool(value) ? <Tag color="green">فعال</Tag> : <Tag>غیرفعال</Tag>;
    const typeOptions = data.types.map((item) => ({ value: Number(item.PartyTypeID), label: item.DisplayName }));
    const activityOptions = data.activities.map((item) => ({ value: Number(item.ActivityID), label: item.DisplayName }));
    const rows = data.rules.flatMap((rule) => {
        const criteria: Criterion[] = [
            ...rule.Customers.map((item): Criterion => ({ ...item, kind: 'CUSTOMER', id: item.PartyID })),
            ...rule.Types.map((item): Criterion => ({ ...item, kind: 'TYPE', id: item.PartyTypeID })),
            ...rule.Activities.map((item): Criterion => ({ ...item, kind: 'ACTIVITY', id: item.ActivityID })),
        ];
        const ruleRow: { rule: Rule; criterion?: Criterion; key: string } = { rule, key: String(rule.RuleID) };
        return [ruleRow, ...criteria.map((criterion) => ({
            rule, criterion, key: rule.RuleID + '-' + criterion.kind + '-' + criterion.id,
        }))];
    });
    const customerOptions = [...customers, ...candidates.filter((row) => !customers.some((selected) => Number(selected.PartyID) === Number(row.PartyID)))];
    const ruleReady = (draft.mode === 'SELECTED' && customers.length > 0) ||
        (draft.mode === 'CLASSIFIED' && (draft.types.length > 0 || draft.activities.length > 0)) || draft.mode === 'ALL';
    const customerRule = ruleReady && scope.canConfigureRules ? {
        ...draft, customers: draft.mode === 'SELECTED' ? customers.map(row => Number(row.PartyID)) : [],
    } : undefined;

    function refreshAfterSaving() {
        setDraft(newRule());
        setCustomers([]);
        setSearch('');
        if (permissions.view || permissions.edit) void crmApi(readPath).then(apply).catch(failure => setError(failure.message));
    }

    return <Modal open title="مدیریت حساب سفارش‌گیری" width={820} footer={null} onCancel={() => { if (!busy) onClose(); }} mask={{ closable: false }}>
        {holder}
        <Card size="small" style={{ marginBottom: 12 }}>شخص مرتبط · <strong>{name}</strong></Card>
        <CommercialOperatorAccess relationId={relationId} permissions={permissions} customerRule={customerRule}
            hasCustomerRules={data.rules.some(rule => toBool(rule.IsActive) && !toBool(rule.RequiresSeller) && rule.AccessMode !== 'OWN')}
            onScopeChange={setScope} onSaved={refreshAfterSaving} />
        {error && <Alert type="error" showIcon message={error} />}
        {scope.sales && canReadRules && <Card size="small" title="مشتریان مجاز" style={{ marginBottom: 12 }}>
            <Space direction="vertical" style={{ width: '100%' }} size="middle">
                {scope.canConfigureRules && <>
                <label>برند (اختیاری)
                    <Select<number[]> aria-label="برند قانون" value={draft.brands} disabled={busy || !ready} allowClear mode="multiple" maxCount={100}
                        placeholder="همه برندهای تجاری این طرف‌حساب" showSearch={{ optionFilterProp: 'label' }} style={{ width: '100%' }}
                        options={data.brands.map((item) => ({ value: Number(item.BrandID), label: item.Name }))}
                        onChange={brands => setDraft({ ...draft, brands })} />
                </label>
                <Radio.Group aria-label="روش دسترسی" value={draft.mode} disabled={busy || !ready}
                    onChange={(event) => { setCustomers([]); setSearch(''); setDraft({ ...newRule(), brands: draft.brands, mode: event.target.value }); }}>
                    <Space direction="vertical">{Object.entries(modes).filter(([value]) => value !== 'OWN').map(([value, label]) => <Radio key={value} value={value}>{label}</Radio>)}</Space>
                </Radio.Group>
                {draft.mode === 'SELECTED' && <label style={{ display: 'block', width: '100%' }}>طرف‌حساب‌ها
                    <Select<{ value: number; label: string }[]> aria-label="جست‌وجو و انتخاب طرف‌حساب‌ها"
                    placeholder="نام طرف‌حساب را تایپ کنید و از فهرست انتخاب کنید"
                    style={{ width: '100%' }}
                    mode="multiple" labelInValue allowClear maxCount={500} disabled={busy || !ready}
                    showSearch={{ onSearch: setSearch, filterOption: false }}
                    notFoundContent="طرف‌حسابی پیدا نشد"
                    value={customers.map((row) => ({ value: Number(row.PartyID), label: row.DisplayName }))}
                    options={customerOptions.map((row) => ({ value: Number(row.PartyID), label: row.DisplayName }))}
                    onChange={(selection) => {
                        setCustomers(selection.map(({ value, label }) => ({ PartyID: Number(value), DisplayName: label })));
                        setSearch('');
                    }} />
                </label>}
                {draft.mode === 'CLASSIFIED' && <>
                    <label style={{ display: 'block', width: '100%' }}>نوع طرف‌حساب
                    <Select<number[]> aria-label="نوع طرف‌حساب" placeholder="یک یا چند نوع طرف‌حساب انتخاب کنید" mode="multiple" allowClear style={{ width: '100%' }}
                        showSearch={{ optionFilterProp: 'label' }} value={draft.types} options={typeOptions} disabled={busy}
                        onChange={(types) => setDraft({ ...draft, types })} /></label>
                    <label style={{ display: 'block', width: '100%' }}>فعالیت
                    <Select<number[]> aria-label="فعالیت" placeholder="یک یا چند فعالیت انتخاب کنید" mode="multiple" allowClear style={{ width: '100%' }}
                        showSearch={{ optionFilterProp: 'label' }} value={draft.activities} options={activityOptions} disabled={busy}
                        onChange={(activities) => setDraft({ ...draft, activities })} /></label>
                </>}
                {scope.existing && permissions.edit && <Space>
                    <Button type="primary" loading={busy} disabled={!ready || (draft.mode === 'SELECTED' && !customers.length) || (draft.mode === 'CLASSIFIED' && !draft.types.length && !draft.activities.length)}
                        onClick={() => void change('/rules', { ...draft, action: 'SAVE', customers: draft.mode === 'SELECTED' ? customers.map((row) => Number(row.PartyID)) : [] }, true)}>ذخیره قانون مشتریان</Button>
                </Space>}
                </>}
                <Table rowKey="key" size="small" scroll={{ x: 700 }} dataSource={rows} loading={!ready && !error} pagination={false} columns={[
                    { title: 'برند', render: (_, row) => row.rule.BrandName },
                    { title: 'روش دسترسی', render: (_, row) => modes[row.rule.AccessMode] },
                    { title: 'جزئیات', render: (_, { criterion }) => criterion
                        ? ({ CUSTOMER: 'طرف‌حساب', TYPE: 'نوع', ACTIVITY: 'فعالیت' }[criterion.kind] + ' · ' + criterion.DisplayName)
                        : 'کل قانون' },
                    { title: 'وضعیت', render: (_, { rule, criterion }) => toBool(rule.RequiresSeller)
                        ? <Tag color="gold">فروشنده تعیین نشده</Tag> : status(criterion?.IsActive ?? rule.IsActive) },
                    { title: 'عملیات', render: (_, { rule, criterion }) => {
                        if (!permissions.edit) return null;
                        const target = { rule: rule.RuleID, criterionKind: criterion?.kind, criterionId: criterion?.id };
                        const active = toBool(criterion?.IsActive ?? rule.IsActive);
                        if (toBool(rule.RequiresSeller)) {
                            return criterion ? null : <Button size="small" disabled={busy} onClick={() => modal.confirm({
                                centered: true,
                                title: 'تعیین همین طرف‌حساب به‌عنوان فروشنده',
                                content: 'این قانون فقط در محدودهٔ تجاری همین طرف‌حساب اعمال خواهد شد.',
                                okText: 'تأیید', cancelText: 'انصراف',
                                onOk: () => change('/rules', { action: 'ASSIGN', rule: rule.RuleID }),
                            })}>تعیین فروشنده</Button>;
                        }
                        return <Space wrap size={4}>
                            <Button size="small" disabled={busy || rule.AccessMode === 'OWN'} onClick={() => void change('/rules', {
                                ...target, action: criterion ? 'SETITEM' : 'TOGGLE', active: !active,
                            })}>{active ? 'غیرفعال‌سازی' : 'فعال‌سازی'}</Button>
                            <Button size="small" danger disabled={busy} onClick={() => modal.confirm({
                                centered: true, title: criterion ? 'حذف انتخاب' : 'حذف کل قانون دسترسی',
                                content: criterion?.DisplayName ?? rule.BrandName, okText: 'حذف', cancelText: 'انصراف',
                                onOk: () => change('/rules', { ...target, action: criterion ? 'REMOVE' : 'DELETE' }),
                            })}>حذف</Button>
                        </Space>;
                    } },
                ]} />
            </Space>
        </Card>}
        <Button disabled={busy} onClick={onClose}>بستن</Button>
    </Modal>;
}
