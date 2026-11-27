import { Select } from 'antd';
import { useMemo, useRef } from 'react';

const digits = new Intl.NumberFormat('fa-IR');
const normalize = (input: string) => input.trim().replace(/[۰-۹٠-٩]/g, (digit) => String(digit.charCodeAt(0) & 15));

export default function QuantitySelect({ value, onChange, label, max, className, disabled }: {
    value?: number; onChange?: (value: number) => void; label: string; max: number; className?: string; disabled?: boolean;
}) {
    const typed = useRef('');
    const options = useMemo(() => Array.from({ length: max }, (_, index) => ({
        value: index + 1, label: digits.format(index + 1),
    })), [max]);

    return <Select<number> className={className} style={{ width: '100%' }} aria-label={label} value={value} disabled={disabled}
        onChange={(quantity) => { typed.current = ''; onChange?.(quantity); }}
        onBlur={() => {
            const input = typed.current;
            typed.current = '';
            const quantity = Number(input);
            if (/^[0-9]+$/.test(input) && quantity >= 1 && quantity <= max && quantity !== value) onChange?.(quantity);
        }}
        options={value != null && value > max ? [...options, { value, label: digits.format(value) }] : options}
        showSearch={{
            onSearch: (input) => { typed.current = normalize(input); },
            filterOption: (input, option) => String(option?.value ?? '').startsWith(normalize(input)),
        }}
        notFoundContent={'تعداد باید بین ۱ و ' + digits.format(max) + ' باشد'} />;
}
