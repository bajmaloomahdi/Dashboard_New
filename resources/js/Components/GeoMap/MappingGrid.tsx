import { useEffect, useMemo, useState, lazy, Suspense } from 'react';
import { Alert, Button, Card, Modal, Select, Space, Tag, theme } from 'antd';
import Table from '../GridTable';
import type { ColumnsType } from 'antd/es/table';
import { crmApi } from '../Crm/crmApi';
import { FilterHeader, MultiSelectFilterInput, TextFilterInput, filterHeaderCss, normalizeForFilter, useColumnFilters } from '../Crm/tableFilters';
import { geoMapAssets } from '../../Pages/GeoMap/Index';
import type { Region, RegionCollection } from './RegionMap';
import { useCityPointEditor } from './CityPointEditor';
import { messageRequestId } from '../../Utils/messageRequestId';

const RegionMap = lazy(() => import('./RegionMap'));
const api = '/crm/geography/map-mappings';
const labels = { 1: 'استان', 2: 'شهرستان', 3: 'شهر' };
const states = {
    connected: 'متصل‌شده', missing: 'متصل‌نشده', suggested: 'پیشنهاد تطبیق',
    ambiguous: 'تطبیق مبهم', noBoundary: 'فاقد مرز معتبر',
    pending: 'در انتظار ذخیره', parent: 'نیازمند بررسی شهرستان',
};
type Level = keyof typeof labels;
type Geo = { Code?: string; DisplayName: string };
type Province = Geo & { ProvinceID: number };
type County = Province & { CountyID: number; ProvinceName: string };
type City = County & { CityID: number; CountyName: string };
type Feature = { level: Level; code: string; parent?: string; name: string };
type Edit = { level: Level; id: number; code: string | null };
type Geography = { provinces: Province[]; counties: County[]; cities: City[] };
type Snapshot = { revision: string; regions: Feature[]; mappings: Edit[]; geography: Geography };
const emptyGeography: Geography = { provinces: [], counties: [], cities: [] };
type Row = {
    key: string; id: number; level: Level; code?: string; name: string;
    province: string; county: string; city: string; provinceId: string; countyId: string;
    parent?: string; selected?: string | null; candidates: Feature[]; suggestions: Feature[];
    status: keyof typeof states;
    reason?: string;
};
const keyOf = (level: Level, id: number) => level + ':' + id;

export default function MappingGrid({ onCounts }: { onCounts: (counts: Record<keyof Geography, number>) => void }) {
    const { token } = theme.useToken();
    const [snapshot, setSnapshot] = useState<Snapshot>();
    const [draft, setDraft] = useState<Record<string, Edit>>({});
    const [checked, setChecked] = useState<React.Key[]>([]);
    const [lastRequest, setLastRequest] = useState<{ payload: string; id: string }>();
    const [busy, setBusy] = useState(false);
    const cityPoints = useCityPointEditor(snapshot?.revision, busy);
    const [notice, setNotice] = useState<{ text: string; error: boolean }>();
    const [preview, setPreview] = useState<Feature>();
    const [geometry, setGeometry] = useState<Region>();
    const [previewError, setPreviewError] = useState(false);

    async function load() {
        const [result] = await Promise.all([crmApi(api), cityPoints.load()]);
        if (!result.ok) throw new Error(result.message);
        const { geography } = result as unknown as Snapshot;
        setSnapshot({ revision: result.revision, regions: result.regions, mappings: result.mappings, geography });
        onCounts({ provinces: geography.provinces.length, counties: geography.counties.length, cities: geography.cities.length });
    }

    function refresh() {
        setBusy(true);
        setNotice(undefined);
        void load().then(() => { setDraft({}); cityPoints.clear(); setChecked([]); setLastRequest(undefined); })
            .catch((error: Error) => setNotice({ error: true, text: error.message }))
            .finally(() => setBusy(false));
    }

    useEffect(refresh, []);

    const { provinces, counties, cities } = snapshot?.geography ?? emptyGeography;
    const rows = useMemo<Row[]>(() => {
        const regions = snapshot?.regions ?? [];
        const mapped = new Map((snapshot?.mappings ?? []).map(item => [keyOf(item.level, item.id), item.code]));
        const effective = new Map(mapped);
        Object.entries(draft).forEach(([key, edit]) => effective.set(key, edit.code));
        const build = (level: Level, id: number, geo: Geo, province: string, county: string, city: string, provinceId: number, countyId?: number, parent?: string): Row => {
            const key = keyOf(level, id);
            const selected = effective.get(key);
            const parentCode = parent ? effective.get(parent) : undefined;
            const levelRegions = regions.filter(region => region.level === level);
            const candidates = levelRegions.filter(region => level === 1 || region.parent === parentCode);
            const comparableName = (name: string) => normalizeForFilter(name).replace(/^شهرستان\s+/, '');
            const suggestions = candidates.filter(region => comparableName(region.name) === comparableName(geo.DisplayName));
            const outsideParent = !!selected && !candidates.some(region => region.code === selected);
            const status = outsideParent || (level === 2 && !parentCode) ? 'parent' : selected ? 'connected' : !levelRegions.length || (parentCode && !candidates.length) ? 'noBoundary'
                : suggestions.length > 1 ? 'ambiguous' : suggestions.length === 1 ? 'suggested' : 'missing';
            const reason = level !== 2 ? undefined : !parentCode ? 'ابتدا محدودهٔ استان «' + province + '» را متصل کنید.'
                : outsideParent ? 'مرز ثبت‌شدهٔ شهرستان زیرمجموعهٔ محدودهٔ فعلی استان «' + province + '» نیست.' : undefined;
            return { key, id, level, code: geo.Code, name: geo.DisplayName, province, county, city,
                provinceId: String(provinceId), countyId: countyId ? String(countyId) : '', parent, selected, candidates, suggestions, status, reason };
        };
        return [
            ...provinces.map(p => build(1, p.ProvinceID, p, p.DisplayName, '', '', p.ProvinceID)),
            ...counties.map(c => build(2, c.CountyID, c, c.ProvinceName, c.DisplayName, '', c.ProvinceID, c.CountyID, keyOf(1, c.ProvinceID))),
            ...cities.map(c => build(3, c.CityID, c, c.ProvinceName, c.CountyName, c.DisplayName, c.ProvinceID, c.CountyID, keyOf(2, c.CountyID))),
        ];
    }, [provinces, counties, cities, draft, snapshot]);

    const displayRows = rows.map(row => row.level === 3 ? { ...row, status: cityPoints.status(row.id) as Row['status'] } : row);
    const filters = useColumnFilters(displayRows, {
        level: { get: r => r.level, mode: 'exact' },
        name: { get: r => r.name, mode: 'text' }, code: { get: r => r.code, mode: 'text' },
        province: { get: r => r.provinceId, mode: 'exact' }, county: { get: r => r.countyId, mode: 'exact' },
        city: { get: r => r.level === 3 ? r.id : '', mode: 'exact' }, status: { get: r => r.status, mode: 'exact' },
    });

    useEffect(() => {
        setGeometry(undefined);
        setPreviewError(false);
        if (!preview) return;
        const abort = new AbortController();
        const file = preview.level === 1 ? 'iran.geojson' : 'counties/' + encodeURIComponent(preview.parent ?? '') + '.geojson';
        fetch(geoMapAssets + '/' + file, { signal: abort.signal }).then(response => {
            if (!response.ok) throw new Error();
            return response.json() as Promise<RegionCollection>;
        }).then(data => {
            const region = data.features.find(feature => feature.id === preview.code);
            if (!region) throw new Error();
            if (!abort.signal.aborted) setGeometry(region);
        }).catch(() => { if (!abort.signal.aborted) setPreviewError(true); });
        return () => abort.abort();
    }, [preview]);

    function stage(row: Row, code: string | null) {
        setDraft(previous => ({ ...previous, [row.key]: { level: row.level, id: row.id, code } }));
    }

    function acceptSuggestions() {
        const cityCount = cityPoints.suggestions(rows.filter(row => row.level === 3 && checked.includes(row.key)).map(row => Number(row.id)));
        const selected = rows.filter(row => checked.includes(row.key) && row.status === 'suggested');
        const claimed = new Set(rows.flatMap(row => row.selected ? [row.selected] : []));
        const unique = selected.filter(row => {
            const code = row.suggestions[0].code;
            return !claimed.has(code) && selected.filter(other => other.suggestions[0].code === code).length === 1;
        });
        setDraft(previous => ({ ...previous, ...Object.fromEntries(unique.map(row => [
            row.key, { level: row.level, id: row.id, code: row.suggestions[0].code },
        ])) }));
        setChecked([]);
        setNotice({ error: unique.length !== selected.length, text: (unique.length + cityCount).toLocaleString('fa-IR') + ' پیشنهاد برای ذخیره آماده شد.' });
    }

    async function save() {
        if (!snapshot || busy) return;
        const changes = Object.values(draft);
        const parts = { boundaries: changes.length ? { revision: snapshot.revision, changes } : undefined, points: cityPoints.payload };
        const payload = JSON.stringify(parts);
        const id = lastRequest?.payload === payload ? lastRequest.id : messageRequestId();
        setLastRequest({ payload, id });
        setBusy(true);
        try {
            const result = await crmApi('/crm/geography/map-connections', 'POST', { ...parts, requestId: id });
            if (!result.ok) throw new Error(result.message);
            await load();
            setDraft({});
            cityPoints.clear();
            setLastRequest(undefined);
            setNotice({ error: false, text: 'تغییرات ذخیره شدند.' });
        } catch (error) {
            setNotice({ error: true, text: error instanceof Error ? error.message : 'ذخیره انجام نشد.' });
        } finally {
            setBusy(false);
        }
    }

    const multi = (key: string, label: string, options: { value: string; label: string }[]) => <FilterHeader label={label}>
        <MultiSelectFilterInput label={label} value={filters.selections[key]} onChange={values => filters.setSelection(key, values)} options={options} />
    </FilterHeader>;
    const search = (key: string, label: string) => <FilterHeader label={label}>
        <TextFilterInput value={filters.values[key]} onChange={value => filters.setValue(key, value)} />
    </FilterHeader>;
    const compare = (key: 'name' | 'code' | 'province' | 'county' | 'city') => (a: Row, b: Row) => (a[key] ?? '').localeCompare(b[key] ?? '', 'fa');
    const columns: ColumnsType<Row> = [
        { title: multi('level', 'سطح', Object.entries(labels).map(([value, label]) => ({ value, label }))), width: 125, render: (_, row) => labels[row.level], sorter: (a, b) => a.level - b.level },
        { title: search('code', 'کد راگا'), dataIndex: 'code', width: 110, sorter: compare('code') },
        { title: search('name', 'نام محدوده'), dataIndex: 'name', width: 160, sorter: compare('name') },
        { title: multi('province', 'استان', provinces.map(p => ({ value: String(p.ProvinceID), label: p.DisplayName }))), dataIndex: 'province', width: 150, sorter: compare('province') },
        { title: multi('county', 'شهرستان', counties.map(c => ({ value: String(c.CountyID), label: c.DisplayName + ' · ' + c.ProvinceName }))), dataIndex: 'county', width: 160, sorter: compare('county') },
        { title: multi('city', 'شهر', cities.map(c => ({ value: String(c.CityID), label: c.DisplayName + ' · ' + c.CountyName }))), dataIndex: 'city', width: 145, sorter: compare('city') },
        { title: 'محدوده متناظر', width: 245, render: (_, row) => {
            if (row.level === 3) return cityPoints.cell(row.id);
            const item = snapshot?.regions.find(region => region.code === row.selected);
            const options = row.candidates.map(region => ({ value: region.code, label: region.name + ' · ' + region.code }));
            if (item && !options.some(option => option.value === item.code)) options.unshift({ value: item.code, label: item.name + ' (ناسازگار با والد)' });
            return <Select aria-label={'محدوده متناظر ' + row.name} showSearch allowClear size="small" style={{ width: '100%' }} options={options}
                disabled={busy || (!options.length && !item)} value={row.selected ?? undefined}
                filterOption={(input, option) => normalizeForFilter(option?.label).includes(normalizeForFilter(input))}
                placeholder={row.parent && !row.candidates.length && row.status !== 'noBoundary' ? 'ابتدا والد را متصل کنید' : 'انتخاب محدوده'}
                onChange={value => stage(row, value ?? null)} />;
        } },
        { title: multi('status', 'وضعیت اتصال', Object.entries(states).map(([value, label]) => ({ value, label }))), width: 200, sorter: (a, b) => states[a.status].localeCompare(states[b.status], 'fa'),
            render: (_, row) => <Space wrap><Tag color={row.status === 'connected' ? 'green' : row.status === 'ambiguous' ? 'orange' : undefined}>{states[row.status]}</Tag>
                {draft[row.key] && <Tag color="blue">در انتظار ذخیره</Tag>}
                {row.level === 3 ? <small>{cityPoints.reason(row.id)}</small> : <small>{row.reason ?? (row.status === 'suggested' ? row.suggestions[0].name : '')}</small>}</Space> },
        { title: 'عملیات', width: 175, render: (_, row) => {
            if (row.level === 3) return cityPoints.actions(row.id);
            const region = snapshot?.regions.find(item => item.code === row.selected) ?? (row.status === 'suggested' ? row.suggestions[0] : undefined);
            return <Space>
                <Button size="small" disabled={!region} onClick={() => setPreview(region)}>پیش‌نمایش</Button>
                <Button size="small" danger disabled={!row.selected || busy} onClick={() => stage(row, null)}>حذف اتصال</Button>
            </Space>;
        } },
    ];

    return <Card>
        <style>{filterHeaderCss}</style>
        <Space wrap style={{ marginBottom: 12 }}>
            <Button type="primary" disabled={(!Object.keys(draft).length && !cityPoints.hasDraft) || busy} loading={busy} onClick={() => void save()}>ذخیره تغییرات</Button>
            <Button disabled={!checked.length || busy} onClick={acceptSuggestions}>تأیید پیشنهادهای انتخابی</Button>
            <Button disabled={!filters.hasAny} onClick={filters.clear}>پاک‌کردن فیلترها</Button>
            <Button disabled={busy} onClick={() => {
                if (Object.keys(draft).length || cityPoints.hasDraft) Modal.confirm({ title: 'تغییرات ذخیره‌نشده حذف شوند؟', onOk: refresh });
                else refresh();
            }}>تازه‌سازی</Button>
            <span>{filters.filtered.length.toLocaleString('fa-IR')} ردیف</span>
        </Space>
        {notice && <Alert style={{ marginBottom: 12 }} showIcon type={notice.error ? 'error' : 'success'} message={notice.text} />}
        <Table<Row> size="small" rowKey="key" loading={busy} columns={columns} dataSource={filters.filtered} scroll={{ x: 1460 }}
            pagination={{ defaultPageSize: 25, showSizeChanger: true }}
            rowSelection={{ preserveSelectedRowKeys: true, selectedRowKeys: checked, onChange: setChecked,
                getCheckboxProps: row => ({ disabled: busy || (row.level === 3 ? !cityPoints.canSuggest(row.id) : row.status !== 'suggested') }) }} />
        {cityPoints.modal}
        <Modal open={!!preview} title={preview?.name} width={780} footer={null} onCancel={() => setPreview(undefined)} destroyOnHidden>
            {previewError ? <Alert type="error" message="مرز محدوده برای پیش‌نمایش دریافت نشد." /> : geometry ?
                <Suspense fallback="در حال بارگیری نقشه…"><RegionMap regions={{ type: 'FeatureCollection', features: [geometry] }}
                    focused={geometry} dark={token.colorBgBase === '#000'} onSelect={() => {}} /></Suspense> : 'در حال دریافت مرز…'}
        </Modal>
    </Card>;
}
