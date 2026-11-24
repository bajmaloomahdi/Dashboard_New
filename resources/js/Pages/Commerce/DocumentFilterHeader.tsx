import { FilterHeader, MultiSelectFilterInput } from '../../Components/Crm/tableFilters';
import { gregorianToJalaliDisplay } from '../../Utils/jalali';

export type DocumentFilterOptions = { priorities: string[]; startDates: string[]; endDates: string[] };
export const emptyDocumentFilters: DocumentFilterOptions = { priorities: [], startDates: [], endDates: [] };

const digits = new Intl.NumberFormat('fa-IR', { useGrouping: false });

export function DocumentFilterHeader({ kind, label, value, values, onChange }: {
    kind: keyof DocumentFilterOptions; label: string; value: string[]; values: string[]; onChange: (value: string[]) => void;
}) {
    const options = values.map((item) => ({
        value: item,
        label: kind === 'priorities' ? digits.format(Number(item))
            : item === 'NONE' ? 'بدون تاریخ پایان' : gregorianToJalaliDisplay(item),
    }));

    return <FilterHeader label={label}><MultiSelectFilterInput label={label} value={value} onChange={onChange} options={options} /></FilterHeader>;
}
