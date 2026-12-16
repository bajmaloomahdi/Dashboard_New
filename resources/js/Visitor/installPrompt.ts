type InstallEvent = Event & { prompt(): Promise<unknown> };
type InstallState = 'manual' | 'available' | 'prompting' | 'installed';

export function captureInstallPrompt(browser: Window) {
    let prompt: InstallEvent | undefined;
    let state: InstallState = browser.matchMedia('(display-mode: standalone)').matches
        || (browser.navigator as Navigator & { standalone?: boolean }).standalone ? 'installed' : 'manual';
    const listeners = new Set<() => void>();
    const update = (next: InstallState) => {
        state = next;
        listeners.forEach(listener => listener());
    };

    browser.addEventListener('beforeinstallprompt', event => {
        if (state === 'installed' || state === 'prompting') return;
        event.preventDefault();
        prompt = event as InstallEvent;
        update('available');
    });
    browser.addEventListener('appinstalled', () => {
        prompt = undefined;
        update('installed');
    });

    return {
        snapshot: () => state,
        subscribe(listener: () => void) {
            listeners.add(listener);
            return () => { listeners.delete(listener); };
        },
        async install() {
            const deferred = prompt;
            if (!deferred) return;
            prompt = undefined;
            update('prompting');
            try {
                await deferred.prompt();
            } catch {
                // The browser can invalidate a prompt after it has issued it.
            } finally {
                if (state === 'prompting') update('manual');
            }
        },
    };
}
