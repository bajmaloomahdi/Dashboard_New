import { AimOutlined, LeftOutlined, MoonOutlined, SettingOutlined, SunOutlined } from '@ant-design/icons';
import { Head } from '@inertiajs/react';
import { Alert, Breadcrumb, Button, Checkbox, ConfigProvider, Empty, Select, Space, Spin, Tag, theme } from 'antd';
import Table from '../../Components/GridTable';
import { lazy, Suspense, useEffect, useMemo, useState } from 'react';
import type { Region, RegionCollection } from '../../Components/GeoMap/RegionMap';
import { MetricGroup, useMapStatistics } from '../../Components/GeoMap/mapStatistics';
import type { Area } from '../../Components/GeoMap/mapStatistics';
import MainLayout from '../../Layouts/MainLayout';
import './geo-map.css';

export const geoMapAssets = '/geo-map-assets/irn-ocha-v01';
const RegionMap = lazy(() => import('../../Components/GeoMap/RegionMap'));
const empty: RegionCollection = { type: 'FeatureCollection', features: [] };
const digits = new Intl.NumberFormat('fa-IR');

export default function GeographyMap() {
    const [provinces, setProvinces] = useState<RegionCollection>();
    const [countyData, setCountyData] = useState<{ parent: string; regions: RegionCollection }>();
    const [province, setProvince] = useState<Region>();
    const [county, setCounty] = useState<Region>();
    const [cityId, setCityId] = useState<number>();
    const [settings, setSettings] = useState(true);
    const [details, setDetails] = useState(true);
    const [dark, setDark] = useState(false);
    const [failure, setFailure] = useState('');
    const [retry, setRetry] = useState(0);
    const [reset, setReset] = useState(0);

    useEffect(() => {
        if (provinces) return;
        const controller = new AbortController();
        fetch(geoMapAssets + '/iran.geojson', { signal: controller.signal })
            .then((response) => { if (!response.ok) throw Error(); return response.json(); })
            .then(setProvinces)
            .catch(() => { if (!controller.signal.aborted) setFailure('دریافت مرزهای استان‌ها انجام نشد.'); });
        return () => controller.abort();
    }, [provinces, retry]);

    useEffect(() => {
        if (!province) return;
        const controller = new AbortController();
        const id = province.id;
        fetch(geoMapAssets + '/counties/' + encodeURIComponent(id) + '.geojson', { signal: controller.signal })
            .then((response) => { if (!response.ok) throw Error(); return response.json(); })
            .then((regions) => { if (!controller.signal.aborted) setCountyData({ parent: id, regions }); })
            .catch(() => { if (!controller.signal.aborted) setFailure('دریافت مرزهای شهرستان‌ها انجام نشد.'); });
        return () => controller.abort();
    }, [province, retry]);

    const counties = countyData?.parent === province?.id ? countyData?.regions : undefined;
    const current = county ?? province;
    const regions = province && counties ? counties : province ? empty : provinces ?? empty;
    const loading = !provinces || (!!province && !counties);
    const stats = useMapStatistics(province?.id, county?.id);
    const { areas, indicators } = stats;
    const currentStats = current && areas.get(current.id);
    const cityStats = county && cityId ? areas.get('city:' + cityId) : undefined;
    const pins = useMemo(() => (stats.points ?? []).map(point => {
        const area = areas.get('city:' + point.id);
        return { ...point, details: area ? indicators.map(indicator => indicator.name + ' · ' + indicator.value(area)) : [] };
    }), [stats.points, areas, indicators]);
    const cities = useMemo(() => [...areas.values()].filter(area => area.level === 3), [areas]);
    const mapIndicators = useMemo(() => {
        const values: Record<string, string[]> = {};
        if (!indicators.length) return values;
        for (const [id, area] of areas) {
            if (area.level !== 3) values[id] = area.linked
                ? indicators.map(metric => metric.name + ' · ' + metric.value(area))
                : ['متصل‌نشده'];
        }
        return values;
    }, [areas, indicators]);

    function openProvince(region?: Region) {
        setFailure('');
        setCounty(undefined);
        setCityId(undefined);
        setProvince(region);
        if (!region) setReset((value) => value + 1);
    }

    function selectRegion(region: Region) {
        if (province) { setCounty(region); setCityId(undefined); }
        else openProvince(region);
        setDetails(true);
    }

    return <MainLayout>
        <Head title="نقشه تعاملی" />
        <ConfigProvider direction="rtl" theme={{ algorithm: dark ? theme.darkAlgorithm : theme.defaultAlgorithm }}>
            <div className={'geo-map-page' + (dark ? ' geo-map-dark' : '')} dir="rtl">
                <header className="geo-map-header">
                    <div><h1>نقشه تعاملی</h1><Breadcrumb separator={<LeftOutlined />} items={[
                        { title: <Button type="link" onClick={() => openProvince()}>ایران</Button> },
                        ...(province ? [{ title: <Button type="link" onClick={() => setCounty(undefined)}>{province.properties.name}</Button> }] : []),
                        ...(county ? [{ title: county.properties.name }] : []),
                    ]} /></div>
                    <Space wrap>
                        <Button icon={<SettingOutlined />} aria-pressed={settings} onClick={() => setSettings(!settings)}>تنظیمات</Button>
                        <Button aria-pressed={details} onClick={() => setDetails(!details)}>جزئیات</Button>
                        <Button icon={dark ? <SunOutlined /> : <MoonOutlined />} aria-label={dark ? 'حالت روشن' : 'حالت تاریک'}
                            onClick={() => setDark(!dark)} />
                    </Space>
                </header>
                <div className="geo-map-layout">
                    {settings && <aside className="geo-map-panel geo-map-settings" aria-label="تنظیمات نمایش">
                        <h2>تنظیمات نمایش</h2>
                        <label htmlFor="geo-province-search">جست‌وجوی استان</label>
                        <Select id="geo-province-search" showSearch optionFilterProp="label" allowClear placeholder="نام استان"
                            value={province?.id} options={provinces?.features.map((item) => ({ value: item.id, label: item.properties.name }))}
                            onChange={(id) => openProvince(provinces?.features.find((item) => item.id === id))} />
                        {province && <><label htmlFor="geo-county-search">جست‌وجوی شهرستان</label>
                            <Select id="geo-county-search" showSearch optionFilterProp="label" allowClear loading={loading}
                                placeholder="نام شهرستان" value={county?.id}
                                options={counties?.features.map((item) => ({ value: item.id, label: item.properties.name }))}
                                onChange={(id) => { setCityId(undefined); setCounty(counties?.features.find((item) => item.id === id)); }} /></>}
                        {stats.optionsError && <Alert type="warning" message={stats.optionsError} />}
                        {stats.options && <>
                            <Checkbox checked={stats.population} onChange={event => stats.setPopulation(event.target.checked)}>جمعیت</Checkbox>
                            {stats.options.canViewBusinessMetrics && <>
                                <MetricGroup label="انواع طرف‌حساب" options={stats.options.types} selected={stats.types} onChange={stats.setTypes} />
                                <MetricGroup label="برندها" options={stats.options.brands} selected={stats.brands} onChange={stats.setBrands} />
                            </>}
                        </>}
                    </aside>}
                    <section className="geo-map-frame" aria-label="نمای نقشه">
                        <Suspense fallback={<div className="geo-map-canvas" aria-busy="true" />}>
                            <RegionMap reset={reset} regions={regions} focused={current} onSelect={selectRegion} dark={dark}
                                indicators={mapIndicators} pins={pins} onPin={id => { setCityId(id); setDetails(true); }} />
                        </Suspense>
                        <div className="geo-map-actions">
                            <Button icon={<AimOutlined />} onClick={() => openProvince()}>نمای ایران</Button>
                            {current && <Button onClick={() => county ? setCounty(undefined) : openProvince()}>سطح قبل</Button>}
                        </div>
                        {loading && !failure && <div className="geo-map-status"><Spin /> دریافت مرزها</div>}
                        {failure && <div className="geo-map-status"><Alert type="error" message={failure}
                            action={<Button onClick={() => { setFailure(''); setRetry((value) => value + 1); }}>تلاش دوباره</Button>} /></div>}
                        <a className="geo-map-attribution" href="https://data.humdata.org/dataset/cod-ab-irn" target="_blank" rel="noreferrer">
                            مرزها از OCHA / HDX · CC BY 3.0 IGO
                        </a>
                    </section>
                    {details && <aside className="geo-map-panel geo-map-details" aria-label="جزئیات محدوده">
                        <h2>جزئیات محدوده</h2>
                        <strong>{current?.properties.name ?? 'ایران'}</strong>
                        {cityStats && <section aria-label="جزئیات شهر">
                            <strong>{cityStats.name}</strong>
                            {indicators.map(metric => <div key={metric.key} className="geo-map-indicator"><span>{metric.name}</span><strong>{metric.value(cityStats)}</strong></div>)}
                        </section>}
                        {current && <Tag>کد مرزی <bdi>{current.id}</bdi></Tag>}
                        {stats.loading && <Spin size="small" />}
                        {stats.error && <Alert type="error" message={stats.error} action={<Button size="small" onClick={stats.retry}>تلاش دوباره</Button>} />}
                        {currentStats && (indicators.length > 0 || county) && (currentStats.linked
                            ? indicators.map(metric => <div key={metric.key} className="geo-map-indicator"><span>{metric.name}</span><strong>{metric.value(currentStats)}</strong></div>)
                            : <Tag>متصل‌نشده</Tag>)}
                        {province && counties && !county && <p>{digits.format(counties.features.length)} شهرستان در بسته مرزی</p>}
                        {county && currentStats?.linked && (cities.length ? <Table<Area> size="small" rowKey="key"
                            title={() => 'شهرهای شهرستان'} dataSource={cities} scroll={{ x: 'max-content' }}
                            columns={[{ title: 'شهر', dataIndex: 'name', render: (_name: string, area: Area) =>
                                <Button type="link" size="small" onClick={() => setCityId(Number(area.key.slice(5)))}>{area.name}</Button> }, ...indicators.map(metric => ({
                                title: metric.name, key: metric.key, render: (_value: unknown, area: Area) => metric.value(area),
                            }))]} pagination={cities.length > 10 ? { pageSize: 10, size: 'small' } : false} />
                            : <Empty image={Empty.PRESENTED_IMAGE_SIMPLE} description="شهری برای این شهرستان ثبت نشده است." />)}
                        {!province && <p>برای ورود به شهرستان‌ها، یک استان را انتخاب کنید.</p>}
                    </aside>}
                </div>
            </div>
        </ConfigProvider>
    </MainLayout>;
}
