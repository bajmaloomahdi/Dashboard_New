import { useState } from 'react';
import { router, usePage } from '@inertiajs/react';
import { Button, Card } from 'antd';
import { EnvironmentOutlined, GlobalOutlined, BankOutlined, CompassOutlined, HomeOutlined, TeamOutlined } from '@ant-design/icons';
import MainLayout from '../../../Layouts/MainLayout';
import PageHeader from '../../../Components/PageHeader';
import ChipTabs from '../../../Components/ChipTabs';
import MasterDataManager, { MasterDataRow } from '../../../Components/Crm/MasterDataManager';
import { STYLES } from '../../../theme';
import MappingGrid from '../../../Components/GeoMap/MappingGrid';

interface PageProps {
    provinces: (MasterDataRow & { ProvinceID: number; Population: number | string | null })[];
    counties: (MasterDataRow & { CountyID: number; ProvinceID: number; ProvinceName: string; Population: number | string | null })[];
    cities: (MasterDataRow & { CityID: number; CountyID: number; CountyName: string; ProvinceID: number; ProvinceName: string; Population: number | string | null })[];
    neighborhoods: (MasterDataRow & { NeighborhoodID: number; CityID: number; CityName: string; CountyID: number; CountyName: string })[];
    municipalZones: MasterDataRow[];
    canManage: boolean;
    canManageMap?: boolean;
    canViewMap?: boolean;
    canDelete?: boolean;
}

type TabKey = 'provinces' | 'counties' | 'cities' | 'neighborhoods' | 'municipalZones' | 'map';

/**
 * جغرافیایِ آدرس: استان → شهرستان → شهر → محله + منطقهٔ شهرداری (کاملاً مستقل).
 * فرمِ هر سطح فقط والدِ مستقیمِ خودش را می‌پرسد؛ سطحِ بالاتر فقط در نوارِ فیلترِ گرید است.
 */
export default function CrmGeographyPage() {
    const { provinces, counties, cities, neighborhoods, municipalZones, canManage, canManageMap, canViewMap, canDelete = false } = usePage().props as unknown as PageProps;
    const [activeTab, setActiveTab] = useState<TabKey>('provinces');
    const [mapCounts, setMapCounts] = useState<{ provinces: number; counties: number; cities: number }>();
    const [population, setPopulation] = useState<number>();
    const showsPopulation = activeTab === 'provinces' || activeTab === 'counties' || activeTab === 'cities';

    const tabDefs = [
        { key: 'provinces' as const, label: 'استان', icon: <GlobalOutlined />, count: mapCounts?.provinces ?? (provinces || []).length },
        { key: 'counties' as const, label: 'شهرستان', icon: <EnvironmentOutlined />, count: mapCounts?.counties ?? (counties || []).length },
        { key: 'cities' as const, label: 'شهر', icon: <BankOutlined />, count: mapCounts?.cities ?? (cities || []).length },
        { key: 'neighborhoods' as const, label: 'محله', icon: <HomeOutlined />, count: (neighborhoods || []).length },
        { key: 'municipalZones' as const, label: 'منطقهٔ شهرداری', icon: <CompassOutlined />, count: (municipalZones || []).length },
        ...(canManageMap ? [{ key: 'map' as const, label: 'اتصال به نقشه', icon: <EnvironmentOutlined /> }] : []),
    ];

    return (
        <MainLayout>
            <PageHeader
                icon={<EnvironmentOutlined />}
                title="جغرافیایِ آدرس"
                subtitle="استان → شهرستان → شهر → محله + منطقهٔ شهرداری — Master Dataهایِ «مخاطبین و ارتباطات»"
                stats={showsPopulation ? [{
                    icon: <TeamOutlined />,
                    label: 'جمعیت کل',
                    value: <span aria-live="polite">{population === undefined ? '—' : population.toLocaleString('fa-IR')}</span>,
                }] : undefined}
                backHref={canManage ? '/crm/classification' : undefined}
                backLabel="بازگشت"
                actions={canViewMap && <Button icon={<EnvironmentOutlined />}
                    onClick={() => router.visit('/geo-map?view=interactive')}>نقشه تعاملی</Button>}
            />

            <ChipTabs items={tabDefs} activeKey={activeTab} onChange={tab => { if (tab !== activeTab) { setPopulation(undefined); setActiveTab(tab); } }} />

            {activeTab === 'map' && canManageMap && <MappingGrid onCounts={setMapCounts} />}

            {activeTab === 'provinces' && (
                <Card style={STYLES.card}>
                    <MasterDataManager
                        idField="ProvinceID"
                        items={provinces || []}
                        apiBase="/crm/geography/provinces"
                        canManage={canManage}
                        canDelete={canDelete}
                        deleteEntity="province"
                        entityLabel="استان"
                        namePlaceholder="تهران"
                        onFilteredPopulationChange={setPopulation}
                        numberField={{ dataIndex: 'Population', title: 'جمعیت (جمعِ شهرستان‌ها)' }}
                    />
                </Card>
            )}

            {activeTab === 'counties' && (
                <Card style={STYLES.card}>
                    <MasterDataManager
                        idField="CountyID"
                        items={counties || []}
                        apiBase="/crm/geography/counties"
                        canManage={canManage}
                        canDelete={canDelete}
                        deleteEntity="county"
                        entityLabel="شهرستان"
                        namePlaceholder="شمیرانات"
                        onFilteredPopulationChange={setPopulation}
                        numberField={{ dataIndex: 'Population', title: 'جمعیت (جمعِ شهرها)' }}
                        parentSelect={{
                            label: 'استان',
                            paramName: 'provinceId',
                            idField: 'ProvinceID',
                            apiBase: '/crm/geography/provinces',
                            displayColumn: { title: 'استان', dataIndex: 'ProvinceName' },
                        }}
                    />
                </Card>
            )}

            {activeTab === 'cities' && (
                <Card style={STYLES.card}>
                    <MasterDataManager
                        idField="CityID"
                        items={cities || []}
                        apiBase="/crm/geography/cities"
                        canManage={canManage}
                        canDelete={canDelete}
                        deleteEntity="city"
                        entityLabel="شهر"
                        namePlaceholder="تجریش"
                        onFilteredPopulationChange={setPopulation}
                        numberField={{ dataIndex: 'Population', title: 'جمعیت', editable: true, paramName: 'population' }}
                        parentSelect={{
                            label: 'شهرستان',
                            paramName: 'countyId',
                            idField: 'CountyID',
                            apiBase: '/crm/geography/counties',
                            displayColumn: { title: 'شهرستان', dataIndex: 'CountyName' },
                            optionContextField: 'ProvinceName',
                        }}
                        grandParentSelect={{
                            label: 'استان',
                            apiBase: '/crm/geography/provinces',
                            idField: 'ProvinceID',
                            displayColumn: { title: 'استان', dataIndex: 'ProvinceName' },
                        }}
                    />
                </Card>
            )}

            {activeTab === 'neighborhoods' && (
                <Card style={STYLES.card}>
                    <MasterDataManager
                        idField="NeighborhoodID"
                        items={neighborhoods || []}
                        apiBase="/crm/geography/neighborhoods"
                        canManage={canManage}
                        canDelete={canDelete}
                        deleteEntity="neighborhood"
                        entityLabel="محله"
                        namePlaceholder="ونک"
                        parentSelect={{
                            label: 'شهر',
                            paramName: 'cityId',
                            idField: 'CityID',
                            apiBase: '/crm/geography/cities',
                            displayColumn: { title: 'شهر', dataIndex: 'CityName' },
                            optionContextField: 'CountyName',
                        }}
                        grandParentSelect={{
                            label: 'شهرستان',
                            apiBase: '/crm/geography/counties',
                            idField: 'CountyID',
                            displayColumn: { title: 'شهرستان', dataIndex: 'CountyName' },
                        }}
                    />
                </Card>
            )}

            {activeTab === 'municipalZones' && (
                <Card style={STYLES.card}>
                    <MasterDataManager
                        idField="MunicipalZoneID"
                        items={municipalZones || []}
                        apiBase="/crm/geography/municipal-zones"
                        canManage={canManage}
                        canDelete={canDelete}
                        deleteEntity="municipal-zone"
                        entityLabel="منطقهٔ شهرداری"
                        namePlaceholder="منطقهٔ ۱"
                    />
                </Card>
            )}
        </MainLayout>
    );
}
