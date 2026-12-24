import { useEffect, useRef, useState } from 'react';
import { Button, Select, Space, Typography, Alert, theme } from 'antd';
import { EditOutlined, SaveOutlined, CloseOutlined } from '@ant-design/icons';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import { requestForm } from '../../Utils/formRequest';
import PartyAutocomplete from '../../Components/PartyAutocomplete';

const { Text } = Typography;

export interface ProjectOwner {
    ProjectID: number;
    OwnerPartyID: number | null;
    OwnerPartyName: string | null;
    OwnerBrandID: number | null;
    OwnerBrandName: string | null;
}

export interface BrandOption {
    BrandID: number;
    Name: string;
}

interface ProjectOwnerTabProps {
    projectId: number;
    owner: ProjectOwner | null;
    /** همهٔ برندهایِ فعال — وقتی طرف‌حساب انتخاب نشده (پروژهٔ داخلی) */
    allBrands: BrandOption[];
    canManage: boolean;
}

async function getJson(url: string, signal: AbortSignal): Promise<any> {
    const res = await fetch(url, { headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' }, credentials: 'same-origin', signal });
    return res.json().catch(() => ({}));
}

/**
 * تبِ «مالکِ پروژه»: طرف‌حساب (اختیاری) و برند. طرف‌حسابِ خالی = پروژهٔ داخلی و همهٔ برندها قابلِ
 * انتخاب‌اند؛ با انتخابِ طرف‌حساب فقط برندهایِ همان طرف‌حساب نمایش داده می‌شوند.
 */
export default function ProjectOwnerTab({ projectId, owner: initialOwner, allBrands, canManage }: ProjectOwnerTabProps) {
    const [owner, setOwner] = useState<ProjectOwner | null>(initialOwner);
    const [editing, setEditing] = useState(false);
    const [partyId, setPartyId] = useState<number | null>(null);
    const [brandId, setBrandId] = useState<number | null>(null);
    const [partyBrands, setPartyBrands] = useState<BrandOption[]>([]);
    const [brandsLoading, setBrandsLoading] = useState(false);
    const [saving, setSaving] = useState(false);
    const [error, setError] = useState<string | null>(null);
    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({ open: false, type: 'success', message: '' });
    const brandsRequest = useRef<AbortController | null>(null);
    useEffect(() => () => brandsRequest.current?.abort(), [projectId]);

    const loadPartyBrands = async (id: number | null) => {
        brandsRequest.current?.abort();
        setPartyBrands([]);
        if (id === null) {
            setBrandsLoading(false);
            return;
        }
        const request = new AbortController();
        brandsRequest.current = request;
        setBrandsLoading(true);
        try {
            const data = await getJson(`/projects/${projectId}/owner/party-brands?partyId=${id}`, request.signal);
            if (!request.signal.aborted) setPartyBrands(data.brands || []);
        } catch {
            if (!request.signal.aborted) setError('بارگذاری برندهای طرف‌حساب انجام نشد.');
        } finally {
            if (!request.signal.aborted) setBrandsLoading(false);
        }
    };

    const startEdit = () => {
        const currentParty = owner?.OwnerPartyID ?? null;
        setPartyId(currentParty);
        setBrandId(owner?.OwnerBrandID ?? null);
        setError(null);
        setEditing(true);
        loadPartyBrands(currentParty);
    };

    const onPartyChange = (value: number | undefined) => {
        const id = value ?? null;
        setPartyId(id);
        setBrandId(null);
        loadPartyBrands(id);
    };

    const brandOptions = (() => {
        const list = (partyId === null ? allBrands : partyBrands).map((b) => ({ value: b.BrandID, label: b.Name }));
        // برندِ ذخیره‌شدهٔ فعلی (اگر در فهرستِ فعلی نیست، مثلاً غیرفعال شده) تا ویرایش آن را پاک نکند
        if (brandId !== null && owner?.OwnerBrandID === brandId && !list.some((o) => o.value === brandId)) {
            list.push({ value: brandId, label: owner?.OwnerBrandName || `#${brandId}` });
        }
        return list;
    })();

    const handleSave = async () => {
        setSaving(true);
        setError(null);
        try {
            const data = await requestForm(`/projects/${projectId}/owner`, 'POST', {
                OwnerPartyID: partyId, OwnerBrandID: brandId,
            });
            if (!data.success) {
                setError(data.message || 'ذخیرهٔ مالکِ پروژه ناموفق بود.');
                return;
            }
            setOwner(data.owner ?? null);
            setEditing(false);
            setNotification({ open: true, type: 'success', message: data.message });
        } catch {
            setError('ارتباط با سرور برقرار نشد.');
        } finally {
            setSaving(false);
        }
    };

    const { token } = theme.useToken();

    return (
        <section aria-label="مالک پروژه" style={{
            padding: token.padding, marginBottom: token.margin,
            background: token.colorPrimaryBg, border: `1px solid ${token.colorPrimaryBorder}`,
            borderRadius: token.borderRadiusLG,
        }}>
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 12, marginBottom: 12 }}>
                <Text strong style={{ color: token.colorPrimaryText }}>مالک پروژه</Text>
                {canManage && !editing && <Button icon={<EditOutlined />} onClick={startEdit}>ویرایش مالک</Button>}
            </div>
            {editing ? (
                <Space direction="vertical" style={{ width: '100%' }} size={12}>
                    {error ? <Alert type="error" showIcon message={error} style={{ borderRadius: 8 }} /> : null}
                    {/* flex به‌جایِ Space تا در موبایل هر فیلد تا عرضِ صفحه کوچک شود (دسکتاپ همان 320/240px) */}
                    <div style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'flex-start', gap: 16 }}>
                        <div style={{ flex: '0 1 320px', minWidth: 0 }}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>طرف‌حساب</Text>
                            <PartyAutocomplete<number>
                                aria-label="طرف‌حساب مالک پروژه"
                                searchUrl={`/projects/${projectId}/contractors/search`}
                                selectedOptions={owner?.OwnerPartyID ? [{ value: owner.OwnerPartyID, label: owner.OwnerPartyName || `#${owner.OwnerPartyID}` }] : []}
                                virtual={false}
                                style={{ width: '100%' }}
                                placeholder="انتخاب نشده (پروژهٔ داخلی)"
                                value={partyId ?? undefined}
                                onChange={onPartyChange}
                            />
                        </div>
                        <div style={{ flex: '0 1 240px', minWidth: 0 }}>
                            <Text style={{ fontSize: 12, display: 'block', marginBottom: 4 }}>برند</Text>
                            <Select
                                allowClear
                                showSearch
                                optionFilterProp="label"
                                style={{ width: '100%' }}
                                placeholder="انتخابِ برند"
                                value={brandId ?? undefined}
                                onChange={(v) => setBrandId(v ?? null)}
                                loading={brandsLoading}
                                options={brandOptions}
                                notFoundContent={partyId === null ? 'برندی تعریف نشده است' : 'برایِ این طرف‌حساب برندی ثبت نشده است'}
                            />
                        </div>
                    </div>
                    <Space>
                        <Button type="primary" icon={<SaveOutlined />} loading={saving} onClick={handleSave}>ذخیره</Button>
                        <Button icon={<CloseOutlined />} disabled={saving} onClick={() => setEditing(false)}>انصراف</Button>
                    </Space>
                </Space>
            ) : (
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 16 }}>
                    <div style={{ flex: '1 1 200px', minWidth: 0, overflowWrap: 'anywhere' }}>
                        <Text type="secondary" style={{ display: 'block', marginBottom: 4 }}>طرف‌حساب</Text>
                        {owner?.OwnerPartyID
                            ? <a href={`/crm/parties/${owner.OwnerPartyID}?tab=interactions`}>{owner.OwnerPartyName || `#${owner.OwnerPartyID}`}</a>
                            : <Text>انتخاب نشده (پروژهٔ داخلی)</Text>}
                    </div>
                    <div style={{ flex: '1 1 150px', minWidth: 0, overflowWrap: 'anywhere' }}>
                        <Text type="secondary" style={{ display: 'block', marginBottom: 4 }}>برند</Text>
                        <Text>{owner?.OwnerBrandID ? owner.OwnerBrandName || `#${owner.OwnerBrandID}` : '—'}</Text>
                    </div>
                </div>
            )}

            <NotificationModal open={notification.open} type={notification.type} message={notification.message} onClose={() => setNotification((p) => ({ ...p, open: false }))} />
        </section>
    );
}
