import { DatePicker } from 'antd';
import dayjs from 'dayjs';
import PersianDateInput from '../../Components/PersianDateInput';
import type { DateCalendar } from './calendarDisplay';

interface CalendarDateInputProps {
    calendar: DateCalendar;
    value?: string | null;
    onChange?: (date: string | null) => void;
    onValidityChange?: (valid: boolean) => void;
    disabled?: boolean;
    id?: string;
    size?: 'large' | 'middle' | 'small';
    placeholder?: string;
}

/** Both pickers read and write the same Gregorian date-only form value. */
export default function CalendarDateInput({ calendar, value = null, onChange, onValidityChange, ...props }: CalendarDateInputProps) {
    if (calendar === 'jalali') {
        return <PersianDateInput {...props} value={value} onChange={date => onChange?.(date)} onValidityChange={onValidityChange} />;
    }
    return (
        <DatePicker
            {...props}
            style={{ width: '100%', direction: 'ltr' }}
            format="YYYY/MM/DD"
            placeholder={props.placeholder ?? 'YYYY/MM/DD'}
            value={value ? dayjs(`${value}T00:00:00`) : null}
            onChange={date => onChange?.(date?.format('YYYY-MM-DD') ?? null)}
        />
    );
}
