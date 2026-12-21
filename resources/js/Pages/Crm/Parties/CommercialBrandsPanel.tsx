import LegacyBrandResolutionActions, { LegacyBrandResolutionModal, type LegacyBrandSelection } from './LegacyBrandResolutionModal';
import { useState } from 'react';
import { Alert, Button, Checkbox, Form, Modal, Select, Space, Tag, Typography } from 'antd';
import { CheckCircleOutlined, DeleteOutlined, EditOutlined, PlusOutlined, StopOutlined } from '@ant-design/icons';
import { Confirmation } from '../../../Components/Confirmation';
import Table from '../../../Components/GridTable';
import { crmApi } from '../../../Components/Crm/crmApi';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, useColumnFilters } from '../../../Components/Crm/tableFilters';
import { compareGridValues } from '../../../Utils/gridSorting';
import type { Party } from './PartyFormModal';
import { commercialRoles, commercialRelationshipOptions, type CommercialRole } from './commercialRoles';
import { toBool } from '../../../Utils/bool';

type Area = { provinceId: number; countyId: number | null };
export type BrandLink = {
    PartyBrandID: number; BrandID: number; BrandName: string; IsActive: boolean;
    CommercialRelationship: 'SUPPLIER' | 'SALES_AGENT' | 'CUSTOMER' | 'CRM_ONLY' | null;
    NeedsCommercialResolution?: boolean; IsMarketAssociation?: boolean;
    DirectSalesEnabled: boolean; CommercialVersion: string; SalesAreas: string;
    SalesAreaSummary: string | null;
};
type Option = { value: number; label: string };
type Province = { ProvinceID: number; DisplayName: string };
const relationshipLabel = (link: BrandLink) => link.CommercialRelationship === 'CRM_ONLY' || !link.CommercialRelationship ? (toBool(link.NeedsCommercialResolution) ? 'تعیین تکلیف نشده' : 'ارتباط قبلی برند') : commercialRoles[link.CommercialRelationship];
const statusLabel = (link: BrandLink) => toBool(link.IsActive) ? 'فعال' : 'غیرفعال';

export default function CommercialBrandsPanel({ party, canManage, canDelete, provinces, links, onChanged }: {
    party: Party; canManage: boolean; canDelete: boolean; provinces: Province[]; links: BrandLink[]; onChanged: () => void;
}) {
    const url = `/crm/parties/${party.PartyID}/commercial-brands`;
    const role = party.CommercialRole;
    const relationshipOptions = commercialRelationshipOptions(role);
    const [relationship, setRelationship] = useState<CommercialRole | null>(null);
    const isCustomer = role === 'CUSTOMER';
    const sectionTitle = isCustomer ? 'برندهای مشتری' : 'ارتباط‌های تجاری برند';
    const [brands, setBrands] = useState<Option[]>([]);
    const [counties, setCounties] = useState<Record<number, Option[]>>({});
    const [editing, setEditing] = useState<BrandLink | null>();
    const [legacyPreview, setLegacyPreview] = useState<LegacyBrandSelection[]>();
    const [brandId, setBrandId] = useState<number>();
    const [areas, setAreas] = useState<Area[]>([]);
    const [directSales, setDirectSales] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const selectedProvinces = [...new Set(areas.map((area) => area.provinceId))];
    const operationalLinks = links;
    const filters = useColumnFilters(operationalLinks, {
        brand: { get: (link) => link.BrandName, mode: 'text' },
        relationship: { get: relationshipLabel, mode: 'text' },
        status: { get: statusLabel, mode: 'text' },
    });

    async function open(link: BrandLink | null) {
        setError('');
        setEditing(link);
        setBrandId(link ? Number(link.BrandID) : undefined);
        setRelationship(link?.CommercialRelationship && link.CommercialRelationship !== 'CRM_ONLY' ? link.CommercialRelationship : role ?? null);
        setDirectSales(toBool(link?.DirectSalesEnabled));
        const savedAreas: Area[] = isCustomer ? [] : JSON.parse(link?.SalesAreas || '[]');
        setAreas(savedAreas);
        await Promise.all([...new Set(savedAreas.map((area) => area.provinceId))].map(loadCounties));
        if (!link) {
            try {
                const response = await crmApi('/crm/brands?isActive=1');
                if (!response.ok || !response.success) { setError(response.message); return; }
                setBrands(response.items.map((brand: { BrandID: number; Name: string }) => ({ value: Number(brand.BrandID), label: brand.Name })));
            } catch { setError('خواندن فهرست برندها ممکن نشد.'); }
        }
    }

    async function loadCounties(provinceId: number) {
        if (counties[provinceId]) return;
        try {
            const response = await crmApi(`/crm/addresses/counties?provinceId=${provinceId}`);
            if (!response.ok || !response.success) { setError(response.message); return; }
            const options = response.items.map((county: { CountyID: number; DisplayName: string }) => ({ value: Number(county.CountyID), label: county.DisplayName }));
            setCounties((current) => ({ ...current, [provinceId]: options }));
        } catch { setError('خواندن فهرست شهرستان‌ها ممکن نشد.'); }
    }

    function selectProvinces(ids: number[]) {
        setAreas((current) => ids.flatMap((id) => {
            const saved = current.filter((area) => area.provinceId === id);
            return saved.length ? saved : [{ provinceId: id, countyId: null }];
        }));
        ids.forEach(loadCounties);
    }

    async function save() {
        if (!brandId || !relationship || busy) return;
        setBusy(true);
        setError('');
        try {
            const response = await crmApi(url, 'POST', { brandId, relationship, areas: relationship === 'CUSTOMER' ? [] : areas, directSales: relationship === 'SUPPLIER' && directSales, version: editing?.CommercialVersion ?? links.find(link => Number(link.BrandID) === Number(brandId))?.CommercialVersion });
            if (!response.ok || !response.success) { setError(response.message); return; }
            setEditing(undefined);
            onChanged();
        } catch { setError('ارتباط با سرور برقرار نشد. فهرست را تازه‌سازی کنید.'); }
        finally { setBusy(false); }
    }

    async function changeLink(link: BrandLink, action: 'activate' | 'deactivate' | 'delete') {
        if (busy || (action === 'delete' ? !canDelete : !canManage || !link.CommercialRelationship)) return;
        setBusy(true);
        setError('');
        try {
            const response = action === 'delete'
                ? await crmApi(`${url}/${link.PartyBrandID}/delete`, 'POST', { version: link.CommercialVersion })
                : await crmApi(url, 'POST', {
                    brandId: Number(link.BrandID), relationship: link.CommercialRelationship,
                    active: action === 'activate', version: link.CommercialVersion,
                });
            if (!response.ok || !response.success) { setError(response.message); return; }
            onChanged();
        } catch { setError('ارتباط با سرور برقرار نشد. فهرست را تازه‌سازی کنید.'); }
        finally { setBusy(false); }
    }

    return (
        <Space direction="vertical" size={8} style={{ width: '100%' }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap', gap: 8 }}>
                <Typography.Title level={5} style={{ margin: 0 }}>{sectionTitle}</Typography.Title>
                <Space wrap>
                    <Button size="small" disabled={!filters.hasAny} onClick={filters.clear}>پاک‌کردن فیلترها</Button>
                    {canManage && <Button type="primary" icon={<PlusOutlined />} onClick={() => void open(null)} disabled={!relationshipOptions.length || busy}>{isCustomer ? 'افزودن برند' : 'افزودن ارتباط تجاری'}</Button>}
                </Space>
            </div>
            <LegacyBrandResolutionActions partyId={party.PartyID} links={operationalLinks.filter(link => toBool(link.NeedsCommercialResolution))} canManage={canManage} onResolved={onChanged} />
            {legacyPreview && <LegacyBrandResolutionModal partyId={party.PartyID} selection={legacyPreview} onClose={() => setLegacyPreview(undefined)} onResolved={onChanged} />}
            {editing === undefined && error && <Alert type="error" showIcon message={error} />}
            {canManage && !relationshipOptions.length && <Typography.Text type="secondary">برای مدیریت ارتباط تجاری، نقش تجاری طرف‌حساب را مشخص کنید.</Typography.Text>}
            <Table rowKey="PartyBrandID" size="small" pagination={false} scroll={{ x: 'max-content' }} dataSource={filters.filtered} columns={[
                {
                    title: <FilterHeader label="برند"><TextFilterInput value={filters.values.brand} onChange={(value) => filters.setValue('brand', value)} /></FilterHeader>,
                    dataIndex: 'BrandName', sorter: (a, b) => compareGridValues(a.BrandName, b.BrandName),
                },
                {
                    title: <FilterHeader label="نوع رابطه"><MultiSelectFilterInput label="نوع رابطه" value={filters.selections.relationship}
                        onChange={(values) => filters.setSelection('relationship', values)}
                        options={['تأمین‌کننده', 'نماینده فروش', 'مشتری', 'ارتباط قبلی برند', 'تعیین تکلیف نشده'].map((label) => ({ value: label, label }))} /></FilterHeader>,
                    render: (_, link) => relationshipLabel(link),
                },
                {
                    title: <FilterHeader label="وضعیت"><MultiSelectFilterInput label="وضعیت رابطه" value={filters.selections.status}
                        onChange={(values) => filters.setSelection('status', values)}
                        options={['فعال', 'غیرفعال'].map((label) => ({ value: label, label }))} /></FilterHeader>,
                    render: (_, link) => <Tag color={toBool(link.IsActive) ? 'success' : 'default'}>{statusLabel(link)}</Tag>,
                },
                ...(!isCustomer ? [
                    { title: 'فروش مستقیم', render: (_: unknown, link: BrandLink) => link.CommercialRelationship === 'SUPPLIER' ? (toBool(link.DirectSalesEnabled) ? 'فعال' : 'غیرفعال') : '—' },
                    { title: 'محدوده فروش', dataIndex: 'SalesAreaSummary', render: (summary: string | null) => summary || '—' },
                ] : []),
                { title: 'عملیات', render: (_, link) => {
                    const active = toBool(link.IsActive);
                    const canChangeStatus = canManage && !!link.CommercialRelationship && link.CommercialRelationship !== 'CRM_ONLY' && relationshipOptions.includes(link.CommercialRelationship);
                    return <Space size={4} wrap>
                        {canManage && <Button size="small" type="link" icon={<EditOutlined />} disabled={!relationshipOptions.length || busy} onClick={() => !link.CommercialRelationship && toBool(link.NeedsCommercialResolution) ? setLegacyPreview([{ partyBrandId: Number(link.PartyBrandID), version: link.CommercialVersion }]) : void open(link)}>{toBool(link.NeedsCommercialResolution) ? 'تعیین تکلیف' : 'ویرایش'}</Button>}
                        {canChangeStatus && <Confirmation
                            title={`${active ? 'غیرفعال‌سازی' : 'فعال‌سازی مجدد'} ارتباط «${link.BrandName}»؟`}
                            description={active && !isCustomer ? 'دسترسی سفارش‌گیری مربوط به همین ارتباط متوقف می‌شود. سوابق و اطلاعات تحلیلی محفوظ می‌مانند.' : 'وضعیت این ارتباط تغییر می‌کند.'}
                            disabled={busy} onConfirm={() => changeLink(link, active ? 'deactivate' : 'activate')}>
                            <Button size="small" type="link" icon={active ? <StopOutlined /> : <CheckCircleOutlined />} disabled={busy}>{active ? 'غیرفعال‌سازی' : 'فعال‌سازی مجدد'}</Button>
                        </Confirmation>}
                        {canDelete && <Confirmation title={`حذف ارتباط «${link.BrandName}»؟`}
                            description="در صورت وجود سابقه یا وابستگی، حذف انجام نمی‌شود. خود برند و کالاهای آن حفظ می‌شوند."
                            okText="حذف" disabled={busy} onConfirm={() => changeLink(link, 'delete')}>
                            <Button size="small" type="link" danger icon={<DeleteOutlined />} disabled={busy}>حذف</Button>
                        </Confirmation>}
                    </Space>;
                } },
            ]} />
            <Modal title={editing ? 'ویرایش ارتباط تجاری' : 'افزودن ارتباط تجاری'} open={editing !== undefined} confirmLoading={busy} centered
                okText="ذخیره" cancelText="انصراف" onOk={() => void save()} onCancel={() => !busy && setEditing(undefined)}
                okButtonProps={{ disabled: !brandId || !relationship }}>
                {error && <Alert type="error" showIcon message={error} />}
                <Form layout="vertical">
                    <Form.Item label="برند" required>
                        <Select showSearch optionFilterProp="label" disabled={!!editing || busy} value={brandId} onChange={setBrandId}
                            options={editing ? [{ value: Number(editing.BrandID), label: editing.BrandName }] : brands.filter((brand) => !operationalLinks.some((link) => Number(link.BrandID) === Number(brand.value)))} />
                    </Form.Item>
                    <Form.Item label="نوع ارتباط" required>
                        <Select aria-label="نوع ارتباط" value={relationship ?? undefined} disabled={busy}
                            options={relationshipOptions.map(value => ({ value, label: commercialRoles[value] }))}
                            onChange={value => { setRelationship(value); setError(''); }} />
                    </Form.Item>
                    {relationship !== 'SUPPLIER' && directSales && <Alert type="info" message="با ذخیره رابطه نمایندگی، فروش مستقیم تأمین‌کننده غیرفعال می‌شود." />}
                    {relationship === 'SUPPLIER' && <Form.Item>
                        <Checkbox checked={directSales} disabled={busy} onChange={(event) => setDirectSales(event.target.checked)}>فروش مستقیم به مشتری</Checkbox>
                    </Form.Item>}
                    {(relationship === 'SALES_AGENT' || (relationship === 'SUPPLIER' && (directSales || areas.length > 0))) && <Form.Item label={relationship === 'SUPPLIER' ? 'استان‌های محدوده فروش مستقیم' : 'استان‌های محدوده فروش'}>
                        <Select mode="multiple" showSearch optionFilterProp="label" disabled={busy} value={selectedProvinces} onChange={selectProvinces}
                            options={provinces.map((province) => ({ value: Number(province.ProvinceID), label: province.DisplayName }))} />
                    </Form.Item>}
                    {(relationship === 'SALES_AGENT' || (relationship === 'SUPPLIER' && (directSales || areas.length > 0))) && selectedProvinces.map((id) => {
                        const selected = areas.filter((area) => area.provinceId === id).flatMap((area) => area.countyId === null ? [] : [area.countyId]);
                        return <Form.Item key={id} label={provinces.find((province) => Number(province.ProvinceID) === id)?.DisplayName ?? id}>
                            <Select mode="multiple" showSearch optionFilterProp="label" disabled={busy} loading={!counties[id]}
                                placeholder="تمام شهرستان‌های استان" value={selected} options={counties[id] ?? []}
                                onChange={(ids: number[]) => setAreas((current) => [
                                    ...current.filter((area) => area.provinceId !== id),
                                    ...(ids.length ? ids.map((countyId) => ({ provinceId: id, countyId })) : [{ provinceId: id, countyId: null }]),
                                ])} />
                        </Form.Item>;
                    })}
                </Form>
            </Modal>
        </Space>
    );
}
