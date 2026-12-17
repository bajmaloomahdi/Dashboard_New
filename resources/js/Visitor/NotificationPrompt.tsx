import { useEffect, useRef, useState } from 'react';
import { enableVisitorPush, permission, pushSupport, supportMessage, visitorPushStatus } from '../Components/Push/pushClient';
import { Sheet } from './Storefront';
import { dismissNotificationPrompt, wasNotificationPromptDismissed } from './notificationSession';

export function useVisitorNotifications(account: number, session: string, allowed: boolean) {
    const [active, setActive] = useState(false);
    const [open, setOpen] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const saving = useRef(false);
    const revision = useRef(0);

    useEffect(() => {
        if (!allowed) return;
        let cancelled = false;
        let checkNumber = 0;
        async function check() {
            const number = ++checkNumber;
            const startedAt = revision.current;
            const ready = await visitorPushStatus(account).catch(() => false);
            if (cancelled || number !== checkNumber || startedAt !== revision.current || saving.current) return;
            setActive(ready);
            if (ready) setOpen(false);
            else if (!wasNotificationPromptDismissed(session)) setOpen(true);
        }
        function onVisible() {
            if (document.visibilityState === 'visible') void check();
        }
        void check();
        document.addEventListener('visibilitychange', onVisible);
        return () => {
            cancelled = true;
            document.removeEventListener('visibilitychange', onVisible);
        };
    }, [account, allowed, session]);

    function later() {
        dismissNotificationPrompt(session);
        setOpen(false);
    }

    async function enable() {
        if (saving.current) return;
        saving.current = true;
        revision.current++;
        setBusy(true);
        setError('');
        try {
            const result = await enableVisitorPush(account);
            setActive(result.ok);
            if (result.ok) setOpen(false);
            else setError(result.message);
        } finally {
            saving.current = false;
            setBusy(false);
        }
    }

    const support = pushSupport();
    const blocked = permission() === 'denied';
    const accountButton = <button type="button" className="v-outline" onClick={() => {
        setError('');
        setOpen(true);
    }}>{active ? 'وضعیت اعلان‌ها' : 'فعال‌سازی اعلان‌ها'}</button>;
    const prompt = allowed && open ? (
        <Sheet title="فعال‌سازی اعلان‌ها" onClose={later} footer={<>
            <button type="button" className="v-primary" disabled={busy || blocked || support !== 'supported' || active}
                onClick={() => void enable()}>{busy ? 'در حال ثبت…' : 'فعال‌سازی اعلان‌ها'}</button>
            <button type="button" className="v-outline" onClick={later}>بعداً</button>
        </>}>
            {active ? <p role="status">اعلان‌ها روی این دستگاه فعال‌اند.</p> :
                <p>برای اطلاع از تغییر وضعیت سفارش‌ها و دریافت پیام‌های مهم، لطفاً اعلان‌های برنامه را فعال کنید.</p>}
            {support !== 'supported' && <p>{supportMessage(support)}</p>}
            {blocked && <p>در تنظیمات سایت در مرورگر، دسترسی «اعلان‌ها» را روی «اجازه دادن» بگذارید و دوباره به برنامه برگردید. در iPhone یا iPad تنظیمات اعلان برنامه را هم بررسی کنید.</p>}
            {error && <p className="v-error" role="alert">{error}</p>}
        </Sheet>
    ) : null;

    return { accountButton, prompt };
}
