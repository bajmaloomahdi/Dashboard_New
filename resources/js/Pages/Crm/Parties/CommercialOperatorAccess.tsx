import { Alert, Button, Card, Checkbox, Select, Space, Spin } from 'antd';
import { useEffect, useState } from 'react';
import { crmApi } from '../../../Components/Crm/crmApi';
import { toBool } from '../../../Utils/bool';

type Settings = {
    CommercialRole: string | null;
    IsActive: boolean;
    AllBrands: boolean;
    AccessVersion: string | null;
    ActiveElsewhere: boolean;
};
type Option = { value: number; label: string };
type RoleRow = { ContactRoleID: number; DisplayName: string; Selected: boolean };
type BrandRow = { PartyBrandID: number; BrandName: string; Selected: boolean };

export default function CommercialOperatorAccess({ relationId }: { relationId: number }) {
    const url = `/crm/relations/${relationId}/commercial-access`;
    const [settings, setSettings] = useState<Settings>();
    const [roles, setRoles] = useState<Option[]>([]);
    const [brands, setBrands] = useState<Option[]>([]);
    const [roleIds, setRoleIds] = useState<number[]>([]);
    const [partyBrandIds, setPartyBrandIds] = useState<number[]>([]);
    const [active, setActive] = useState(false);
    const [allBrands, setAllBrands] = useState(true);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [saved, setSaved] = useState(false);

    useEffect(() => {
        const request = new AbortController();
        crmApi(url, 'GET', undefined, request.signal).then((response) => {
            if (!response.ok || !response.success) throw new Error(response.message);
            const config: Settings = response.settings;
            const roleRows: RoleRow[] = response.roles;
            const brandRows: BrandRow[] = response.brands;
            setSettings(config);
            setActive(toBool(config.IsActive));
            setAllBrands(toBool(config.AllBrands));
            setRoles(roleRows.map((row) => ({ value: Number(row.ContactRoleID), label: row.DisplayName })));
            setBrands(brandRows.map((row) => ({ value: Number(row.PartyBrandID), label: row.BrandName })));
            setRoleIds(roleRows.filter((row) => toBool(row.Selected)).map((row) => Number(row.ContactRoleID)));
            setPartyBrandIds(brandRows.filter((row) => toBool(row.Selected)).map((row) => Number(row.PartyBrandID)));
        }).catch((failure) => {
            if (!request.signal.aborted) setError(failure instanceof Error ? failure.message : 'خواندن دسترسی ممکن نشد.');
        });
        return () => request.abort();
    }, [url]);

    async function save() {
        if (!settings || busy) return;
        setBusy(true);
        setError('');
        setSaved(false);
        try {
            const response = await crmApi(url, 'POST', {
                active, allBrands, roleIds, partyBrandIds: allBrands ? [] : partyBrandIds,
                version: settings.AccessVersion,
            });
            if (!response.ok || !response.success) throw new Error(response.message);
            setSettings({ ...settings, IsActive: active, AllBrands: allBrands, AccessVersion: response.version });
            setSaved(true);
        } catch (failure) {
            setError(failure instanceof Error ? failure.message : 'ذخیره دسترسی ممکن نشد.');
        } finally {
            setBusy(false);
        }
    }

    return <Card size="small" title="دسترسی عملیاتی تجاری" style={{ marginBottom: 12 }}>
        <Space orientation="vertical" style={{ width: '100%' }}>
            {error && <Alert type="error" showIcon message={error} />}
            {saved && <Alert type="success" showIcon message="دسترسی عملیاتی ذخیره شد." />}
            {!settings && !error && <Spin size="small" />}
            {settings && <>
                {!settings.CommercialRole && <Alert type="info" message="ابتدا نقش تجاری این طرف‌حساب را تعیین کنید." />}
                {toBool(settings.ActiveElsewhere) && <Alert type="warning" message="این فرد در طرف‌حساب دیگری دسترسی عملیاتی فعال دارد." />}
                <Checkbox checked={active} disabled={busy || (!active && (!settings.CommercialRole || toBool(settings.ActiveElsewhere)))}
                    onChange={(event) => { setActive(event.target.checked); setSaved(false); }}>فعال‌بودن دسترسی عملیاتی</Checkbox>
                {active && <>
                    <Select aria-label="نقش‌های عملیاتی" placeholder="نقش‌های عملیاتی" mode="multiple" options={roles} value={roleIds}
                        showSearch={{ optionFilterProp: 'label' }} disabled={busy} onChange={(ids) => { setRoleIds(ids); setSaved(false); }} />
                    <Checkbox checked={allBrands} disabled={busy}
                        onChange={(event) => { setAllBrands(event.target.checked); setSaved(false); }}>تمام برندهای مجاز طرف‌حساب</Checkbox>
                    {!allBrands && <Select aria-label="برندهای مجاز فرد" placeholder="برندهای منتخب" mode="multiple" options={brands}
                        value={partyBrandIds} showSearch={{ optionFilterProp: 'label' }} disabled={busy}
                        onChange={(ids) => { setPartyBrandIds(ids); setSaved(false); }} />}
                </>}
                <Button loading={busy} onClick={() => void save()}
                    disabled={active ? (!settings.CommercialRole || toBool(settings.ActiveElsewhere) || !roleIds.length || (!allBrands && !partyBrandIds.length)) : !toBool(settings.IsActive)}>
                    ذخیره دسترسی عملیاتی
                </Button>
            </>}
        </Space>
    </Card>;
}
