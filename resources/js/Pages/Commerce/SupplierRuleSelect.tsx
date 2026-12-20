import { Select } from 'antd';

export type RuleSupplier = { SupplierPartyID: number; Name: string };

export default function SupplierRuleSelect({ value = [], onChange, suppliers, saved = [] }: {
    value?: number[];
    onChange?: (value: number[]) => void;
    suppliers: RuleSupplier[];
    saved?: RuleSupplier[];
}) {
    const available = new Map<number, string>();
    for (const supplier of [...suppliers, ...saved.filter((supplier) => value.includes(Number(supplier.SupplierPartyID)))]) {
        const id = Number(supplier.SupplierPartyID);
        if (!available.has(id)) available.set(id, supplier.Name);
    }
    return <Select mode="multiple" allowClear showSearch optionFilterProp="label"
        aria-label="تأمین‌کنندگان" placeholder="همه تأمین‌کنندگان" maxCount={100}
        value={value} onChange={(ids: number[]) => onChange?.(ids.includes(0) ? [] : ids)}
        options={[{ value: 0, label: 'همه تأمین‌کنندگان' }, ...Array.from(available, ([id, label]) => ({ value: id, label }))]} />;
}
