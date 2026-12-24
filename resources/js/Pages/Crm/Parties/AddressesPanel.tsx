import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import { Confirmation } from '../../../Components/Confirmation';
import PreferenceTable from '../../../Components/PreferenceTable';
import { useEffect, useState } from 'react';
import { Button, Input, Select, Space, Tag, Typography, Alert, Empty, Row, Col } from 'antd';
import { PlusOutlined, SaveOutlined, CloseOutlined, EditOutlined, CheckCircleOutlined, StopOutlined, EnvironmentOutlined } from '@ant-design/icons';
import type { ColumnsType } from 'antd/es/table';
import { crmApi } from '../../../Components/Crm/crmApi';
import CitySelect, { type City } from '../../../Components/Crm/CitySelect';
import AddressLocationPicker from '../../../Components/Crm/AddressLocationPicker';
import NotificationModal, { NotificationType } from '../../../Components/NotificationModal';
import { toBool } from '../../../Utils/bool';
import CrmDeleteButton from '../../../Components/Crm/CrmDeleteButton';

const { Text } = Typography;

interface Address {
    AddressID: number;
    PartyID: number | null;
    PersonID: number | null;
    AddressTitleID: number;
    AddressTitleName: string;
    ProvinceID: number;
    ProvinceName: string;
    CountyID: number;
    CountyName: string;
    CityID: number;
    CityName: string;
    NeighborhoodID: number | null;
    NeighborhoodName: string | null;
    MunicipalZoneID: number | null;
    MunicipalZoneName: string | null;
    PostalCode: string | null;
    AddressText: string;
    PlateNumber: string | null;
    Unit: string | null;
    Latitude: number | string | null;
    Longitude: number | string | null;
    IsActive: boolean | number | string;
}

interface Opt { value: number; label: string; }

interface AddressesPanelProps {
    /** دقیقاً یکی از partyId یا personId باید مشخص باشد — آدرس یا به طرف‌حساب تعلق دارد یا مستقیماً به مخاطب. */
    partyId?: number;
    personId?: number;
    items: Address[];
    addressTitles: { AddressTitleID: number; DisplayName: string }[];
    provinces: { ProvinceID: number; DisplayName: string }[];
    canManage: boolean;
    /** دسترسیِ CRM_DELETE */
    canDelete?: boolean;
    /** نمایشِ نقشهٔ انتخابِ موقعیت در فرم (فعلاً فقط آدرسِ طرف‌حساب) */
    showMap?: boolean;
    /** Map Keyِ نقشهٔ وبِ نشان (از .env، از طریقِ Propِ صفحه) */
    neshanMapKey?: string | null;
    /** جست‌وجویِ مکان رویِ نقشه (کلیدِ Service نشان سمتِ سرور تنظیم شده است) */
    neshanSearchEnabled?: boolean;
}

const toCoord = (v: number | string | null | undefined) => (v === null || v === undefined || v === '' ? null : Number(v));

/** «استان تهران» — عنوان فقط وقتی اضافه می‌شود که خودِ نام از قبل با همان کلمه شروع نشده باشد؛ نامِ خالی = هیچ. */
const withLabel = (label: string, name: string | null | undefined): string => {
    const n = (name || '').trim();
    if (!n) return '';
    return n.startsWith(`${label} `) ? n : `${label} ${n}`;
};

const emptyDraft = {
    id: null as number | null,
    addressTitleId: null as number | null,
    provinceId: null as number | null,
    countyId: null as number | null,
    cityId: null as number | null,
    neighborhoodId: null as number | null,
    municipalZoneId: null as number | null,
    postalCode: '',
    addressText: '',
    plateNumber: '',
    unit: '',
    latitude: null as number | null,
    longitude: null as number | null,
};

/**
 * آدرس‌هایِ یک طرف‌حساب یا یک مخاطب — سلسله‌مراتبِ استان→شهرستان→شهرِ اجباری و محلهٔ اختیاری
 * با Selectِ آبشاری؛ منطقهٔ شهرداری مستقل و اختیاری. موقعیتِ رویِ نقشه (Latitude/Longitude) اختیاری و
 * مکملِ آدرسِ متنی است؛ نقشه فقط وقتی showMap باشد دیده می‌شود، ولی مختصاتِ موجود همیشه بدونِ تغییر
 * پس فرستاده می‌شود تا ذخیره از جایِ دیگر آن را پاک نکند.
 */
export default function AddressesPanel({ partyId, personId, items: initialItems, addressTitles, provinces, canManage, canDelete = false, showMap = false, neshanMapKey, neshanSearchEnabled = false }: AddressesPanelProps) {
    const [items, setItems] = useState<Address[]>(initialItems || []);
    const [formOpen, setFormOpen] = useState(false);
    const [draft, setDraft] = useState(emptyDraft);
    const [countyOptions, setCountyOptions] = useState<Opt[]>([]);
    const [selectedCity, setSelectedCity] = useState<City | null>(null);
    const [neighborhoodOptions, setNeighborhoodOptions] = useState<Opt[]>([]);
    const [municipalZones, setMunicipalZones] = useState<Opt[]>([]);
    const [saving, setSaving] = useState(false);
    const [togglingId, setTogglingId] = useState<number | null>(null);
    const [error, setError] = useState<string | null>(null);
    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({ open: false, type: 'success', message: '' });

    useEffect(() => {
        crmApi('/crm/addresses/municipal-zones').then((res) => {
            if (res.ok && res.success) setMunicipalZones((res.items || []).map((z: any) => ({ value: z.MunicipalZoneID, label: z.DisplayName })));
        });
    }, []);

    useEffect(() => {
        setCountyOptions([]);
        if (!formOpen || !draft.provinceId) return;
        const request = new AbortController();
        crmApi('/crm/addresses/counties?provinceId=' + draft.provinceId, 'GET', undefined, request.signal)
            .then(response => {
                if (!request.signal.aborted && response.ok && response.success) {
                    setCountyOptions(response.items.map((county: { CountyID: number; DisplayName: string }) =>
                        ({ value: Number(county.CountyID), label: county.DisplayName })));
                }
            }).catch(() => undefined);
        return () => request.abort();
    }, [formOpen, draft.provinceId]);

    useEffect(() => {
        setNeighborhoodOptions([]);
        if (!formOpen || !draft.cityId) return;
        const request = new AbortController();
        crmApi('/crm/addresses/neighborhoods?cityId=' + draft.cityId, 'GET', undefined, request.signal)
            .then(response => {
                if (!request.signal.aborted && response.ok && response.success) {
                    setNeighborhoodOptions(response.items.map((area: { NeighborhoodID: number; DisplayName: string }) =>
                        ({ value: Number(area.NeighborhoodID), label: area.DisplayName })));
                }
            }).catch(() => undefined);
        return () => request.abort();
    }, [formOpen, draft.cityId]);

    const ownerQuery = partyId ? `partyId=${partyId}` : `personId=${personId}`;

    const reload = async () => {
        const res = await crmApi(`/crm/addresses?${ownerQuery}`);
        if (res.ok && res.success) setItems(res.items || []);
    };

    const openCreate = () => {
        setDraft(emptyDraft);
        setCountyOptions([]);
        setSelectedCity(null);
        setNeighborhoodOptions([]);
        setError(null);
        setFormOpen(true);
    };

    const openEdit = (row: Address) => {
        setDraft({
            id: row.AddressID,
            addressTitleId: row.AddressTitleID,
            provinceId: Number(row.ProvinceID),
            countyId: Number(row.CountyID),
            cityId: Number(row.CityID),
            neighborhoodId: row.NeighborhoodID,
            municipalZoneId: row.MunicipalZoneID,
            postalCode: row.PostalCode || '',
            addressText: row.AddressText,
            plateNumber: row.PlateNumber || '',
            unit: row.Unit || '',
            latitude: toCoord(row.Latitude),
            longitude: toCoord(row.Longitude),
        });
        setSelectedCity({
            CityID: Number(row.CityID), DisplayName: row.CityName, CountyID: Number(row.CountyID),
            CountyName: row.CountyName, ProvinceID: Number(row.ProvinceID), ProvinceName: row.ProvinceName,
        });
        setError(null);
        setFormOpen(true);
    };

    const handleSave = async () => {
        if (!draft.addressTitleId || !draft.provinceId || !draft.countyId || !draft.cityId) {
            setError('عنوانِ آدرس، استان، شهرستان و شهر الزامی است.');
            return;
        }
        if ((draft.latitude === null) !== (draft.longitude === null)) {
            setError('عرض و طولِ جغرافیایی باید با هم ثبت یا با هم حذف شوند.');
            return;
        }
        setSaving(true);
        setError(null);
        const res = await crmApi('/crm/addresses', 'POST', {
            addressId: draft.id ?? undefined,
            partyId,
            personId,
            addressTitleId: draft.addressTitleId,
            provinceId: draft.provinceId,
            countyId: draft.countyId,
            cityId: draft.cityId,
            neighborhoodId: draft.neighborhoodId ?? undefined,
            municipalZoneId: draft.municipalZoneId ?? undefined,
            postalCode: draft.postalCode.trim() || undefined,
            addressText: draft.addressText.trim() || undefined,
            plateNumber: draft.plateNumber.trim() || undefined,
            unit: draft.unit.trim() || undefined,
            latitude: draft.latitude,
            longitude: draft.longitude,
        });
        setSaving(false);
        if (!res.ok || !res.success) {
            setError(res.message);
            return;
        }
        setFormOpen(false);
        setNotification({ open: true, type: 'success', message: res.message });
        reload();
    };

    const handleToggle = async (row: Address) => {
        setTogglingId(row.AddressID);
        const res = await crmApi(`/crm/addresses/${row.AddressID}/toggle`, 'POST');
        setTogglingId(null);
        setNotification({ open: true, type: res.success ? 'success' : 'error', message: res.message });
        if (res.success) reload();
    };

    const columns: ColumnsType<Address> = [
        { title: 'عنوان', dataIndex: 'AddressTitleName', key: 'AddressTitleName', width: 110 },
        {
            title: 'آدرس',
            key: 'text',
            render: (_, r) => (
                <div>
                    <Text style={{ fontSize: 12, color: '#6B7280' }}>
                        {[
                            withLabel('استان', r.ProvinceName),
                            withLabel('شهرستان', r.CountyName),
                            withLabel('شهر', r.CityName),
                            withLabel('محله', r.NeighborhoodName),
                        ].filter(Boolean).join(' / ')}
                        {r.MunicipalZoneName ? ` — ${r.MunicipalZoneName}` : ''}
                    </Text>
                    {(() => {
                        const line = [
                            (r.AddressText || '').trim(),
                            r.PlateNumber ? `پلاک ${r.PlateNumber}` : '',
                            r.Unit ? `واحد ${r.Unit}` : '',
                        ].filter(Boolean).join(' — ');
                        return line ? <div>{line}</div> : null;
                    })()}
                    {showMap && r.Latitude !== null && r.Longitude !== null ? (
                        <Text type="secondary" style={{ fontSize: 12 }} dir="ltr">
                            <EnvironmentOutlined /> {Number(r.Latitude)}, {Number(r.Longitude)}
                        </Text>
                    ) : null}
                </div>
            ),
        },
        { title: 'کدپستی', dataIndex: 'PostalCode', key: 'PostalCode', width: 100, render: (v) => v || <Text type="secondary">—</Text> },
        {
            title: 'وضعیت',
            key: 'status',
            width: 110,
            align: 'center',
            render: (_, r) => {
                const active = toBool(r.IsActive);
                return (
                    <Tag icon={active ? <CheckCircleOutlined /> : <StopOutlined />} color={active ? 'success' : 'default'} style={{ borderRadius: 6 }}>
                        {active ? 'فعال' : 'غیرفعال'}
                    </Tag>
                );
            },
        },
        {
            title: 'عملیات',
            key: 'actions',
            width: 130,
            align: 'center',
            render: (_, r) => {
                if (!canManage) return canDelete ? <CrmDeleteButton entity="address" id={r.AddressID} label="آدرس" onDone={(ok, msg) => { setNotification({ open: true, type: ok ? 'success' : 'error', message: msg }); if (ok) reload(); }} /> : null;
                const active = toBool(r.IsActive);
                return (
                    <Space>
                        <Button type="text" size="small" icon={<EditOutlined />} onClick={() => openEdit(r)} />
                        <Confirmation title={active ? 'غیرفعال‌کردنِ آدرس' : 'فعال‌کردنِ آدرس'} onConfirm={() => handleToggle(r)} okText="بله" cancelText="خیر">
                            <Button type="text" size="small" danger={active} loading={togglingId === r.AddressID} icon={active ? <StopOutlined /> : <CheckCircleOutlined />} />
                        </Confirmation>
                        {canDelete ? <CrmDeleteButton entity="address" id={r.AddressID} label="آدرس" onDone={(ok, msg) => { setNotification({ open: true, type: ok ? 'success' : 'error', message: msg }); if (ok) reload(); }} /> : null}
                    </Space>
                );
            },
        },
    ];

    return (
        <div>
            {canManage ? (
                <PartyTabActions style={{ marginBottom: 12 }}>
                    <Button type={formOpen ? 'default' : 'primary'} icon={<PlusOutlined />} onClick={openCreate} disabled={saving}>آدرسِ جدید</Button>
                    {formOpen && <>
                        <Button type="primary" icon={<SaveOutlined />} loading={saving} onClick={handleSave}>ثبت</Button>
                        <Button icon={<CloseOutlined />} onClick={() => setFormOpen(false)} disabled={saving}>انصراف</Button>
                    </>}
                </PartyTabActions>
            ) : null}

            {error && !formOpen ? <Alert type="error" showIcon message={error} closable onClose={() => setError(null)} style={{ marginBottom: 12, borderRadius: 8 }} /> : null}

            {formOpen ? (
                <Space direction="vertical" style={{ width: '100%', marginBottom: 16 }} size={12}>
                    {error ? <Alert type="error" showIcon message={error} style={{ borderRadius: 8 }} /> : null}
                    <Row gutter={[12, 12]}>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>عنوانِ آدرس</Text>
                            <Select
                                style={{ width: '100%' }}
                                value={draft.addressTitleId ?? undefined}
                                onChange={(v) => setDraft((d) => ({ ...d, addressTitleId: v }))}
                                options={addressTitles.map((t) => ({ value: t.AddressTitleID, label: t.DisplayName }))}
                            />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>استان</Text>
                            <Select
                                style={{ width: '100%' }}
                                value={draft.provinceId ?? undefined}
                                onChange={(v) => {
                                    setDraft((d) => ({ ...d, provinceId: v, countyId: null, cityId: null, neighborhoodId: null }));
                                    setSelectedCity(null);
                                    setNeighborhoodOptions([]);
                                }}
                                options={provinces.map((p) => ({ value: Number(p.ProvinceID), label: p.DisplayName }))}
                                showSearch
                                optionFilterProp="label"
                            />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>شهرستان</Text>
                            <Select
                                style={{ width: '100%' }}
                                disabled={!draft.provinceId}
                                value={draft.countyId ?? undefined}
                                onChange={(v) => {
                                    setDraft((d) => ({ ...d, countyId: v, cityId: null, neighborhoodId: null }));
                                    setNeighborhoodOptions([]);
                                    setSelectedCity(null);
                                }}
                                options={selectedCity && !countyOptions.some(county => county.value === selectedCity.CountyID)
                                    ? [...countyOptions, { value: selectedCity.CountyID, label: selectedCity.CountyName }] : countyOptions}
                                showSearch
                                optionFilterProp="label"
                                notFoundContent="شهرستانی برایِ این استان ثبت نشده است"
                            />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>شهر</Text>
                            {formOpen && <CitySelect
                                key={draft.countyId ?? 'nationwide'}
                                countyId={draft.countyId}
                                selected={selectedCity}
                                onSelect={(city) => {
                                    setSelectedCity(city);
                                    setDraft((d) => ({
                                        ...d, provinceId: city.ProvinceID, countyId: city.CountyID, cityId: city.CityID,
                                        neighborhoodId: d.cityId === city.CityID ? d.neighborhoodId : null,
                                    }));
                                }}
                            />}
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>محله (اختیاری)</Text>
                            <Select
                                allowClear
                                style={{ width: '100%' }}
                                disabled={!draft.cityId}
                                value={draft.neighborhoodId ?? undefined}
                                onChange={(v) => setDraft((d) => ({ ...d, neighborhoodId: v ?? null }))}
                                options={neighborhoodOptions}
                                showSearch
                                optionFilterProp="label"
                                notFoundContent="محله‌ای برایِ این شهر ثبت نشده است"
                            />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>منطقهٔ شهرداری (اختیاری)</Text>
                            <Select allowClear style={{ width: '100%' }} value={draft.municipalZoneId ?? undefined} onChange={(v) => setDraft((d) => ({ ...d, municipalZoneId: v ?? null }))} options={municipalZones} />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>کدپستی</Text>
                            <Input dir="ltr" value={draft.postalCode} onChange={(e) => setDraft((d) => ({ ...d, postalCode: e.target.value }))} />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>پلاک</Text>
                            <Input value={draft.plateNumber} onChange={(e) => setDraft((d) => ({ ...d, plateNumber: e.target.value }))} />
                        </Col>
                        <Col xs={24} md={6}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>واحد</Text>
                            <Input value={draft.unit} onChange={(e) => setDraft((d) => ({ ...d, unit: e.target.value }))} />
                        </Col>
                        <Col xs={24}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>متنِ آدرس (اختیاری)</Text>
                            <Input.TextArea rows={2} value={draft.addressText} onChange={(e) => setDraft((d) => ({ ...d, addressText: e.target.value }))} />
                        </Col>
                        {showMap ? (
                            <Col xs={24}>
                                <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>موقعیت رویِ نقشه (اختیاری)</Text>
                                <AddressLocationPicker
                                    apiKey={neshanMapKey}
                                    searchEnabled={neshanSearchEnabled}
                                    cityName={selectedCity?.DisplayName ?? null}
                                    latitude={draft.latitude}
                                    longitude={draft.longitude}
                                    onChange={(latitude, longitude) => setDraft((d) => ({ ...d, latitude, longitude }))}
                                />
                            </Col>
                        ) : null}
                    </Row>
                </Space>
            ) : null}

            <PreferenceTable gridKey="crm.parties.addresses" rowKey="AddressID" columns={columns} dataSource={items} pagination={false} scroll={{ x: true }} locale={{ emptyText: <Empty description="آدرسی ثبت نشده است" /> }} />

            <NotificationModal open={notification.open} type={notification.type} message={notification.message} onClose={() => setNotification((p) => ({ ...p, open: false }))} />
        </div>
    );
}
