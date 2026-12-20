import { router } from '@inertiajs/react';
import { useEffect, useRef, useState } from 'react';
import { askConfirmation } from '../../Components/Confirmation';

export function useRuleEditorGuard(open: boolean, busy: boolean, onClose: () => void) {
    const [dirty, setDirty] = useState(false);
    const pending = useRef(false);
    const replaying = useRef(false);

    async function confirmDiscard() {
        if (pending.current) return false;
        pending.current = true;
        try {
            return await askConfirmation({
                title: 'تغییرات ذخیره‌نشده',
                content: 'تغییرات شما هنوز ذخیره نشده‌اند. آیا از خروج بدون ذخیره اطمینان دارید؟',
                okText: 'خروج بدون ذخیره', cancelText: 'ادامه ویرایش',
                keyboard: false, mask: { closable: false },
                okButtonProps: { danger: true },
            });
        } finally {
            pending.current = false;
        }
    }

    useEffect(() => {
        if (!open || !dirty) return;
        const beforeUnload = (event: BeforeUnloadEvent) => {
            event.preventDefault();
            event.returnValue = '';
        };
        window.addEventListener('beforeunload', beforeUnload);
        let disposed = false;
        const unsubscribe = router.on('before', (event) => {
            if (replaying.current) return;
            event.preventDefault();
            if (busy) return;
            const { url, ...options } = event.detail.visit;
            void confirmDiscard().then((confirmed) => {
                if (!confirmed || disposed) return;
                replaying.current = true;
                try { router.visit(url, options); } finally { replaying.current = false; }
            });
        });
        return () => {
            disposed = true;
            unsubscribe();
            window.removeEventListener('beforeunload', beforeUnload);
        };
    }, [open, dirty, busy]);

    return {
        markChanged: () => setDirty(true),
        reset: () => setDirty(false),
        requestClose: async () => {
            if (busy || (dirty && !await confirmDiscard())) return;
            setDirty(false);
            onClose();
        },
    };
}
