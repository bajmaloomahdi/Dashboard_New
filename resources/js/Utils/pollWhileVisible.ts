export function pollWhileVisible(poll: () => void, intervalMs: number): () => void {
    const tick = () => {
        if (!document.hidden) poll();
    };

    tick();
    const timer = window.setInterval(tick, intervalMs);
    document.addEventListener('visibilitychange', tick);

    return () => {
        window.clearInterval(timer);
        document.removeEventListener('visibilitychange', tick);
    };
}
