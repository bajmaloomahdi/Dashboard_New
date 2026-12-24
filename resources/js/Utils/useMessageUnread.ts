import { usePage } from '@inertiajs/react';
import { useEffect, useState } from 'react';
import { EMPTY_MESSAGE_UNREAD, MESSAGE_UNREAD_UPDATED, type MessageUnreadSummary } from './messageUnread';

export function useMessageUnread(): MessageUnreadSummary {
    const { auth, unreadMessageSummary } = usePage<{
        auth?: { user?: { UserID?: number } | null };
        unreadMessageSummary?: MessageUnreadSummary;
    }>().props;
    const userId = Number(auth?.user?.UserID);
    const initial = unreadMessageSummary ?? EMPTY_MESSAGE_UNREAD;
    const [live, setLive] = useState<{ initial: MessageUnreadSummary; userId: number; summary: MessageUnreadSummary }>();

    useEffect(() => {
        const update = (event: Event) => {
            const detail = (event as CustomEvent<{ userId: number; summary: MessageUnreadSummary }>).detail;
            if (detail.userId === userId) setLive({ ...detail, initial });
        };
        window.addEventListener(MESSAGE_UNREAD_UPDATED, update);
        return () => window.removeEventListener(MESSAGE_UNREAD_UPDATED, update);
    }, [userId, initial]);

    return live?.userId === userId && live.initial === initial ? live.summary : initial;
}
