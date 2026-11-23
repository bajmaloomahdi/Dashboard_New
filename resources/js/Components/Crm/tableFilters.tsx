import { useMemo, useState } from 'react';
import type { ReactNode } from 'react';
import { Input, Select } from 'antd';
import { SearchOutlined } from '@ant-design/icons';

/** یکسان‌سازیِ متن برایِ جست‌وجو: ي/ك عربی، ارقامِ فارسی/عربی، نیم‌فاصله، فاصلهٔ اضافه و حروفِ بزرگ */
export const normalizeForFilter = (value: unknown): string =>
    String(value ?? '')
        .replace(/[يى]/g, 'ی')
        .replace(/ك/g, 'ک')
        .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
        .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
        .replace(/[‌‏‎]/g, '')
        .replace(/\s+/g, ' ')
        .trim()
        .toLowerCase();

/**
 * تعریفِ فیلترِ یک ستون: text = «شامل بودن» (یکسان‌شده)، exact = برابریِ کامل (برایِ فهرستِ کشویی)،
 * any = ستونِ چندمقداری (get آرایه برمی‌گرداند)؛ ردیف وقتی می‌ماند که یکی از مقدارهایش برابر باشد
 */
export type ColumnFilterSpec<T> = { get: (row: T) => unknown; mode: 'text' | 'exact' | 'any' };

/**
 * فیلترهای ستون‌ها با AND و انتخاب‌های داخل هر ستون با OR ترکیب می‌شوند.
 */
export function useColumnFilters<T>(rows: T[], specs: Record<string, ColumnFilterSpec<T>>) {
    const [values, setValues] = useState<Record<string, string>>({});
    const [selections, setSelections] = useState<Record<string, string[]>>({});

    const filtered = useMemo(() => {
        const active = Object.entries(values).filter(([key, v]) => v && specs[key]);
        const selected = Object.entries(selections).filter(([key, options]) => options.length && specs[key]);
        if (!active.length && !selected.length) return rows;
        return rows.filter((row) =>
            selected.every(([key, options]) => {
                const cell = String(specs[key].get(row) ?? '').trim();
                return options.includes(cell || '\u0000');
            }) && active.every(([key, v]) => {
                const spec = specs[key];
                const cell = spec.get(row);
                if (spec.mode === 'any') {
                    const list = (Array.isArray(cell) ? cell : []).map((x) => String(x ?? '').trim()).filter(Boolean);
                    return v === '\u0000' ? list.length === 0 : list.includes(v);
                }
                if (spec.mode === 'exact') {
                    const c = String(cell ?? '').trim();
                    return v === '\u0000' ? c === '' : c === v;
                }
                const text = normalizeForFilter(cell);
                return normalizeForFilter(v).split(' ').every((term) => text.includes(term));
            })
        );
        // specs در هر رندر از نو ساخته می‌شود ولی منطقش ثابت است
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [rows, values, selections]);

    const setValue = (key: string, value: string) => setValues((cur) => ({ ...cur, [key]: value }));
    const setSelection = (key: string, options: string[]) => setSelections((current) => ({ ...current, [key]: options }));
    const clear = () => { setValues({}); setSelections({}); };
    const hasAny = Object.values(values).some(Boolean) || Object.values(selections).some((options) => options.length);

    return { values, setValue, selections, setSelection, clear, hasAny, filtered };
}

export function MultiSelectFilterInput({ label, value, onChange, options, onSearch }: {
    label: string; value?: string[]; onChange: (values: string[]) => void; options: { value: string; label: string }[];
    onSearch?: (input: string) => void;
}) {
    return <Select size="small" mode="multiple" allowClear aria-label={label} placeholder="همه"
        maxTagCount={1} style={{ width: '100%' }} value={value ?? []} onChange={onChange} options={options}
        showSearch={onSearch ? { onSearch, filterOption: false } :
            { filterOption: (input, option) => normalizeForFilter(option?.label).includes(normalizeForFilter(input)) }}
        popupMatchSelectWidth={false} />;
}

/** سرستون: عنوان + کنترلِ فیلتر زیرِ آن (کلیک رویِ کنترل به ردیف/جدول نمی‌رسد) */
export function FilterHeader({ label, children }: { label: ReactNode; children: ReactNode }) {
    return (
        <div className="xl-filter-head">
            <div className="xl-filter-label">{label}</div>
            <div onClick={(e) => e.stopPropagation()} onKeyDown={(e) => e.stopPropagation()}>
                {children}
            </div>
        </div>
    );
}

export function TextFilterInput({ value, onChange, placeholder = 'جستجو…' }: { value?: string; onChange: (v: string) => void; placeholder?: string }) {
    return (
        <Input
            size="small"
            allowClear
            prefix={<SearchOutlined style={{ color: '#bfbfbf' }} />}
            placeholder={placeholder}
            value={value ?? ''}
            onChange={(e) => onChange(e.target.value)}
        />
    );
}

export function SelectFilterInput({ value, onChange, options, placeholder = 'همه' }: { value?: string; onChange: (v: string) => void; options: { value: string; label: string }[]; placeholder?: string }) {
    return (
        <Select
            size="small"
            allowClear
            showSearch
            placeholder={placeholder}
            style={{ width: '100%', minWidth: 90 }}
            value={value || undefined}
            onChange={(v) => onChange(v ?? '')}
            options={options}
            filterOption={(input, option) => normalizeForFilter(option?.label).includes(normalizeForFilter(input))}
            popupMatchSelectWidth={false}
        />
    );
}

/** گزینه‌هایِ متمایزِ یک ستون از همین داده (برایِ فهرستِ کشویی) */
export function distinctOptions<T>(rows: T[], get: (row: T) => string | null | undefined, emptyLabel = '— (خالی)') {
    const values = Array.from(new Set(rows.map((r) => (get(r) || '').trim()))).sort((a, b) => a.localeCompare(b, 'fa'));
    // مقدارِ خالی با «\u0000» نمایندگی می‌شود تا با «بدونِ فیلتر» ('') قاطی نشود
    return values.map((v) => ({ value: v === '' ? '\u0000' : v, label: v || emptyLabel }));
}

/** گزینه‌هایِ متمایز برایِ ستونِ چندمقداری (همهٔ مقدارهایِ همهٔ ردیف‌ها) — همراهِ mode: 'any' */
export function distinctListOptions<T>(rows: T[], getList: (row: T) => string[], emptyLabel = '— (خالی)') {
    const all = new Set<string>();
    let hasEmpty = false;
    rows.forEach((r) => {
        const list = getList(r).map((x) => x.trim()).filter(Boolean);
        if (!list.length) hasEmpty = true;
        list.forEach((x) => all.add(x));
    });
    const options = Array.from(all).sort((a, b) => a.localeCompare(b, 'fa')).map((v) => ({ value: v, label: v }));
    return hasEmpty ? [{ value: '\u0000', label: emptyLabel }, ...options] : options;
}

/** CSSِ مشترکِ سرستون‌هایِ فیلتردار */
export const filterHeaderCss = `
    .xl-filter-head { display: flex; flex-direction: column; gap: 6px; min-width: 110px; }
    .xl-filter-label { font-weight: 600; white-space: nowrap; }
`;
