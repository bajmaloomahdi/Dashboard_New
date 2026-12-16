import { Button, Checkbox, Collapse, Input, Space } from 'antd';
import { useEffect, useMemo, useState } from 'react';
import { crmApi } from '../Crm/crmApi';
import { normalizeForFilter } from '../Crm/tableFilters';
import type { MapPin } from './RegionMap';

export type Option = { id: number; name: string };
type MetricKind = 't' | 'b';
export type Area = {
    key: string; level: number; name: string; linked: boolean; population: string | null;
    metrics: { kind: MetricKind; id: number; value: number }[];
};
export type Indicator = { key: string; name: string; value: (area: Area) => string };
type StatisticsQuery = { province?: string; county?: string; population: boolean; types: number[]; brands: number[] };
const digits = new Intl.NumberFormat('fa-IR');

export function useMapStatistics(province?: string, county?: string) {
    const [options, setOptions] = useState<{ types: Option[]; brands: Option[]; canViewBusinessMetrics: boolean }>();
    const [optionsError, setOptionsError] = useState('');
    const [population, setPopulation] = useState(false);
    const [types, setTypes] = useState<number[]>([]);
    const [brands, setBrands] = useState<number[]>([]);
    const [result, setResult] = useState<{ query: StatisticsQuery; areas: Area[]; points?: MapPin[]; error?: string }>();
    const [retry, setRetry] = useState(0);
    const query = useMemo<StatisticsQuery>(() => ({ province, county, population, types, brands }), [province, county, population, types, brands]);
    const needed = !!county || population || types.length > 0 || brands.length > 0;

    useEffect(() => {
        const controller = new AbortController();
        crmApi('/geo-map/options', 'GET', undefined, controller.signal).then(response => {
            if (controller.signal.aborted) return;
            if (!response.ok) throw new Error(response.status === 403 ? 'مجوز مشاهده اطلاعات نقشه را ندارید.' : 'دریافت شاخص‌ها انجام نشد.');
            setOptions({ types: response.types, brands: response.brands, canViewBusinessMetrics: response.canViewBusinessMetrics });
        }).catch(error => {
            if (!controller.signal.aborted) setOptionsError(error.message || 'دریافت شاخص‌ها انجام نشد.');
        });
        return () => controller.abort();
    }, []);

    useEffect(() => {
        if (!needed || !options) return;
        const controller = new AbortController();
        const timer = window.setTimeout(() => {
            crmApi('/geo-map/statistics', 'POST', query, controller.signal).then(response => {
                if (controller.signal.aborted) return;
                if (!response.ok) throw new Error('دریافت آمار نقشه انجام نشد.');
                setResult({ query, areas: response.areas, points: response.points });
            }).catch(error => {
                if (!controller.signal.aborted) setResult({ query, areas: [], error: error.message || 'دریافت آمار نقشه انجام نشد.' });
            });
        }, 160);
        return () => { window.clearTimeout(timer); controller.abort(); };
    }, [needed, options, query, retry]);

    const indicators = useMemo(() => {
        const list: Indicator[] = [];
        if (population) list.push({ key: 'population', name: 'جمعیت', value: area => area.population === null ? 'ثبت نشده' : digits.format(BigInt(area.population)) });
        const collect = (kind: MetricKind, choices: Option[], selected: number[]) => {
            const prefix = kind === 't' ? 'نوع' : 'برند';
            choices.filter(item => selected.includes(item.id)).forEach(item => list.push({
                key: kind + item.id, name: prefix + ' · ' + item.name,
                value: area => {
                    const metric = area.metrics.find(metric => metric.kind === kind && metric.id === item.id);
                    return metric ? digits.format(metric.value) : 'ثبت نشده';
                },
            }));
        };
        collect('t', options?.types ?? [], types);
        collect('b', options?.brands ?? [], brands);
        return list;
    }, [population, options, types, brands]);
    const latest = result?.query === query ? result : undefined;
    const areas = useMemo(() => new Map((latest?.areas ?? []).map(area => [area.key, area])), [latest]);

    return {
        options, optionsError, population, setPopulation, types, setTypes, brands, setBrands,
        areas, indicators, points: latest?.points, loading: !!options && needed && !latest, error: latest?.error,
        retry: () => { setResult(undefined); setRetry(value => value + 1); },
    };
}

export function MetricGroup({ label, options, selected, onChange }: {
    label: string; options: Option[]; selected: number[]; onChange: (ids: number[]) => void;
}) {
    const [search, setSearch] = useState('');
    const visible = options.filter(item => normalizeForFilter(item.name).includes(normalizeForFilter(search)));
    return <Collapse size="small" items={[{ key: 'options', label: label + ' (' + digits.format(selected.length) + ')', children: <>
        <Input size="small" allowClear aria-label={'جست‌وجوی ' + label} placeholder="جست‌وجو…" value={search} onChange={e => setSearch(e.target.value)} />
        <Space wrap size={2}>
            <Button size="small" type="link" disabled={!options.length || selected.length === options.length} onClick={() => onChange(options.map(item => item.id))}>انتخاب همه</Button>
            <Button size="small" type="link" disabled={!selected.length} onClick={() => onChange([])}>لغو انتخاب همه</Button>
        </Space>
        <div className="geo-map-metric-options">{visible.map(item => <Checkbox key={item.id} checked={selected.includes(item.id)}
            onChange={event => onChange(event.target.checked ? [...selected, item.id] : selected.filter(id => id !== item.id))}>{item.name}</Checkbox>)}
            {!visible.length && <small>گزینه‌ای پیدا نشد.</small>}</div>
    </> }]} />;
}
