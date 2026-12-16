import { Alert, Button, Card, Checkbox, Input, Modal, Select, Space, Spin, Tag, Typography } from 'antd';
import { useEffect, useState } from 'react';
import { crmApi, type CrmApiResult } from '../../../Components/Crm/crmApi';
import { toBool } from '../../../Utils/bool';

type Account = { UserID: number | null; UserName: string | null; AccountActive: boolean; IsLocked: boolean };
type Settings = { CommercialRole: string | null; IsActive: boolean; AllBrands: boolean; AccessVersion: string | null; ActiveElsewhere: boolean };
type Role = { ContactRoleID: number; DisplayName: string; Selected: boolean };
type Brand = { PartyBrandID: number; BrandName: string; Selected: boolean };
type Props = {
    relationId: number;
    customerRule?: object;
    hasCustomerRules: boolean;
    onScopeChange: (scope: { sales: boolean; existing: boolean; legacy: boolean }) => void;
    onSaved: () => void;
};

export default function CommercialOperatorAccess({ relationId, customerRule, hasCustomerRules, onScopeChange, onSaved }: Props) {
    const base = '/crm/relations/' + relationId;
    const [account, setAccount] = useState<Account>();
    const [settings, setSettings] = useState<Settings>();
    const [roles, setRoles] = useState<Role[]>([]);
    const [brands, setBrands] = useState<Brand[]>([]);
    const [roleIds, setRoleIds] = useState<number[]>([]);
    const [partyBrandIds, setPartyBrandIds] = useState<number[]>([]);
    const [active, setActive] = useState(false);
    const [allBrands, setAllBrands] = useState(true);
    const [username, setUsername] = useState('');
    const [password, setPassword] = useState('');
    const [temporaryPassword, setTemporaryPassword] = useState('');
    const [legacy, setLegacy] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [notice, setNotice] = useState('');
    const [resetOpen, setResetOpen] = useState(false);
    const customer = settings?.CommercialRole === 'CUSTOMER';
    const sales = settings?.CommercialRole === 'SUPPLIER' || (
        settings?.CommercialRole === 'SALES_AGENT' &&
        roles.some(role => roleIds.includes(Number(role.ContactRoleID)) && role.DisplayName !== 'مسئول خرید')
    );

    function apply(response: CrmApiResult) {
        if (!response.ok || !response.success) throw new Error(response.message);
        const config: Settings = response.settings;
        const roleRows: Role[] = response.roles;
        const brandRows: Brand[] = response.brands;
        setAccount(response.account);
        setSettings(config);
        setActive(toBool(config.IsActive));
        setAllBrands(toBool(config.AllBrands));
        setRoles(roleRows);
        setBrands(brandRows);
        setRoleIds(roleRows.filter(row => toBool(row.Selected)).map(row => Number(row.ContactRoleID)));
        setPartyBrandIds(brandRows.filter(row => toBool(row.Selected)).map(row => Number(row.PartyBrandID)));
    }

    useEffect(() => {
        const request = new AbortController();
        async function load() {
            const response = await crmApi(base + '/commercial-account', 'GET', undefined, request.signal);
            if (response.status === 403) {
                const previous = await crmApi(base + '/commercial-access', 'GET', undefined, request.signal);
                if (!request.signal.aborted) {
                    apply(previous);
                    setLegacy(true);
                }
            } else if (!request.signal.aborted) {
                apply(response);
            }
        }
        void load().catch(failure => {
            if (!request.signal.aborted) setError(failure instanceof Error ? failure.message : 'خواندن تنظیمات ممکن نشد.');
        });
        return () => request.abort();
    }, [base]);

    useEffect(() => {
        onScopeChange({ sales, existing: Boolean(account?.UserID), legacy });
    }, [sales, account?.UserID, legacy, onScopeChange]);

    async function save() {
        if (!settings || busy) return;
        setBusy(true);
        setError('');
        setNotice('');
        const access = { active, allBrands, roleIds, partyBrandIds: allBrands ? [] : partyBrandIds, version: settings.AccessVersion };
        try {
            const response = legacy
                ? await crmApi(base + '/commercial-access', 'POST', access)
                : await crmApi(base + '/commercial-account', 'POST', {
                    ...access, userId: account?.UserID ?? null,
                    ...(!account?.UserID ? { username: username.trim(), password } : {}),
                    ...(active && sales && customerRule ? { customerRule } : {}),
                });
            if (!response.ok || !response.success) throw new Error(response.message);
            if (legacy) setSettings({ ...settings, IsActive: active, AccessVersion: response.version });
            else apply(response);
            setPassword('');
            setNotice('تنظیمات سفارش‌گیری ذخیره شد.');
            onSaved();
        } catch (failure) {
            setError(failure instanceof Error ? failure.message : 'ذخیره تنظیمات ممکن نشد.');
        } finally {
            setBusy(false);
        }
    }

    async function reset() {
        if (!account?.UserID) return;
        setBusy(true);
        setError('');
        try {
            const response = await crmApi(base + '/commercial-account/reset-password', 'POST', { userId: account.UserID });
            if (!response.ok || !response.success) throw new Error(response.message);
            setTemporaryPassword(response.temporaryPassword);
            setResetOpen(false);
        } catch (failure) {
            setError(failure instanceof Error ? failure.message : 'بازنشانی رمز ممکن نشد.');
        } finally {
            setBusy(false);
        }
    }

    const noAccountCredentials = !legacy && !account?.UserID && (!username.trim() || password.length < 8);
    const missingAccess = active && (!settings?.CommercialRole || toBool(settings.ActiveElsewhere)
        || (!customer && (!roleIds.length || (!allBrands && !partyBrandIds.length)))
        || (!legacy && sales && !hasCustomerRules && !customerRule));

    return <Card size="small" title="حساب و دسترسی سفارش‌گیری" style={{ marginBottom: 12 }}>
        <Space orientation="vertical" style={{ width: '100%' }}>
            {error && <Alert type="error" showIcon message={error} />}
            {notice && <Alert type="success" showIcon message={notice} />}
            {!settings && !error && <Spin size="small" />}
            {settings && <>
                {!settings.CommercialRole && <Alert type="info" message="ابتدا نقش تجاری این طرف‌حساب را تعیین کنید." />}
                {toBool(settings.ActiveElsewhere) && <Alert type="warning" message="این فرد در طرف‌حساب دیگری دسترسی سفارش‌گیری فعال دارد." />}
                {!legacy && <Space wrap>
                    <label>نام کاربری
                        <Input autoComplete="off" disabled={busy || Boolean(account?.UserID)} value={account?.UserName ?? username}
                            onChange={event => setUsername(event.target.value)} />
                    </label>
                    {!account?.UserID && <label>رمز عبور
                        <Input.Password autoComplete="new-password" disabled={busy} value={password}
                            onChange={event => setPassword(event.target.value)} />
                    </label>}
                    {!!account?.UserID && <Tag color={toBool(account.AccountActive) && !toBool(account.IsLocked) ? 'green' : 'default'}>
                        {toBool(account.IsLocked) ? 'حساب قفل است' : toBool(account.AccountActive) ? 'حساب فعال' : 'حساب غیرفعال'}
                    </Tag>}
                </Space>}
                <Checkbox checked={active} disabled={busy || (!active && (!settings.CommercialRole || toBool(settings.ActiveElsewhere)))}
                    onChange={event => setActive(event.target.checked)}>دسترسی سفارش‌گیری فعال است</Checkbox>
                {active && customer && <Tag color="blue">مسئول خرید</Tag>}
                {active && !customer && <>
                    <Select aria-label="نقش‌های عملیاتی" placeholder="نقش‌های عملیاتی" mode="multiple"
                        options={roles.filter(role => legacy || role.DisplayName !== 'مدیر فروش' || toBool(role.Selected))
                            .map(role => ({ value: Number(role.ContactRoleID), label: role.DisplayName }))}
                        value={roleIds} showSearch={{ optionFilterProp: 'label' }} disabled={busy} onChange={setRoleIds} />
                    <Checkbox checked={allBrands} disabled={busy}
                        onChange={event => setAllBrands(event.target.checked)}>تمام برندهای مجاز طرف‌حساب</Checkbox>
                    {!allBrands && <Select aria-label="برندهای مجاز فرد" placeholder="برندهای منتخب" mode="multiple"
                        options={brands.map(brand => ({ value: Number(brand.PartyBrandID), label: brand.BrandName }))}
                        value={partyBrandIds} showSearch={{ optionFilterProp: 'label' }} disabled={busy} onChange={setPartyBrandIds} />}
                </>}
                <Space wrap>
                    <Button type="primary" loading={busy} onClick={() => void save()} disabled={noAccountCredentials || missingAccess || !settings.CommercialRole}>
                        {!legacy && !account?.UserID ? 'ایجاد حساب سفارش‌گیری' : 'ذخیره تنظیمات سفارش‌گیری'}
                    </Button>
                    {!legacy && !!account?.UserID && <Button disabled={busy} onClick={() => setResetOpen(true)}>بازنشانی رمز عبور</Button>}
                </Space>
            </>}
        </Space>
        <Modal open={resetOpen} title="بازنشانی رمز عبور" confirmLoading={busy} okText="ایجاد رمز موقت" cancelText="انصراف"
            onOk={() => void reset()} onCancel={() => setResetOpen(false)}>
            نشست‌های قبلی این حساب پایان می‌یابند و کاربر در ورود بعدی باید رمز موقت را تغییر دهد.
        </Modal>
        <Modal open={Boolean(temporaryPassword)} title="رمز موقت حساب" footer={null} onCancel={() => setTemporaryPassword('')}>
            <Typography.Paragraph copyable>{temporaryPassword}</Typography.Paragraph>
        </Modal>
    </Card>;
}
