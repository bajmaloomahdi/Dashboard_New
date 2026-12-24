import PartyAutocomplete from '../../Components/PartyAutocomplete';

export type RuleSupplier = { SupplierPartyID: number; Name: string };

export default function SupplierRuleSelect({ value = [], onChange, searchUrl, saved = [] }: {
    value?: number[];
    onChange?: (value: number[]) => void;
    searchUrl: string;
    saved?: RuleSupplier[];
}) {
    return <PartyAutocomplete<number[]> mode="multiple" allowClear searchUrl={searchUrl}
        aria-label="تأمین‌کنندگان" placeholder="همه تأمین‌کنندگان" maxCount={100}
        value={value} onChange={(ids: number[]) => onChange?.(ids.includes(0) ? [] : ids)}
        selectedOptions={saved.map(supplier => ({ value: Number(supplier.SupplierPartyID), label: supplier.Name }))}
        fixedOptions={[{ value: 0, label: 'همه تأمین‌کنندگان' }]} />;
}

export function supplierSelectionForSave(values: number[], saved: RuleSupplier[], editing: boolean) {
    return editing && values.length === saved.length &&
        saved.every(supplier => values.includes(Number(supplier.SupplierPartyID))) ? undefined : values;
}
