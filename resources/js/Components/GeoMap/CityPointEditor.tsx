import { lazy, Suspense, useEffect, useState } from 'react';
import { Alert, Button, Modal, Select, Space } from 'antd';
import { crmApi } from '../Crm/crmApi';
import { normalizeForFilter } from '../Crm/tableFilters';
import type { Region, RegionCollection } from './RegionMap';

const Map = lazy(() => import('./RegionMap'));
const endpoint = '/crm/geography/map-city-points';
const assets = '/geo-map-assets/irn-ocha-v01';

type Position = { lng: number; lat: number; sourceId?: number };
type Candidate = { id: number; name: string; aliases: string[]; adminConflict: boolean; lng: number; lat: number;
    kindLabel: string; claimed?: boolean };
type City = { id: number; name: string; county: string; province: string; countyCode?: string; provinceCode?: string;
    lng?: number; lat?: number; sourceId?: number; sourceName?: string; status: 'empty' | 'connected' | 'conflict';
    matchStatus?: 'missing' | 'ambiguous'; suggestion?: Candidate };
type Draft = { id: number; countyCode?: string; deleted: boolean } & Partial<Position>;

export function useCityPointEditor(boundaryRevision: string | undefined, busy: boolean) {
    const [snapshot, setSnapshot] = useState<{ revision: string; cities: City[] }>();
    const [draft, setDraft] = useState<Record<number, Draft>>({});
    const [editor, setEditor] = useState<City>();
    const [position, setPosition] = useState<Position>();
    const [preview, setPreview] = useState<Candidate>();
    const [lists, setLists] = useState<Record<string, { points?: Candidate[]; error?: boolean }>>({});
    const [geometry, setGeometry] = useState<Region>();
    const [editorError, setEditorError] = useState('');

    async function load(signal?: AbortSignal) {
        const result = await crmApi(endpoint, 'GET', undefined, signal);
        if (!result.ok) throw new Error(result.message);
        if (!signal?.aborted) setSnapshot({ revision: result.revision, cities: result.cities });
    }

    useEffect(() => {
        if (!editor?.countyCode || !editor.provinceCode) return;
        const abort = new AbortController();
        fetch(assets + '/counties/' + encodeURIComponent(editor.provinceCode) + '.geojson', { signal: abort.signal })
            .then(response => { if (!response.ok) throw new Error(); return response.json() as Promise<RegionCollection>; })
            .then(collection => {
                const match = collection.features.find(item => item.id === editor.countyCode);
                if (!match) throw new Error();
                if (!abort.signal.aborted) setGeometry(match);
            }).catch(() => { if (!abort.signal.aborted) setEditorError('دریافت نقشهٔ شهرستان انجام نشد.'); });
        return () => abort.abort();
    }, [editor]);

    function stage(city: City, next?: Position) {
        setDraft(previous => ({ ...previous,
            [city.id]: { id: city.id, countyCode: city.countyCode, deleted: !next, ...next },
        }));
    }

    function open(city: City, candidate?: Candidate) {
        const pending = draft[city.id];
        const stored = candidate ?? pending ?? (city.status === 'connected' ? city : undefined);
        setPosition(stored?.lat !== undefined && stored.lng !== undefined
            ? { lat: stored.lat, lng: stored.lng, sourceId: 'sourceId' in stored ? stored.sourceId : undefined } : undefined);
        setEditorError('');
        setGeometry(undefined);
        setPreview(candidate);
        setEditor(city);
    }

    function suggestions(ids: number[]) {
        let count = 0;
        for (const city of snapshot?.cities ?? []) {
            if (ids.includes(city.id) && city.suggestion && !draft[city.id]) {
                const { lat, lng, id } = city.suggestion;
                stage(city, { lat, lng, sourceId: id });
                count++;
            }
        }
        return count;
    }

    const find = (id: number) => snapshot?.cities.find(city => city.id === Number(id));
    const hasDraft = Object.keys(draft).length > 0;
    function selectCandidate(city: City, point: Candidate) {
        stage(city, { lat: point.lat, lng: point.lng, sourceId: point.id });
    }

    function cell(id: number) {
        const city = find(id);
        if (!city) return '—';
        const cacheKey = [boundaryRevision, city.id, city.countyCode].join(':');
        const list = lists[cacheKey];
        const selected = draft[id] ? draft[id].sourceId : city.status === 'connected' ? city.sourceId : undefined;
        const options = (list?.points ?? []).map(point => ({
            value: point.id, label: point.name, disabled: point.claimed, point,
        }));
        return <Space orientation="vertical" style={{ width: '100%' }}>
            <Select<number> aria-label={'محدوده متناظر ' + city.name} showSearch size="small"
                style={{ width: '100%' }} disabled={busy || !city.countyCode}
                placeholder="جست‌وجوی موقعیت در GeoNames" value={selected}
                labelRender={({ label, value }) => label ?? (value === city.suggestion?.id ? city.suggestion?.name : city.sourceName ?? city.name)}
                loading={!!list && !list.points && !list.error}
                notFoundContent={list?.error ? 'دریافت فهرست انجام نشد. دوباره باز کنید.' : list?.points ? 'موقعیتی پیدا نشد.' : 'در حال دریافت فهرست…'}
                options={options}
                optionRender={({ data }) => <Space wrap>
                    <span>{data.label} · {data.point.kindLabel}</span>
                    {data.point.adminConflict && <small>اختلاف تقسیمات جغرافیایی</small>}
                    {data.point.claimed && <small>متصل به شهر دیگری</small>}
                    {!data.point.claimed && <Button size="small" type="link" aria-label={'پیش‌نمایش ' + data.label}
                        onMouseDown={event => event.stopPropagation()} onClick={event => {
                            event.stopPropagation();
                            open(city, data.point);
                        }}>پیش‌نمایش</Button>}
                </Space>}
                filterOption={(input, option) => normalizeForFilter([option?.label, ...(option?.point.aliases ?? [])].join(' ')).includes(normalizeForFilter(input))}
                onOpenChange={openList => {
                    if (!openList || (list && !list.error)) return;
                    setLists(previous => ({ ...previous, [cacheKey]: {} }));
                    void crmApi(endpoint + '/' + city.id).then(result => {
                        if (!result.ok) throw new Error();
                        setLists(previous => ({ ...previous, [cacheKey]: { points: result.points } }));
                    }).catch(() => setLists(previous => ({ ...previous, [cacheKey]: { error: true } })));
                }}
                onChange={sourceId => {
                    const point = list?.points?.find(item => item.id === sourceId);
                    if (point) selectCandidate(city, point);
                }} />
            {city.suggestion && !draft[id] && <Button size="small" type="link" disabled={busy} onClick={() => selectCandidate(city, city.suggestion!)}>
                تأیید پیشنهاد {city.suggestion.name}
            </Button>}
            {city.status === 'connected' && !selected && !draft[id] && <small>{city.name} · موقعیت دستی</small>}
        </Space>;
    }

    function actions(id: number) {
        const city = find(id);
        if (!city) return '—';
        return <Space wrap>
            <Button size="small" disabled={busy || !city.countyCode} onClick={() => open(city)}>موقعیت</Button>
            {(city.status !== 'empty' || (draft[id] && !draft[id].deleted)) &&
                <Button size="small" danger disabled={busy || draft[id]?.deleted} onClick={() => stage(city)}>حذف اتصال</Button>}
        </Space>;
    }

    function status(id: number) {
        const city = find(id);
        if (!city) return 'missing';
        if (draft[id]) return 'pending';
        if (city.status === 'connected') return 'connected';
        if (!city.countyCode || city.status === 'conflict') return 'parent';
        if (city.suggestion) return 'suggested';
        return city.matchStatus === 'ambiguous' ? 'ambiguous' : 'missing';
    }

    function reason(id: number) {
        const city = find(id);
        if (!city || draft[id]) return '';
        if (!city.countyCode) return 'شهرستان «' + city.county + '» در استان «' + city.province + '» محدودهٔ ثبت‌شده ندارد.';
        if (city.status === 'conflict') return 'موقعیت قبلی متعلق به شهرستان دیگری است. برای «' + city.county + '» موقعیت تازه انتخاب کنید.';
        if (city.matchStatus === 'missing') return 'نام شهر در شهرستان متصل «' + city.county + '» (' + city.countyCode + ') تطبیق معتبر ندارد.';
        return '';
    }

    const modal = <Modal open={!!editor} width={850} destroyOnHidden
        title={editor && [editor.province, editor.county, editor.name].join(' ← ')}
        footer={preview ? null : undefined}
        okText="افزودن به پیش‌نویس" cancelText="انصراف" okButtonProps={{ disabled: busy || !position || !geometry }}
        onCancel={() => setEditor(undefined)} onOk={() => { if (editor && position) { stage(editor, position); setEditor(undefined); } }}>
        <Space direction="vertical" style={{ width: '100%' }}>
            {editorError && <Alert type="warning" message={editorError} />}
            <span>{preview ? preview.name + ' · ' + preview.kindLabel : 'برای تعیین موقعیت یا جابه‌جایی نشانگر، داخل محدوده شهرستان کلیک کنید.'}</span>
            {geometry && <Suspense fallback="در حال بارگیری نقشه…"><Map regions={{ type: 'FeatureCollection', features: [geometry] }}
                focused={geometry} dark={false} onSelect={() => {}} onPick={preview ? undefined : (lng, lat) => setPosition({ lng, lat })}
                pins={editor && position ? [{ ...position, id: editor.id, name: preview?.name ?? editor.name }] : []} /></Suspense>}
            <small>منبع نقاط پیشنهادی <a href="https://www.geonames.org/" target="_blank" rel="noreferrer">GeoNames</a>
                {' · '}<a href="https://creativecommons.org/licenses/by/4.0/" target="_blank" rel="noreferrer">CC BY 4.0</a></small>
        </Space>
    </Modal>;

    return { cell, actions, status, reason, modal, suggestions, load, hasDraft,
        payload: snapshot && hasDraft ? { revision: snapshot.revision, changes: Object.values(draft) } : undefined,
        clear: () => setDraft({}), canSuggest: (id: number) => !!find(id)?.suggestion && !draft[id] && !busy };
}
