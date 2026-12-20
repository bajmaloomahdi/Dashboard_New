import { Alert, Button, Card, Checkbox, Input, Modal, Select, Space, Spin, Tag, Typography } from 'antd';
import { useEffect, useState } from 'react';
import { crmApi, type CrmApiResult } from '../../../Components/Crm/crmApi';
import { toBool } from '../../../Utils/bool';
import CommercialCategorySelector, { categoryIds, sameCategoryIds, type CommercialCategory } from './CommercialCategorySelector';

export type CommercialAccountPermissions = { view: boolean; create: boolean; edit: boolean; toggle: boolean; reset: boolean };
export const noCommercialAccountPermissions: CommercialAccountPermissions = { view: false, create: false, edit: false, toggle: false, reset: false };

export function commercialAccountActions(permissions: CommercialAccountPermissions, existing: boolean, active: boolean) {
    const canCreate = !existing && permissions.create;
    const canToggle = permissions.toggle && (existing || canCreate);
    const canEditSettings = existing ? permissions.edit : canCreate && canToggle && active;
    return {
        canCreate,
        canToggle,
        canEditSettings,
        canSave: existing ? permissions.edit || permissions.toggle : canCreate,
        canReset: existing && permissions.reset,
        canView: permissions.view,
    };
}

type Account = { UserID: number | null; UserName: string | null; AccountActive: boolean | null; IsLocked: boolean | null };
type Settings = { CommercialRole: string | null; IsActive: boolean; AllBrands: boolean; AccessVersion: string | null; ActiveElsewhere: boolean; RelationReady: boolean;
    OperatorCategories?: string | null; AgentCategories?: string | null; CategoryOptions?: string | null };
type Role = { ContactRoleID: number; DisplayName: string; Code: string; Selected: boolean };
type Brand = { PartyBrandID: number; BrandName: string; Selected: boolean; CommercialRelationship?: 'SUPPLIER' | 'SALES_AGENT' | 'CUSTOMER' };
type Props = {
    relationId: number;
    permissions: CommercialAccountPermissions;
    customerRule?: object;
    hasCustomerRules: boolean;
    onScopeChange: (scope: { sales: boolean; existing: boolean; canConfigureRules: boolean; loaded: boolean }) => void;
    onSaved: () => void;
};

export default function CommercialOperatorAccess({ relationId, permissions, customerRule, hasCustomerRules, onScopeChange, onSaved }: Props) {
    const base = '/crm/relations/' + relationId;
    const [account, setAccount] = useState<Account>();
    const [settings, setSettings] = useState<Settings>();
    const [roles, setRoles] = useState<Role[]>([]);
    const [brands, setBrands] = useState<Brand[]>([]);
    const [roleIds, setRoleIds] = useState<number[]>([]);
    const [partyBrandIds, setPartyBrandIds] = useState<number[]>([]);
    const [operatorCategoryIds, setOperatorCategoryIds] = useState<number[]>([]);
    const [active, setActive] = useState(false);
    const [allBrands, setAllBrands] = useState(true);
    const [username, setUsername] = useState('');
    const [password, setPassword] = useState('');
    const [temporaryPassword, setTemporaryPassword] = useState('');
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [notice, setNotice] = useState('');
    const [resetOpen, setResetOpen] = useState(false);
    const existing = Boolean(account?.UserID);
    const customer = settings?.CommercialRole === 'CUSTOMER';
    const { canCreate, canToggle, canEditSettings, canSave, canReset, canView } = commercialAccountActions(permissions, existing, active);
    const canConfigureRules = canEditSettings;
    const sales = (settings?.CommercialRole === 'SUPPLIER' || settings?.CommercialRole === 'SALES_AGENT') &&
        roles.some(role => roleIds.includes(Number(role.ContactRoleID)) && role.Code !== 'PURCHASE_OPERATOR');
    const hasCategorySettings = settings?.CategoryOptions != null;

    function apply(response: CrmApiResult, initial = false) {
        if (!response.ok || !response.success) throw new Error(response.message);
        const config: Settings = response.settings;
        const roleRows: Role[] = response.roles;
        const brandRows: Brand[] = response.brands;
        setAccount(response.account);
        setSettings(config);
        const canInitiallyActivate = initial && !response.account?.UserID && permissions.create && permissions.toggle
            && !toBool(config.ActiveElsewhere) && toBool(config.RelationReady) && !!config.CommercialRole;
        setActive(toBool(config.IsActive) || canInitiallyActivate);
        setAllBrands(toBool(config.AllBrands));
        setRoles(roleRows);
        setBrands(brandRows);
        setRoleIds(roleRows.filter(row => toBool(row.Selected)).map(row => Number(row.ContactRoleID)));
        setPartyBrandIds(brandRows.filter(row => toBool(row.Selected)).map(row => Number(row.PartyBrandID)));
        setOperatorCategoryIds(categoryIds(config.OperatorCategories));
    }

    useEffect(() => {
        const request = new AbortController();
        const endpoint = base + '/commercial-account' + (permissions.view ? '' : '/operation-context');
        crmApi(endpoint, 'GET', undefined, request.signal).then(response => {
            if (!request.signal.aborted) apply(response, true);
        }).catch(failure => {
            if (!request.signal.aborted) setError(failure instanceof Error ? failure.message : 'خواندن تنظیمات ممکن نشد.');
        });
        return () => request.abort();
    }, [base, permissions.view]);

    useEffect(() => {
        onScopeChange({ sales, existing, canConfigureRules, loaded: Boolean(settings) });
    }, [sales, existing, canConfigureRules, settings, onScopeChange]);

    async function save() {
        if (!settings || busy) return;
        setBusy(true);
        setError('');
        setNotice('');
        try {
            const response = await crmApi(base + '/commercial-account', 'POST', {
                active, allBrands, roleIds, partyBrandIds: allBrands ? [] : partyBrandIds, version: settings.AccessVersion,
                editSettings: canEditSettings, userId: account?.UserID ?? null,
                ...(!existing ? { username: username.trim(), password } : {}),
                ...(canConfigureRules && sales && customerRule ? { customerRule } : {}),
                ...(canEditSettings && hasCategorySettings && !sameCategoryIds(operatorCategoryIds, categoryIds(settings.OperatorCategories))
                    ? { categoryIds: operatorCategoryIds } : {}),
            });
            if (!response.ok || !response.success) throw new Error(response.message);
            apply(response);
            setPassword('');
            setNotice('تنظیمات سفارش‌گیری ذخیره شد.');
            onSaved();
        } catch (failure) {
            setError(failure instanceof Error ? failure.message : 'ذخیره تنظیمات ممکن نشد.');
        } finally { setBusy(false); }
    }

    async function reset() {
        if (!account?.UserID || !permissions.reset) return;
        setBusy(true);
        setError('');
        try {
            const response = await crmApi(base + '/commercial-account/reset-password', 'POST', { userId: account.UserID });
            if (!response.ok || !response.success) throw new Error(response.message);
            setTemporaryPassword(response.temporaryPassword);
            setResetOpen(false);
        } catch (failure) {
            setError(failure instanceof Error ? failure.message : 'بازنشانی رمز ممکن نشد.');
        } finally { setBusy(false); }
    }

    const unavailableReasons: string[] = [];
    if (settings) {
        if (!canSave) unavailableReasons.push(existing ? 'مجوز ویرایش یا تغییر وضعیت سفارش‌گیری ندارید.' : 'مجوز ایجاد حساب سفارش‌گیری ندارید.');
        if (!settings.CommercialRole) unavailableReasons.push('ابتدا نقش تجاری این طرف‌حساب را تعیین کنید.');
        if (!existing) {
            if (!toBool(settings.RelationReady)) unavailableReasons.push('فرد مرتبط، رابطه و طرف‌حساب باید فعال و در حال همکاری باشند.');
            if (!username.trim()) unavailableReasons.push('نام کاربری را وارد کنید.');
            if (password.length < 8 || password.length > 72) unavailableReasons.push('رمز عبور باید بین ۸ تا ۷۲ کاراکتر باشد.');
        }
        if (active) {
            if (!toBool(settings.RelationReady)) unavailableReasons.push('برای فعال‌سازی، فرد مرتبط و طرف‌حساب تجاری باید فعال باشند.');
            if (toBool(settings.ActiveElsewhere)) unavailableReasons.push('ابتدا دسترسی سفارش‌گیری فرد را در طرف‌حساب قبلی غیرفعال کنید.');
        }
        if (canSave && (active || canEditSettings) && !customer) {
            if (!roleIds.length) unavailableReasons.push('حداقل یک نقش عملیاتی انتخاب کنید.');
            if (!allBrands && !partyBrandIds.length) unavailableReasons.push('برندهای مجاز فرد را انتخاب کنید یا گزینه تمام برندها را فعال کنید.');
        }
        if (!existing && active && sales && !hasCustomerRules && !customerRule) unavailableReasons.push('در بخش مشتریان مجاز، روش دسترسی و مشتریان یا معیارهای لازم را مشخص کنید.');
    }

    return <Card size="small" title="حساب و دسترسی سفارش‌گیری" style={{ marginBottom: 12 }}>
        <Space orientation="vertical" style={{ width: '100%' }}>
            {error && <Alert type="error" showIcon message={error} />}
            {notice && <Alert type="success" showIcon message={notice} />}
            {!settings && !error && <Spin size="small" />}
            {settings && <>
                {canCreate && <Space wrap>
                    <label>نام کاربری<Input autoComplete="off" disabled={busy} value={username} status={!username.trim() ? 'warning' : undefined}
                            onChange={event => setUsername(event.target.value)} /></label>
                    <label>رمز عبور<Input.Password autoComplete="new-password" disabled={busy} value={password}
                            status={password.length < 8 ? 'warning' : undefined} onChange={event => setPassword(event.target.value)} /></label>
                </Space>}
                {existing && canView && <Space wrap>
                    <Typography.Text>نام کاربری: {account?.UserName}</Typography.Text>
                    <Tag color={toBool(account?.AccountActive) && !toBool(account?.IsLocked) ? 'green' : 'default'}>
                        {toBool(account?.IsLocked) ? 'حساب قفل است' : toBool(account?.AccountActive) ? 'حساب فعال' : 'حساب غیرفعال'}
                    </Tag>
                </Space>}
                {!existing && !permissions.toggle && permissions.create && <Alert type="info" message="حساب جدید با دسترسی سفارش‌گیری غیرفعال ایجاد می‌شود." />}
                <Checkbox checked={active} disabled={busy || !canToggle
                    || (!active && (!settings.CommercialRole || toBool(settings.ActiveElsewhere) || !toBool(settings.RelationReady)))}
                    onChange={event => setActive(event.target.checked)}>دسترسی سفارش‌گیری فعال است</Checkbox>
                {customer && (active || canEditSettings) && <Tag color="blue">مسئول خرید</Tag>}
                {!customer && (canView || canEditSettings || canToggle) && (active || canEditSettings) && <>
                    <Select aria-label="نقش‌های عملیاتی" placeholder="نقش‌های عملیاتی" mode="multiple"
                        options={roles.filter(role => role.Code !== '101' || toBool(role.Selected)).map(role => ({ value: Number(role.ContactRoleID), label: role.DisplayName }))}
                        value={roleIds} showSearch={{ optionFilterProp: 'label' }} disabled={busy || !canEditSettings} onChange={setRoleIds} />
                    <Checkbox checked={allBrands} disabled={busy || !canEditSettings} onChange={event => setAllBrands(event.target.checked)}>تمام برندهای مجاز طرف‌حساب</Checkbox>
                    {!allBrands && <Select aria-label="برندهای مجاز فرد" placeholder="برندهای منتخب" mode="multiple"
                        options={brands.map(brand => ({ value: Number(brand.PartyBrandID), label: `${brand.BrandName}${brand.CommercialRelationship === 'SUPPLIER' ? ' · تأمین‌کنندگی' : brand.CommercialRelationship === 'SALES_AGENT' ? ' · نمایندگی' : ''}` }))}
                        value={partyBrandIds} showSearch={{ optionFilterProp: 'label' }} disabled={busy || !canEditSettings} onChange={setPartyBrandIds} />}
                    {hasCategorySettings && <Card size="small" title="گروه‌های کالایی مجاز فرد">
                        <Typography.Text type="secondary">محدودیت گروه‌های نمایندگی فقط بر برندهای تحت نمایندگی اعمال می‌شود.</Typography.Text>
                        <CommercialCategorySelector value={operatorCategoryIds} categories={JSON.parse(settings.CategoryOptions!) as CommercialCategory[]}
                            agentCategories={categoryIds(settings.AgentCategories)} disabled={busy || !canEditSettings} onChange={setOperatorCategoryIds} />
                    </Card>}
                </>}
                <Space wrap>
                    <Button type="primary" loading={busy} onClick={() => void save()} disabled={unavailableReasons.length > 0}>
                        {existing ? 'ذخیره تنظیمات سفارش‌گیری' : 'ایجاد حساب سفارش‌گیری'}
                    </Button>
                    {canReset && <Button disabled={busy || toBool(settings.ActiveElsewhere)} onClick={() => setResetOpen(true)}>بازنشانی رمز عبور</Button>}
                </Space>
                {!!unavailableReasons.length && <Alert type="info" showIcon message={unavailableReasons.map(reason => <div key={reason}>{reason}</div>)} />}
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
