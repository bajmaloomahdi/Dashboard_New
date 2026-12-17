const key = 'raga-visitor:push-dismissed-session';
let dismissedSession: string | null = null;

export function wasNotificationPromptDismissed(session: string): boolean {
    if (dismissedSession === session) return true;
    try { return localStorage.getItem(key) === session; }
    catch { return false; }
}

export function dismissNotificationPrompt(session: string): void {
    dismissedSession = session;
    try { localStorage.setItem(key, session); }
    catch { /* the current app instance still remembers */ }
}
