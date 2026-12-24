import PreferenceTable from '../../../Components/PreferenceTable';
import { useEffect, useState } from 'react';
import { Card, Button, Descriptions, Tag, Typography, Empty, Pagination, Space } from 'antd';
import { router, usePage } from '@inertiajs/react';
import { TagsOutlined, EditOutlined, ApartmentOutlined, BankOutlined, UserOutlined } from '@ant-design/icons';
import type { ColumnsType } from 'antd/es/table';
import MainLayout from '../../../Layouts/MainLayout';
import PageHeader from '../../../Components/PageHeader';
import ChipTabs from '../../../Components/ChipTabs';
import NotificationModal, { NotificationType } from '../../../Components/NotificationModal';
import { STYLES } from '../../../theme';
import { toBool } from '../../../Utils/bool';
import { gregorianToJalaliDisplay } from '../../../Utils/jalali';
import BrandFormModal, { Brand } from './BrandFormModal';
import CrmDeleteButton from '../../../Components/Crm/CrmDeleteButton';
import ImageGalleryPreview from '../../../Components/ImageGalleryPreview';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, distinctOptions, filterHeaderCss, useColumnFilters } from '../../../Components/Crm/tableFilters';
import { compareGridValues } from '../../../Utils/gridSorting';
import { CooperationEndedTag } from '../../../Components/Crm/CooperationEnded';
import ListViewToggle, { useListViewMode } from '../../../Components/Crm/ListViewToggle';
import { GridThemeBoundary, GridThemeButton } from '../../../Components/GridTheme';

const { Link, Text } = Typography;

interface BrandDetail extends Brand {
    CreatedByName: string | null;
    ModifiedByName: string | null;
    Date_InsertFirst: string;
    Date_LastUpdate: string | null;
}

interface BrandParty {
    PartyID: number;
    PartyDisplayName: string;
    PartyNature: 'INDIVIDUAL' | 'LEGAL';
    PartyIsActive: boolean | number | string;
    ActiveRowCount: number | string;
    BrandPartyGroup: BrandPartyGroup;
    BrandLinkIsActive: boolean | number | string;
    CooperationEndedAt: string | null;
}

type BrandPartyGroup = 'SUPPLIER' | 'SALES_AGENT' | 'CUSTOMER' | 'OTHER';
type BrandPartyTab = 'parties' | BrandPartyGroup;
const groupLabels: Record<BrandPartyGroup, string> = {
    SUPPLIER: 'تأمین‌کنندگان', SALES_AGENT: 'نمایندگان فروش', CUSTOMER: 'مشتریان', OTHER: 'سایر طرف‌حساب‌ها',
};
const natureLabel = (row: BrandParty) => row.PartyNature === 'LEGAL' ? 'حقوقی' : 'حقیقی';
const statusLabel = (active: BrandParty['PartyIsActive']) => toBool(active) ? 'فعال' : 'غیرفعال';
const cooperationLabel = (row: BrandParty) => row.CooperationEndedAt ? 'قطع همکاری' : 'برقرار';

export default function CrmBrandShow() {
    const { brand: currentBrand, parties, canManage, canDelete = false, auth } = usePage().props as unknown as {
        brand: BrandDetail;
        parties: BrandParty[];
        canManage: boolean;
        canDelete?: boolean;
        auth?: { user?: { UserID?: number; id?: number } };
    };

    const [editOpen, setEditOpen] = useState(false);
    const [notification, setNotification] = useState<{ open: boolean; type: NotificationType; message: string }>({ open: false, type: 'success', message: '' });
    const [activeTab, setActiveTab] = useState<BrandPartyTab>('parties');
    const [page, setPage] = useState({ current: 1, pageSize: 20 });
    const [viewMode, setViewMode] = useListViewMode(`crm.brands.parties.viewMode:${auth?.user?.UserID ?? auth?.user?.id ?? 'local'}`, 'grid');

    const isActive = toBool(currentBrand.IsActive);

    // لوگو در هدر؛ خطایِ بارگذاری → آیکونِ پیش‌فرض (با تغییرِ LogoUrl بعد از ویرایش، دوباره تلاش می‌شود)
    const [logoFailed, setLogoFailed] = useState(false);
    const [logoPreview, setLogoPreview] = useState<number | null>(null);
    useEffect(() => setLogoFailed(false), [currentBrand.LogoUrl]);

    const groups = Object.keys(groupLabels) as BrandPartyGroup[];
    const allParties = parties || [];
    const tabDefs = [
        { key: 'parties' as const, label: 'همه طرف‌حساب‌ها', icon: <ApartmentOutlined />, count: new Set(allParties.map(row => Number(row.PartyID))).size },
        ...groups.map(key => ({ key, label: groupLabels[key], count: new Set(allParties.filter(row => row.BrandPartyGroup === key).map(row => Number(row.PartyID))).size })),
    ];
    const tabRows = activeTab === 'parties' ? allParties : allParties.filter(row => row.BrandPartyGroup === activeTab);
    const filters = useColumnFilters<BrandParty>(tabRows, {
        party: { get: row => row.PartyDisplayName, mode: 'text' },
        nature: { get: natureLabel, mode: 'exact' },
        relationship: { get: row => groupLabels[row.BrandPartyGroup], mode: 'exact' },
        partyStatus: { get: row => statusLabel(row.PartyIsActive), mode: 'exact' },
        linkStatus: { get: row => statusLabel(row.BrandLinkIsActive), mode: 'exact' },
        cooperation: { get: cooperationLabel, mode: 'exact' },
        rows: { get: row => row.ActiveRowCount, mode: 'text' },
    });
    const setTextFilter = (key: string, value: string) => {
        filters.setValue(key, value);
        setPage(current => ({ ...current, current: 1 }));
    };
    const filterSelect = (key: string, label: string, get: (row: BrandParty) => string) => <FilterHeader label={label}>
        <MultiSelectFilterInput label={label} value={filters.selections[key]} options={distinctOptions(allParties, get)}
            onChange={values => { filters.setSelection(key, values); setPage(current => ({ ...current, current: 1 })); }} />
    </FilterHeader>;


    const handleEditSuccess = (message: string) => {
        setEditOpen(false);
        setNotification({ open: true, type: 'success', message });
        router.reload({ only: ['brand'] });
    };

    const columns: ColumnsType<BrandParty> = [
        {
            title: <FilterHeader label="طرف‌حساب"><TextFilterInput value={filters.values.party} onChange={value => setTextFilter('party', value)} /></FilterHeader>,
            key: 'party',
            sorter: (a, b) => compareGridValues(a.PartyDisplayName, b.PartyDisplayName),
            render: (_, r) => <Link onClick={() => router.visit(`/crm/parties/${r.PartyID}`)}>{r.PartyDisplayName}</Link>,
        },
        {
            title: filterSelect('nature', 'ماهیت', natureLabel),
            key: 'nature',
            sorter: (a, b) => compareGridValues(natureLabel(a), natureLabel(b)),
            width: 100,
            render: (_, r) => {
                const isLegal = r.PartyNature === 'LEGAL';
                return (
                    <Tag color={isLegal ? 'geekblue' : 'purple'} style={{ borderRadius: 6 }} icon={isLegal ? <BankOutlined /> : <UserOutlined />}>
                        {isLegal ? 'حقوقی' : 'حقیقی'}
                    </Tag>
                );
            },
        },
        {
            title: filterSelect('partyStatus', 'وضعیتِ طرف‌حساب', row => statusLabel(row.PartyIsActive)),
            key: 'partyStatus',
            sorter: (a, b) => compareGridValues(statusLabel(a.PartyIsActive), statusLabel(b.PartyIsActive)),
            width: 130,
            align: 'center',
            render: (_, r) => (toBool(r.PartyIsActive) ? <Text>فعال</Text> : <Text type="secondary">غیرفعال</Text>),
        },
        {
            title: filterSelect('relationship', 'نوع ارتباط', row => groupLabels[row.BrandPartyGroup]),
            key: 'relationship',
            sorter: (a, b) => compareGridValues(groupLabels[a.BrandPartyGroup], groupLabels[b.BrandPartyGroup]),
            render: (_, row) => groupLabels[row.BrandPartyGroup],
        },
        {
            title: filterSelect('linkStatus', 'وضعیت ارتباط', row => statusLabel(row.BrandLinkIsActive)),
            key: 'linkStatus',
            sorter: (a, b) => compareGridValues(statusLabel(a.BrandLinkIsActive), statusLabel(b.BrandLinkIsActive)),
            render: (_, row) => <Tag color={toBool(row.BrandLinkIsActive) ? 'success' : 'default'}>{statusLabel(row.BrandLinkIsActive)}</Tag>,
        },
        {
            title: filterSelect('cooperation', 'وضعیت همکاری', cooperationLabel),
            key: 'cooperation',
            sorter: (a, b) => compareGridValues(cooperationLabel(a), cooperationLabel(b)),
            render: (_, row) => row.CooperationEndedAt ? <CooperationEndedTag at={row.CooperationEndedAt} /> : <Text>برقرار</Text>,
        },
        {
            title: <FilterHeader label="ردیف‌هایِ فعال"><TextFilterInput value={filters.values.rows} onChange={value => setTextFilter('rows', value)} /></FilterHeader>,
            key: 'rows',
            sorter: (a, b) => compareGridValues(Number(a.ActiveRowCount), Number(b.ActiveRowCount)),
            width: 120,
            align: 'center',
            render: (_, r) => <Text>{Number(r.ActiveRowCount) || 0}</Text>,
        },
    ];
    const pageRows = filters.filtered.slice((page.current - 1) * page.pageSize, page.current * page.pageSize);
    const pagination = { ...page, showSizeChanger: true, pageSizeOptions: [10, 20, 50, 100], showTotal: (total: number) => `${total} طرف‌حساب` };
    const clearFilters = <Button size="small" disabled={!filters.hasAny} onClick={() => {
        filters.clear();
        setPage(current => ({ ...current, current: 1 }));
    }}>پاک‌کردن فیلترها</Button>;
    const changeView = (mode: 'cards' | 'grid') => {
        setLogoPreview(null);
        setViewMode(mode);
    };

    return (
        <MainLayout>
            <style>{`${filterHeaderCss}
                .brand-show-logo {
                    display: inline-flex; align-items: center; justify-content: center; vertical-align: middle;
                    width: 96px; height: 44px; padding: 4px; border-radius: 8px; background: #fff; overflow: hidden;
                }
                .brand-show-logo img { max-width: 100%; max-height: 100%; object-fit: contain; display: block; }
                .brand-show-logo.is-zoomable { cursor: zoom-in; border: none; }
            `}</style>
            <PageHeader
                icon={
                    viewMode === 'cards' && currentBrand.LogoUrl && !logoFailed ? (
                        <button type="button" className="brand-show-logo is-zoomable" title="نمایشِ تصویرِ اصلی" aria-label="نمایشِ تصویرِ اصلیِ لوگو" onClick={() => setLogoPreview(0)}>
                            <img src={currentBrand.LogoUrl} alt={currentBrand.Name} onError={() => setLogoFailed(true)} />
                        </button>
                    ) : (
                        <TagsOutlined />
                    )
                }
                title={currentBrand.Name || '—'}
                subtitle="برند"
                backHref="/crm/brands-page"
                backLabel="بازگشت به برندها"
                tags={[{ label: isActive ? 'فعال' : 'غیرفعال' }]}
                actions={
                    canManage || canDelete ? (
                        <Space wrap>
                            {canManage ? (
                                <Button icon={<EditOutlined />} onClick={() => setEditOpen(true)}>
                                    ویرایشِ برند
                                </Button>
                            ) : null}
                            {canDelete ? (
                                <CrmDeleteButton
                                    entity="brand"
                                    id={currentBrand.BrandID}
                                    label="برند"
                                    text="حذف"
                                    size="middle"
                                    onDone={(ok, msg) => {
                                        if (ok) router.visit('/crm/brands-page');
                                        else setNotification({ open: true, type: 'error', message: msg });
                                    }}
                                />
                            ) : null}
                        </Space>
                    ) : undefined
                }
            />

            <Card style={{ marginBottom: 16, ...STYLES.card }}>
                <Descriptions column={{ xs: 1, sm: 2, md: 3 }} size="small">
                    <Descriptions.Item label="توضیحات" span={3}>{currentBrand.Description || '—'}</Descriptions.Item>
                    <Descriptions.Item label="ایجادکننده">
                        {currentBrand.CreatedByName || '—'} — {currentBrand.Date_InsertFirst ? gregorianToJalaliDisplay(currentBrand.Date_InsertFirst) : '—'}
                    </Descriptions.Item>
                    <Descriptions.Item label="آخرین ویرایش">
                        {currentBrand.Date_LastUpdate ? `${currentBrand.ModifiedByName || '—'} — ${gregorianToJalaliDisplay(currentBrand.Date_LastUpdate)}` : '—'}
                    </Descriptions.Item>
                </Descriptions>
            </Card>

            <ChipTabs items={tabDefs} activeKey={activeTab} onChange={key => { setActiveTab(key); setPage(current => ({ ...current, current: 1 })); }} />

            <div style={{ marginBlockEnd: 16 }}><ListViewToggle value={viewMode} onChange={changeView} /></div>
            <Card style={STYLES.card}>
                {viewMode === 'grid' ? (
                    <PreferenceTable gridKey="crm.brands.parties"
                        rowKey="PartyID"
                        columns={columns}
                        dataSource={filters.filtered}
                        toolbar={clearFilters}
                        onChange={pagination => setPage(current => ({ current: pagination.current ?? 1, pageSize: pagination.pageSize ?? current.pageSize }))}
                        pagination={pagination}
                        scroll={{ x: true }}
                        locale={{ emptyText: <Empty description="این برند به هیچ طرف‌حسابی مرتبط نیست" /> }}
                    />
                ) : (
                    <GridThemeBoundary>
                        <Space wrap style={{ marginBlockEnd: 12 }}>{clearFilters}<GridThemeButton /></Space>
                        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, marginBlockEnd: 16 }}>
                            {columns.map(column => <div key={column.key}>{typeof column.title === 'function' ? null : column.title}</div>)}
                        </div>
                        {pageRows.length ? (
                            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 260px), 1fr))', gap: 16 }}>
                                {pageRows.map(party => (
                                    <Card key={party.PartyID} size="small" title={
                                        <Link onClick={() => router.visit(`/crm/parties/${party.PartyID}`)}>{party.PartyDisplayName}</Link>
                                    }>
                                        <Space wrap style={{ marginBlockEnd: 8 }}><Tag>{groupLabels[party.BrandPartyGroup]}</Tag><Tag>{natureLabel(party)}</Tag></Space>
                                        <Descriptions column={1} size="small">
                                            <Descriptions.Item label="وضعیت طرف‌حساب">{statusLabel(party.PartyIsActive)}</Descriptions.Item>
                                            <Descriptions.Item label="وضعیت ارتباط">{statusLabel(party.BrandLinkIsActive)}</Descriptions.Item>
                                            <Descriptions.Item label="وضعیت همکاری">{party.CooperationEndedAt
                                                ? <CooperationEndedTag at={party.CooperationEndedAt} /> : 'برقرار'}</Descriptions.Item>
                                            <Descriptions.Item label="ردیف‌های فعال">{Number(party.ActiveRowCount) || 0}</Descriptions.Item>
                                        </Descriptions>
                                    </Card>
                                ))}
                            </div>
                        ) : <Empty description="طرف‌حسابی یافت نشد" />}
                        {filters.filtered.length > 0 && <Pagination {...pagination} total={filters.filtered.length}
                            onChange={(current, pageSize) => setPage({ current, pageSize })} style={{ marginBlockStart: 16 }} />}
                    </GridThemeBoundary>
                )}
            </Card>

            <BrandFormModal open={editOpen} onClose={() => setEditOpen(false)} editingBrand={currentBrand} onSuccess={handleEditSuccess} />

            <NotificationModal open={notification.open} type={notification.type} message={notification.message} onClose={() => setNotification((p) => ({ ...p, open: false }))} />
            {viewMode === 'cards' && currentBrand.LogoUrl && !logoFailed ? (
                <ImageGalleryPreview items={[{ src: currentBrand.LogoUrl, alt: currentBrand.Name }]} current={logoPreview} onChange={setLogoPreview} />
            ) : null}
        </MainLayout>
    );
}
