import { Select } from 'antd';
import { useEffect, useState } from 'react';
import { crmApi } from './crmApi';

export type City = {
    CityID: number;
    DisplayName: string;
    CountyID: number;
    CountyName: string;
    ProvinceID: number;
    ProvinceName: string;
};

export default function CitySelect({ countyId, selected, onSelect }: {
    countyId: number | null;
    selected: City | null;
    onSelect: (city: City) => void;
}) {
    const [search, setSearch] = useState('');
    const [result, setResult] = useState<{ query: string; cities: City[]; failed?: boolean }>();
    const term = search.trim();
    const query = term.length >= 2 ? 'search=' + encodeURIComponent(term)
        : !term && countyId ? 'countyId=' + countyId : '';
    const current = result?.query === query ? result : undefined;

    useEffect(() => {
        if (!query) return;
        const request = new AbortController();
        const timer = window.setTimeout(async () => {
            try {
                const response = await crmApi('/crm/addresses/cities?' + query, 'GET', undefined, request.signal);
                if (!response.ok || !response.success) throw new Error(response.message);
                if (!request.signal.aborted) {
                    setResult({
                        query,
                        cities: (response.items as City[]).map(city => ({
                            ...city, CityID: Number(city.CityID), CountyID: Number(city.CountyID), ProvinceID: Number(city.ProvinceID),
                        })),
                    });
                }
            } catch {
                if (!request.signal.aborted) setResult({ query, cities: [], failed: true });
            }
        }, term ? 250 : 0);

        return () => {
            window.clearTimeout(timer);
            request.abort();
        };
    }, [query, term]);

    const cities = current?.cities ?? [];
    return (
        <Select
            aria-label="شهر"
            style={{ width: '100%' }}
            placeholder="انتخاب یا جست‌وجوی شهر"
            value={selected ? { value: selected.CityID, label: selected.DisplayName } : undefined}
            labelInValue
            showSearch={{ filterOption: false, onSearch: setSearch, searchValue: search }}
            loading={!!query && !current}
            onOpenChange={open => { if (!open) setSearch(''); }}
            options={cities.map(city => ({
                value: city.CityID,
                label: term ? [city.DisplayName, city.CountyName, city.ProvinceName].join(' — ') : city.DisplayName,
            }))}
            onChange={({ value }) => {
                const city = cities.find(item => item.CityID === value);
                if (city) onSelect(city);
                setSearch('');
            }}
            notFoundContent={current?.failed ? 'دریافت شهرها ناموفق بود'
                : query && !current ? 'در حال دریافت شهرها…'
                : !query ? 'حداقل دو حرف از نام شهر را وارد کنید'
                : 'شهری یافت نشد'}
        />
    );
}
