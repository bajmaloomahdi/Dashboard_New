import { EyeInvisibleOutlined, EyeOutlined } from '@ant-design/icons';
import axios from 'axios';
import { useState, type FormEvent } from 'react';

const fields = [
    { name: 'current_password', label: 'کلمه عبور فعلی', autoComplete: 'current-password' },
    { name: 'new_password', label: 'کلمه عبور جدید', autoComplete: 'new-password' },
    { name: 'confirm_password', label: 'تکرار کلمه عبور جدید', autoComplete: 'new-password' },
] as const;

export function AccountPassword({ csrf }: { csrf: string }) {
    const [revealed, setRevealed] = useState<Record<string, boolean>>({});
    const [busy, setBusy] = useState(false);
    const [result, setResult] = useState<{ message: string; error: boolean }>();
    async function submit(event: FormEvent<HTMLFormElement>) {
        event.preventDefault();
        if (busy) return;
        const form = event.currentTarget;
        const input = Object.fromEntries(new FormData(form));
        if (input.new_password !== input.confirm_password) {
            setResult({ message: 'تکرار کلمه عبور با کلمه عبور جدید مطابقت ندارد.', error: true });
            return;
        }
        setBusy(true);
        setResult(undefined);
        try {
            await axios.post('/change-password', input, { headers: { Accept: 'application/json', 'X-CSRF-TOKEN': csrf } });
            form.reset();
            setRevealed({});
            setResult({ message: 'کلمه عبور با موفقیت تغییر کرد.', error: false });
        } catch (issue) {
            const data = axios.isAxiosError(issue) ? issue.response?.data : null;
            const validation = Object.values(data?.errors ?? {}).flat().find(message => typeof message === 'string');
            const message = validation ?? (axios.isAxiosError(issue) && issue.response?.status === 422 ? data?.message : null);
            setResult({ message: message || 'تغییر کلمه عبور انجام نشد. دوباره تلاش کنید.', error: true });
        } finally {
            setBusy(false);
        }
    }

    return <details className="v-account-password">
        <summary>تغییر کلمه عبور</summary>
        <form onSubmit={submit}>
            {fields.map(({ name, label, autoComplete }) => <div key={name}>
                <label htmlFor={'v-' + name}>{label}</label>
                <div className="v-password-field"><input id={'v-' + name} name={name} type={revealed[name] ? 'text' : 'password'}
                    autoComplete={autoComplete} required disabled={busy} />
                    <button className="v-icon" type="button" aria-label={(revealed[name] ? 'مخفی کردن ' : 'نمایش ') + label}
                        onClick={() => setRevealed(value => ({ ...value, [name]: !value[name] }))}>
                        {revealed[name] ? <EyeInvisibleOutlined /> : <EyeOutlined />}
                    </button></div>
            </div>)}
            {result && <p role={result.error ? 'alert' : 'status'} className={result.error ? 'v-error' : 'v-password-success'}>{result.message}</p>}
            <button type="submit" className="v-primary" disabled={busy}>{busy ? 'در حال ذخیره…' : 'ذخیره تغییرات'}</button>
        </form>
    </details>;
}
