import PartyTabActions from '../../../Components/Crm/PartyTabActions';
import { Confirmation } from '../../../Components/Confirmation';
import PreferenceTable from '../../../Components/PreferenceTable';
import { useEffect, useMemo, useState } from 'react';
import { Button, Select, TreeSelect, InputNumber, Space, Tag, Typography, Alert, Empty, Tooltip, Switch, Modal, Form } from 'antd';
import { PlusOutlined, EditOutlined, CheckCircleOutlined, StopOutlined, TagsOutlined } from '@ant-design/icons';
import type { ColumnsType } from 'antd/es/table';
import { router } from '@inertiajs/react';
import dayjs from 'dayjs';
import { crmApi } from '../../../Components/Crm/crmApi';
import NotificationModal, { NotificationType } from '../../../Components/NotificationModal';
import PersianDateInput from '../../../Components/PersianDateInput';
import { ProductCategoryRow, toTreeSelectData } from '../../../Components/Crm/productCategoryTree';
import { toBool } from '../../../Utils/bool';
import { gregorianToJalaliDisplay } from '../../../Utils/jalali';
import { THEME } from '../../../theme';
import CrmDeleteButton from '../../../Components/Crm/CrmDeleteButton';
import type { BrandLink } from './CommercialBrandsPanel';

const { Text, Link } = Typography;

export interface BrandCategoryRow {
    PartyBrandCategoryID: number | string;
    PartyBrandID: number | string;
    PartyID: number | string;
    BrandID: number | string;
    ProductCategoryID: number | string | null;
    EntryDate: string | null;
    ExitDate: string | null;
    SharePercent: number | string;
    IsActive: boolean | number | string;
    BrandName: string;
    BrandIsActive: boolean | number | string;
    CategoryPath: string | null;
    CategoryIsActive: boolean | number | string | null;
}

interface BrandCategoriesPanelProps {
    commercialBrands: BrandLink[];
    existingBrandsOnly?: boolean;
    partyId: number;
    items: BrandCategoryRow[];
    canManage: boolean;
    /** دسترسیِ CRM_DELETE */
    canDelete?: boolean;
    /** بعد از هر تغییر — ارتباطِ داخلیِ Party↔Brand هم ممکن است ساخته/فعال شده باشد */
    onChanged: () => void;
}

interface Draft {
    productCategoryId: number | null;
    brandId: number | null;
    sharePercent: number;
    entryDate: string | null;
    exitDate: string | null;
    isActive: boolean;
}

const emptyDraft = (): Draft => ({ productCategoryId: null, brandId: null, sharePercent: 0, entryDate: null, exitDate: null, isActive: true });

const day = (v: string | null) => (v ? v.slice(0, 10) : null);

/** ردیفِ فعالِ دارایِ دسته که امروز داخلِ بازه‌اش است (EntryDate خالی = از ابتدا، ExitDate خالی = بدونِ پایان). */
const coversToday = (r: BrandCategoryRow, today: string) =>
    toBool(r.IsActive) && r.ProductCategoryID !== null && (!r.EntryDate || day(r.EntryDate)! <= today) && (!r.ExitDate || day(r.ExitDate)! >= today);

/**
 * تعریفِ برند برایِ طرف‌حساب — تنها محلِ ثبت/ویرایشِ ارتباطِ برند با طرف‌حساب و دسته/سهم/تاریخ‌ها.
 * برند اجباری؛ دسته و تاریخ‌ها اختیاری؛ درصد پیش‌فرض ۰. هر ردیفِ گرید کامل قابلِ ویرایش است.
 * یکتاییِ فعال (Party+Brand+Category) و سقفِ ۱۰۰٪ (فقط ردیف‌هایِ دارایِ دسته) مرجعشان SP است؛ پیامِ آن نمایش داده می‌شود.
 */
export default function BrandCategoriesPanel({ partyId, items, canManage, canDelete = false, onChanged, commercialBrands, existingBrandsOnly = false }: BrandCategoriesPanelProps) {
    const [creating, setCreating] = useState(false);
    const [draft, setDraft] = useState<Draft>(emptyDraft());
    const [editingId, setEditingId] = useState<number | null>(null);
    const [editDraft, setEditDraft] = useState<Draft>(emptyDraft());
    const [categories, setCategories] = useState<ProductCategoryRow[]>([]);
    const [allActiveBrands, setActiveBrands] = useState<{ value: number; label: string }[]>([]);
    const activeBrands = existingBrandsOnly ? allActiveBrands.filter(brand => commercialBrands.some(link => Number(link.BrandID) === brand.value)) : allActiveBrands;
    const [saving, setSaving] = useState(false);
    const [togglingId, setTogglingId] = useState<number | null>(null);
    const [error, setError] = useState<string | null>(null);
    const [rowError, setRowError] = useState<string | null>(null);
    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({ open: false, type: 'success', message: '' });

    const today = dayjs().format('YYYY-MM-DD');
    const notify = (type: NotificationType, message: string) => setNotification({ open: true, type, message });

    useEffect(() => {
        if (!canManage) return;
        (async () => {
            const [cats, brands] = await Promise.all([crmApi('/crm/product-categories-list'), crmApi('/crm/brands?isActive=1')]);
            if (cats.ok && cats.success) setCategories(cats.items || []);
            if (brands.ok && brands.success) setActiveBrands(brands.items.map((brand: { BrandID: number; Name: string }) => ({ value: Number(brand.BrandID), label: brand.Name })));
        })();
    }, [canManage, partyId]);

    /** گزینه‌هایِ برند: برندهایِ فعال + برندِ فعلیِ ردیف (اگر غیرفعال شده) تا مقدارِ فعلی از دست نرود */
    const brandOptionsFor = (currentId: number | null, currentName?: string) =>
        currentId !== null && !activeBrands.some((b) => b.value === currentId)
            ? [...activeBrands, { value: currentId, label: `${currentName ?? currentId} (غیرفعال)` }]
            : activeBrands;

    const summary = useMemo(() => {
        const map = new Map<string, number>();
        (items || []).forEach((r) => {
            if (coversToday(r, today)) map.set(r.CategoryPath || '', (map.get(r.CategoryPath || '') || 0) + Number(r.SharePercent));
        });
        return Array.from(map, ([path, total]) => ({ path, total })).sort((a, b) => a.path.localeCompare(b.path, 'fa'));
    }, [items, today]);

    const validate = (d: Draft) => {
        if (!d.brandId) return 'برند الزامی است.';
        if (d.sharePercent === null || d.sharePercent === undefined || d.sharePercent < 0 || d.sharePercent > 100) return 'درصد باید بین ۰ تا ۱۰۰ باشد.';
        if (d.entryDate && d.exitDate && d.exitDate < d.entryDate) return 'تاریخِ خروج نمی‌تواند قبل از تاریخِ ورود باشد.';
        return null;
    };

    const payload = (d: Draft, id: number | null) => ({
        partyBrandCategoryId: id ?? undefined,
        partyId: id ? undefined : partyId,
        productCategoryId: d.productCategoryId ?? undefined,
        brandId: d.brandId,
        sharePercent: d.sharePercent ?? 0,
        entryDate: d.entryDate ?? undefined,
        exitDate: d.exitDate ?? undefined,
    });

    const handleCreate = async () => {
        const v = validate(draft);
        if (v) return setError(v);
        setSaving(true);
        setError(null);
        const res = await crmApi('/crm/party-brand-categories', 'POST', payload(draft, null));
        setSaving(false);
        if (!res.ok || !res.success) return setError(res.message);
        setDraft(emptyDraft());
        setCreating(false);
        notify('success', res.message);
        onChanged();
    };

    const startEdit = (r: BrandCategoryRow) => {
        setEditingId(Number(r.PartyBrandCategoryID));
        setEditDraft({
            productCategoryId: r.ProductCategoryID === null ? null : Number(r.ProductCategoryID),
            brandId: Number(r.BrandID),
            sharePercent: Number(r.SharePercent),
            entryDate: day(r.EntryDate),
            exitDate: day(r.ExitDate),
            isActive: toBool(r.IsActive),
        });
        setRowError(null);
    };

    const toggle = (id: number) => crmApi(`/crm/party-brand-categories/${id}/toggle`, 'POST');

    /**
     * ذخیرهٔ ویرایشِ ردیف. ترتیب با وضعیت: اگر ردیف غیرفعال می‌شود اول غیرفعال و بعد ذخیره (ردیفِ غیرفعال
     * بدونِ سقف ذخیره می‌شود)؛ اگر فعال می‌شود اول ذخیره و بعد فعال‌سازی (که همهٔ قواعد را دوباره اجرا می‌کند).
     */
    const saveEdit = async (r: BrandCategoryRow) => {
        const v = validate(editDraft);
        if (v) return setRowError(v);
        const id = Number(r.PartyBrandCategoryID);
        const wasActive = toBool(r.IsActive);
        setSaving(true);
        setRowError(null);

        if (wasActive && !editDraft.isActive) {
            const t = await toggle(id);
            if (!t.ok || !t.success) { setSaving(false); return setRowError(t.message); }
        }
        const res = await crmApi('/crm/party-brand-categories', 'POST', payload(editDraft, id));
        if (!res.ok || !res.success) {
            setSaving(false);
            setRowError(res.message);
            if (wasActive && !editDraft.isActive) onChanged(); // غیرفعال‌سازی انجام شده بود
            return;
        }
        if (!wasActive && editDraft.isActive) {
            const t = await toggle(id);
            if (!t.ok || !t.success) {
                setSaving(false);
                setRowError(`مقادیر ذخیره شد، اما فعال‌سازی انجام نشد: ${t.message}`);
                onChanged();
                return;
            }
        }
        setSaving(false);
        setEditingId(null);
        notify('success', res.message);
        onChanged();
    };

    const handleToggle = async (r: BrandCategoryRow) => {
        setTogglingId(Number(r.PartyBrandCategoryID));
        const res = await toggle(Number(r.PartyBrandCategoryID));
        setTogglingId(null);
        notify(res.ok && res.success ? 'success' : 'error', res.message);
        if (res.ok && res.success) onChanged();
    };

    const categoryTree = (currentId: number | null) => toTreeSelectData(categories, undefined, currentId);

    const editingRow = items.find((r) => Number(r.PartyBrandCategoryID) === editingId);
    const formOpen = creating || editingId !== null;
    const formDraft = editingId === null ? draft : editDraft;
    const updateDraft = (values: Partial<Draft>) => {
        if (editingId === null) setDraft((current) => ({ ...current, ...values }));
        else setEditDraft((current) => ({ ...current, ...values }));
    };
    const closeForm = () => {
        if (saving) return;
        setCreating(false);
        setEditingId(null);
        setError(null);
        setRowError(null);
    };

    const columns: ColumnsType<BrandCategoryRow> = [
        {
            title: 'دسته‌بندی محصول',
            key: 'category',
            render: (_, r) => r.CategoryPath ? (
                <Space size={4}>
                    <Text>{r.CategoryPath}</Text>
                    {r.CategoryIsActive !== null && !toBool(r.CategoryIsActive) && <Tag>غیرفعال</Tag>}
                </Space>
            ) : <Text type="secondary">بدونِ دسته‌بندی</Text>,
        },
        {
            title: 'برند',
            key: 'brand',
            width: 180,
            render: (_, r) => (
                <Space size={4}>
                    <Link onClick={() => router.visit(`/crm/brands/${r.BrandID}`)}>{r.BrandName}</Link>
                    {!toBool(r.BrandIsActive) && <Tag>غیرفعال</Tag>}
                </Space>
            ),
        },
        {
            title: 'درصد سهم', key: 'percent', width: 100, align: 'right',
            render: (_, r) => <Text strong>{Number(r.SharePercent)}٪</Text>,
        },
        {
            title: 'تاریخ ورود', key: 'entry', width: 125,
            render: (_, r) => r.EntryDate ? gregorianToJalaliDisplay(day(r.EntryDate)!) : <Text type="secondary">از ابتدا</Text>,
        },
        {
            title: 'تاریخ خروج', key: 'exit', width: 125,
            render: (_, r) => r.ExitDate ? gregorianToJalaliDisplay(day(r.ExitDate)!) : <Text type="secondary">ادامه‌دار</Text>,
        },
        {
            title: 'وضعیت', key: 'status', width: 100, align: 'center',
            render: (_, r) => {
                const active = toBool(r.IsActive);
                return <Tag icon={active ? <CheckCircleOutlined /> : <StopOutlined />} color={active ? 'success' : 'default'}>
                    {active ? 'فعال' : 'غیرفعال'}
                </Tag>;
            },
        },
        {
            title: 'عملیات', key: 'actions', width: 120, align: 'center',
            render: (_, r) => {
                if (!canManage) return canDelete ? <CrmDeleteButton entity="party-brand-category" id={r.PartyBrandCategoryID} label="ردیفِ برند" onDone={(ok, msg) => { notify(ok ? 'success' : 'error', msg); if (ok) onChanged(); }} /> : null;
                const active = toBool(r.IsActive);
                const inactiveCustomerBrand = commercialBrands.some(brand => Number(brand.PartyBrandID) === Number(r.PartyBrandID) && brand.CommercialRelationship === 'CUSTOMER' && !toBool(brand.IsActive));
                return (
                    <Space size={0}>
                        <Tooltip title="ویرایش">
                            <Button type="text" size="small" disabled={formOpen || inactiveCustomerBrand} icon={<EditOutlined />} style={{ color: THEME.info }} onClick={() => startEdit(r)} />
                        </Tooltip>
                        <Confirmation title={active ? 'غیرفعال‌کردنِ ردیف' : 'فعال‌کردنِ ردیف'} onConfirm={() => handleToggle(r)} okText="بله" cancelText="خیر" disabled={formOpen || inactiveCustomerBrand}>
                            <Button
                                type="text"
                                size="small"
                                disabled={formOpen || inactiveCustomerBrand}
                                danger={active}
                                loading={togglingId === Number(r.PartyBrandCategoryID)}
                                icon={active ? <StopOutlined /> : <CheckCircleOutlined />}
                            />
                        </Confirmation>
                        {canDelete ? <CrmDeleteButton entity="party-brand-category" id={r.PartyBrandCategoryID} label="ردیفِ برند" onDone={(ok, msg) => { notify(ok ? 'success' : 'error', msg); if (ok) onChanged(); }} /> : null}
                    </Space>
                );
            },
        },
    ];

    return (
        <div>
            <div style={{ marginBottom: 10 }}>
                <Space size={6}>
                    <TagsOutlined style={{ color: THEME.primary }} />
                    <Text strong>اطلاعات تحلیلی برندها</Text>
                </Space>
                {canManage && <PartyTabActions style={{ marginTop: 8 }}>
                    <Button type="primary" icon={<PlusOutlined />} disabled={formOpen || (existingBrandsOnly && !activeBrands.length)} onClick={() => {
                        setDraft(emptyDraft());
                        setError(null);
                        setCreating(true);
                    }}>افزودن اطلاعات تحلیلی</Button>
                </PartyTabActions>}
            </div>
            <Text type="secondary" style={{ display: 'block', marginBottom: 10 }}>دسته‌بندی، سهم بازار و سوابق همکاری برند{existingBrandsOnly && !activeBrands.length ? " — ابتدا ارتباط برند را در بخش بالا ثبت کنید." : ""}</Text>

            {summary.length ? (
                <Space wrap size={[8, 8]} style={{ marginBottom: 12 }}>
                    {summary.map((s) => (
                        <Tag key={s.path} color={s.total >= 100 ? 'green' : 'blue'} style={{ borderRadius: 6 }}>
                            {s.path}: امروز {Number(s.total.toFixed(2))}٪ — باقی‌مانده {Number(Math.max(0, 100 - s.total).toFixed(2))}٪
                        </Tag>
                    ))}
                </Space>
            ) : null}

            <PreferenceTable gridKey="crm.parties.brand-categories"
                rowKey="PartyBrandCategoryID"
                size="small"
                columns={columns}
                dataSource={items || []}
                pagination={false}
                scroll={{ x: 900 }}
                locale={{ emptyText: <Empty description="هنوز برندی برایِ این طرف‌حساب تعریف نشده است" /> }}
            />

            <Modal title={editingId === null ? 'افزودن اطلاعات تحلیلی برند' : 'ویرایش اطلاعات تحلیلی برند'}
                open={formOpen} onCancel={closeForm} confirmLoading={saving} okText="ذخیره" cancelText="انصراف"
                onOk={() => { if (editingRow) void saveEdit(editingRow); else if (creating) void handleCreate(); }}
                okButtonProps={{ disabled: !formDraft.brandId || (!creating && !editingRow) }}>
                {(editingId === null ? error : rowError) && <Alert type="error" showIcon message={editingId === null ? error : rowError} style={{ marginBottom: 12 }} />}
                <Form layout="vertical" disabled={saving}>
                    <Form.Item label="برند" required>
                        <Select showSearch optionFilterProp="label" placeholder="انتخاب برند" value={formDraft.brandId ?? undefined}
                            options={editingRow ? brandOptionsFor(Number(editingRow.BrandID), editingRow.BrandName) : activeBrands}
                            onChange={(brandId) => updateDraft({ brandId })} />
                    </Form.Item>
                    <Form.Item label="دسته‌بندی محصول (اختیاری)">
                        <TreeSelect allowClear showSearch treeDefaultExpandAll treeNodeFilterProp="title" placeholder="بدون دسته‌بندی"
                            value={formDraft.productCategoryId ?? undefined}
                            treeData={categoryTree(editingRow?.ProductCategoryID == null ? null : Number(editingRow.ProductCategoryID))}
                            onChange={(value) => updateDraft({ productCategoryId: value ?? null })} />
                    </Form.Item>
                    <Form.Item label="درصد سهم">
                        <InputNumber style={{ width: '100%' }} min={0} max={100} step={0.5} precision={2} addonAfter="٪"
                            value={formDraft.sharePercent} onChange={(value) => updateDraft({ sharePercent: value ?? 0 })} />
                    </Form.Item>
                    <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 12 }}>
                        <Form.Item label="تاریخ ورود (اختیاری)">
                            <PersianDateInput value={formDraft.entryDate} onChange={(entryDate) => updateDraft({ entryDate })} />
                        </Form.Item>
                        <Form.Item label="تاریخ خروج (اختیاری)">
                            <PersianDateInput value={formDraft.exitDate} onChange={(exitDate) => updateDraft({ exitDate })} />
                        </Form.Item>
                    </div>
                    {editingRow && <Form.Item label="وضعیت ردیف تحلیلی">
                        <Switch checked={formDraft.isActive} checkedChildren="فعال" unCheckedChildren="غیرفعال" onChange={(isActive) => updateDraft({ isActive })} />
                    </Form.Item>}
                    <Text type="secondary">تاریخ خالی یعنی از ابتدا یا ادامه‌دار. مجموع درصد ردیف‌های فعال هم‌زمان در هر دسته‌بندی حداکثر ۱۰۰٪ است.</Text>
                </Form>
            </Modal>

            <NotificationModal open={notification.open} type={notification.type} message={notification.message} onClose={() => setNotification((p) => ({ ...p, open: false }))} />
        </div>
    );
}
