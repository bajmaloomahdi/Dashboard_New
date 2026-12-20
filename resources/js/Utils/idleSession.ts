import axios, { type AxiosInstance } from 'axios';

export type IdleSessionState = { token: string; expiresAt: number; serverTime: number; timeoutSeconds?: number; visitor?: boolean };
type ExpiryReason = 'idle' | 'ended';
type SyncMessage = { token: string; deadline: number; expiresAt: number } | { token: string; reason: ExpiryReason };

const sessionHeader = 'X-Raga-Idle-Session';
const expiredHeader = 'X-Raga-Session-Expired';
const syncKey = 'raga.idle.sync';
const heartbeatInterval = 10_000;
const nativeFetch = typeof window !== 'undefined' ? window.fetch.bind(window) : undefined;
let current: SessionActivity | null = null;
let installed = false;

export function loginAfterIdle(visitor: boolean, reason: ExpiryReason): string {
    return (visitor ? '/visitor/login' : '/login') + (reason === 'idle' ? '?reason=idle' : '');
}

class SessionActivity {
    private localDeadline = 0;
    private serverDeadline = 0;
    private timeoutSeconds = 3600;
    private checkTimer?: number;
    private activityTimer?: number;
    private lastSentAt = 0;
    private lastActivityAt = 0;
    private sending = false;
    private pending = false;
    private stopped = false;
    private checking?: Promise<boolean>;
    readonly token: string;

    constructor(state: IdleSessionState, private visitor: boolean) {
        this.token = state.token;
        this.update(state);
        window.addEventListener('storage', this.onStorage);
        document.addEventListener('visibilitychange', this.onVisibility);
        for (const event of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'input']) {
            document.addEventListener(event, this.onActivity, { passive: true, capture: true });
        }
    }

    update(state: IdleSessionState, publish = false) {
        if (state.token !== this.token || this.stopped) return;
        if (typeof state.timeoutSeconds === 'number' && Number.isSafeInteger(state.timeoutSeconds) && state.timeoutSeconds > 0) {
            this.timeoutSeconds = state.timeoutSeconds;
        }
        if (state.expiresAt <= this.serverDeadline) return;
        this.serverDeadline = state.expiresAt;
        this.localDeadline = Date.now() + Math.max(0, state.expiresAt - state.serverTime) * 1000;
        this.scheduleCheck();
        if (publish) this.publish({ token: this.token, deadline: this.localDeadline, expiresAt: this.serverDeadline });
    }

    private publish(message: SyncMessage) {
        try { localStorage.setItem(syncKey, JSON.stringify(message)); } catch { /* Server deadline remains authoritative. */ }
    }

    private onStorage = (event: StorageEvent) => {
        if (event.key !== syncKey || !event.newValue || this.stopped) return;
        try {
            const message = JSON.parse(event.newValue) as SyncMessage;
            if (message.token !== this.token) return;
            if ('reason' in message) this.expire(message.reason, false);
            else if (message.expiresAt > this.serverDeadline && Number.isFinite(message.deadline)) {
                this.serverDeadline = message.expiresAt;
                this.localDeadline = message.deadline;
                this.scheduleCheck();
            }
        } catch { /* Ignore unrelated or malformed browser storage. */ }
    };

    private scheduleCheck(delay?: number) {
        window.clearTimeout(this.checkTimer);
        if (!this.stopped) this.checkTimer = window.setTimeout(() => { void this.probe(); }, delay ?? Math.max(0, this.localDeadline - Date.now()));
    }

    private onVisibility = () => {
        if (document.visibilityState === 'visible' && Date.now() >= this.localDeadline) void this.probe();
    };

    private onActivity = (event: Event) => {
        if (!event.isTrusted || document.visibilityState !== 'visible' || this.stopped) return;
        this.lastActivityAt = Date.now();
        this.pending = true;
        this.scheduleActivity();
    };

    private scheduleActivity() {
        if (this.sending || this.stopped || this.activityTimer !== undefined || !this.pending) return;
        const delay = Math.max(0, this.lastSentAt + heartbeatInterval - Date.now());
        if (delay === 0) void this.heartbeat();
        else this.activityTimer = window.setTimeout(() => {
            this.activityTimer = undefined;
            void this.heartbeat();
        }, delay);
    }

    private async request(method: 'GET' | 'POST') {
        const csrf = document.cookie.match(/(?:^|;\s*)XSRF-TOKEN=([^;]+)/);
        const csrfHeaders: Record<string, string> = csrf ? { 'X-XSRF-TOKEN': decodeURIComponent(csrf[1]) }
            : { 'X-CSRF-TOKEN': document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content ?? '' };
        const response = await nativeFetch!(this.visitor ? '/visitor/session/activity' : '/session/activity', {
            method, credentials: 'same-origin', cache: 'no-store',
            headers: { Accept: 'application/json', [sessionHeader]: this.token, 'X-Requested-With': 'XMLHttpRequest',
                ...(method === 'POST' ? { ...csrfHeaders, 'Content-Type': 'application/json' } : {}) },
            ...(method === 'POST' ? { body: JSON.stringify({ activityAge: Math.min(this.timeoutSeconds, Math.max(0, Math.floor((Date.now() - this.lastActivityAt) / 1000))) }) } : {}),
        });
        const reason = response.headers.get(expiredHeader);
        if (reason === 'idle' || reason === 'ended' || response.status === 401) {
            this.expire(reason === 'idle' || (!reason && Date.now() >= this.localDeadline) ? 'idle' : 'ended');
            return false;
        }
        if (!response.ok) return false;
        const state = await response.json() as IdleSessionState;
        if (state.token !== this.token) { this.expire('ended'); return false; }
        this.update(state, method === 'POST');
        if (method === 'GET') {
            // A status response can correct a client timer that fired slightly before the server deadline.
            this.localDeadline = Date.now() + Math.max(1, state.expiresAt - state.serverTime) * 1000;
            this.scheduleCheck();
        }
        return true;
    }

    private async heartbeat() {
        if (this.stopped || this.sending || !this.pending) return;
        this.pending = false;
        this.sending = true;
        this.lastSentAt = Date.now();
        try { await this.request('POST'); }
        catch { /* Offline activity cannot renew a server session. */ }
        finally {
            this.sending = false;
            this.scheduleActivity();
        }
    }

    probe(): Promise<boolean> {
        if (this.stopped) return Promise.resolve(false);
        if (!this.checking) {
            this.checking = this.request('GET').catch(() => false).then(valid => {
                if (!valid && !this.stopped && Date.now() >= this.localDeadline) this.expire('idle');
                return valid;
            }).finally(() => {
                this.checking = undefined;
                if (!this.stopped && Date.now() >= this.localDeadline) this.scheduleCheck(5000);
            });
        }
        return this.checking;
    }

    expire(reason: ExpiryReason, publish = true) {
        if (this.stopped) return;
        if (publish) this.publish({ token: this.token, reason });
        this.stop();
        window.location.replace(loginAfterIdle(this.visitor, reason));
    }

    stop() {
        if (this.stopped) return;
        this.stopped = true;
        window.clearTimeout(this.activityTimer);
        window.clearTimeout(this.checkTimer);
        window.removeEventListener('storage', this.onStorage);
        document.removeEventListener('visibilitychange', this.onVisibility);
        for (const event of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'input']) {
            document.removeEventListener(event, this.onActivity, true);
        }
    }

    get expired() { return this.stopped; }
}

function sameOrigin(url: string | URL | Request): boolean {
    try { return new URL(url instanceof Request ? url.url : url, window.location.href).origin === window.location.origin; }
    catch { return false; }
}

async function handleResponse(status: number, header: unknown, activity: SessionActivity | null): Promise<boolean> {
    if (!activity || activity !== current) return false;
    if (header === 'idle' || header === 'ended') activity.expire(header);
    else if (status === 401 || status === 419) await activity.probe();
    return activity.expired;
}

export function idleRequestHeaders(url: string): Record<string, string> {
    return current && !current.expired && sameOrigin(url) ? { [sessionHeader]: current.token } : {};
}

export async function handleIdleHttpError(status: number, headers: Record<string, unknown>, url: string): Promise<void> {
    if (sameOrigin(url) && await handleResponse(status, headers[expiredHeader.toLowerCase()], current)) {
        return new Promise<never>(() => {});
    }
}

export function registerIdleHttpClient(client: AxiosInstance) {
    client.interceptors.request.use(config => {
        const url = new URL(config.url ?? '', config.baseURL ? new URL(config.baseURL, window.location.href) : window.location.href);
        if (current && !current.expired && sameOrigin(url)) config.headers.set(sessionHeader, current.token);
        return config;
    });
    client.interceptors.response.use(undefined, async error => {
        const activity = current;
        if (error.response && activity && error.config?.headers?.get?.(sessionHeader) === activity.token &&
            sameOrigin(error.request?.responseURL || error.config?.url || '') &&
            await handleResponse(error.response.status, error.response.headers?.[expiredHeader.toLowerCase()], activity)) {
            return new Promise<never>(() => {});
        }
        throw error;
    });
}

function installHttpHandling() {
    if (installed || !nativeFetch) return;
    installed = true;
    registerIdleHttpClient(axios);
    window.fetch = async (input, init) => {
        const activity = current && !current.expired && sameOrigin(input) ? current : null;
        // Never attach a session marker to a cross-origin request.
        if (activity) {
            const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
            headers.set(sessionHeader, activity.token);
            init = { ...init, headers };
        }
        const response = await nativeFetch(input, init);
        if (activity && sameOrigin(response.url || input) && await handleResponse(response.status, response.headers.get(expiredHeader), activity)) {
            // Navigation is already in progress; prevent forms and notifications from displaying a stale error.
            return new Promise<Response>(() => {});
        }
        return response;
    };
}

export function observeIdleSession(state: IdleSessionState | null | undefined, visitor = false) {
    installHttpHandling();
    if (!state) {
        current?.stop();
        current = null;
    } else if (current?.token === state.token && !current.expired) current.update(state);
    else {
        current?.stop();
        current = new SessionActivity(state, visitor || Boolean(state.visitor));
    }
}
