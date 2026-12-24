export type MessageCategory = 'task' | 'workflow' | 'info';

export type MessageUnreadSummary = {
    total: number;
    byCategory: Record<MessageCategory, number>;
};

export const EMPTY_MESSAGE_UNREAD: MessageUnreadSummary = {
    total: 0,
    byCategory: { task: 0, workflow: 0, info: 0 },
};

export const MESSAGE_UNREAD_UPDATED = 'raga360:message-unread-updated';
export const MESSAGE_UNREAD_INVALIDATED = 'raga360:message-unread-invalidated';
export const messageUnreadStorageKey = (userId: number) => `raga360:message-unread:${userId}`;

export function notifyOtherMessageTabs(userId: number): void {
    try {
        localStorage.setItem(messageUnreadStorageKey(userId), `${Date.now()}:${Math.random()}`);
    } catch {
        // Tabs with storage disabled still recheck when they gain visibility.
    }
}

export function invalidateMessageUnread(userId: number): void {
    window.dispatchEvent(new CustomEvent(MESSAGE_UNREAD_INVALIDATED, { detail: userId }));
    notifyOtherMessageTabs(userId);
}
