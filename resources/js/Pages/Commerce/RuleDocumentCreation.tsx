import { Space, TimePicker } from 'antd';
import dayjs from 'dayjs';
import PersianDateInput from '../../Components/PersianDateInput';
import { FilterHeader } from '../../Components/Crm/tableFilters';
import { gregorianToJalaliDisplay } from '../../Utils/jalali';

export type RuleProvince = { ProvinceID: number; DisplayName: string };
export type CreationFilters = Record<'createdFrom' | 'createdThrough' | 'createdTime', string | null>;
export const emptyCreationFilters: CreationFilters = { createdFrom: null, createdThrough: null, createdTime: null };

export const creationDate = (value?: string | null) => gregorianToJalaliDisplay(value?.slice(0, 10) ?? null) || '—';
export const creationTime = (value?: string | null) => value?.match(/^[0-9-]+[ T](\d{2}:\d{2}:\d{2})/)?.[1] ?? '—';
export const provinceLabels = (provinces: RuleProvince[]) => provinces.map(({ ProvinceID, DisplayName }) => ({ value: ProvinceID, label: DisplayName }));

export function CreationDateFilter({ value, onChange }: { value: CreationFilters; onChange: (selection: Partial<CreationFilters>) => void }) {
    return <FilterHeader label="تاریخ ایجاد">
        <Space direction="vertical" size={4}>
            <PersianDateInput size="small" placeholder="از تاریخ ایجاد" value={value.createdFrom} onChange={createdFrom => {
                onChange({ createdFrom, ...(createdFrom && value.createdThrough && createdFrom > value.createdThrough ? { createdThrough: null } : {}) });
            }} />
            <PersianDateInput size="small" placeholder="تا تاریخ ایجاد" value={value.createdThrough} onChange={createdThrough => {
                onChange({ createdThrough, ...(createdThrough && value.createdFrom && createdThrough < value.createdFrom ? { createdFrom: null } : {}) });
            }} />
        </Space>
    </FilterHeader>;
}

export function CreationTimeFilter({ value, onChange }: { value: string | null; onChange: (value: string | null) => void }) {
    return <FilterHeader label="ساعت ایجاد">
        <TimePicker size="small" placeholder="ساعت ایجاد" format="HH:mm:ss" allowClear
            value={value ? dayjs(`2000-01-01T${value}`) : null}
            onChange={time => onChange(time?.format('HH:mm:ss') ?? null)} />
    </FilterHeader>;
}
