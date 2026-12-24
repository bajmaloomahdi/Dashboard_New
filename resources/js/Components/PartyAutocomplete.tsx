import { Select, type SelectProps } from 'antd';
import { useEffect, useMemo, useRef, useState } from 'react';
import { createPartySearch, fetchPartyOptions, type PartyOption, type PartySearchState } from '../Utils/partySearch';

type Props<Value> = Omit<SelectProps<Value, PartyOption>, 'options' | 'showSearch' | 'loading' | 'notFoundContent'> & {
    searchUrl: string;
    queryParam?: string;
    selectedOptions?: PartyOption[];
    excludeIds?: number[];
    fixedOptions?: PartyOption[];
    entityLabel?: string;
};

/** Search in the caller's existing server-side access scope. Saved choices only supply display labels. */
export default function PartyAutocomplete<Value>({
    searchUrl, queryParam, selectedOptions = [], excludeIds = [], fixedOptions = [], entityLabel = 'طرف‌حساب', disabled, onChange, onOpenChange, ...selectProps
}: Props<Value>) {
    const labels = useRef(new Map<number, string>());
    const [result, setResult] = useState<{ controller: object; state: PartySearchState }>();
    const lookup = useMemo(() => {
        const controller = createPartySearch(
            (query, signal) => fetchPartyOptions(searchUrl, query, signal, queryParam),
            state => setResult({ controller, state }),
        );
        return controller;
    }, [searchUrl, queryParam]);
    useEffect(() => () => lookup.cancel(), [lookup, disabled]);
    const state = result?.controller === lookup ? result.state : undefined;
    const options = [...fixedOptions, ...(state?.options ?? []).filter(option => !excludeIds.includes(option.value))];

    return (
        <Select<Value, PartyOption>
            allowClear
            placeholder="جست‌وجوی نام یا کد طرف‌حساب"
            {...selectProps}
            disabled={disabled}
            showSearch={{ filterOption: false, onSearch: query => lookup.search(query) }}
            onOpenChange={open => {
                if (open && !disabled) lookup.search('');
                else lookup.cancel();
                onOpenChange?.(open);
            }}
            onChange={(value, selected) => {
                for (const option of Array.isArray(selected) ? selected : selected ? [selected] : []) {
                    if (option.label) labels.current.set(option.value, option.label);
                }
                onChange?.(value, selected);
            }}
            loading={state?.status === 'loading'}
            options={options}
            labelRender={({ value, label }) => selectedOptions.find(option => option.value === Number(value))?.label
                ?? labels.current.get(Number(value)) ?? label ?? String(value)}
            optionRender={({ data }) => <span>{data.label}{data.code && <small style={{ marginInlineStart: 8, opacity: 0.7 }}>کد {data.code}</small>}</span>}
            notFoundContent={state?.status === 'loading' ? 'در حال جست‌وجو…'
                : state?.status === 'error' ? `جست‌وجوی ${entityLabel} انجام نشد.`
                : `هیچ ${entityLabel}ی پیدا نشد.`}
        />
    );
}
