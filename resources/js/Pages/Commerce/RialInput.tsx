import { Input } from 'antd';
import { toEnglishDigits } from '../../Utils/jalali';

export function integerText(value: string): string | null {
    const digits = toEnglishDigits(value).replace(/[,٬]/g, '');
    return /^[0-9]{0,19}$/.test(digits) ? digits : null;
}

export function formatInteger(value?: string | null): string {
    return value == null || value === '' ? '—' : value.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}

export default function RialInput({ value, onChange, disabled, label }: {
    value: string; onChange: (value: string) => void; disabled?: boolean; label: string;
}) {
    return <Input dir="ltr" inputMode="numeric" aria-label={label} value={value ? formatInteger(value) : ''}
        addonAfter="ریال" disabled={disabled} onChange={(event) => {
            const digits = integerText(event.target.value);
            if (digits !== null) onChange(digits);
        }} />;
}
