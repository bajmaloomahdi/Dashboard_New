import { messageRequestId } from './messageRequestId';

async function sha256(bytes: ArrayBuffer | Uint8Array<ArrayBuffer>): Promise<string> {
    const digest = await crypto.subtle.digest('SHA-256', bytes);
    return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join('');
}

export async function attachmentIdentity(files: File[]) {
    const identity = [];
    try {
        for (const file of files) {
            identity.push({ name: file.name, content: await sha256(await file.arrayBuffer()) });
        }
        return identity;
    } catch {
        return null;
    }
}

export async function workflowLetterRequest(userId: number, payload: object, fallbackId: string, operation = 'workflow-letter') {
    const volatile = { id: fallbackId, complete: () => {} };
    if (!userId || !globalThis.crypto?.subtle) return volatile;

    try {
        const fingerprint = await sha256(new TextEncoder().encode(JSON.stringify(payload)));
        const key = `raga360:${operation}:${userId}:${fingerprint}`;
        const id = sessionStorage.getItem(key) ?? messageRequestId();
        sessionStorage.setItem(key, id);
        return {
            id,
            complete: () => {
                try {
                    if (sessionStorage.getItem(key) === id) sessionStorage.removeItem(key);
                } catch {
                    // A confirmed response must still be handled if storage is unavailable.
                }
            },
        };
    } catch {
        return volatile;
    }
}
