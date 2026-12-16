export function queueQuote<T>(
    request: (signal: AbortSignal) => Promise<T>,
    receive: (result: T) => void,
    fail: (error: unknown) => void,
) {
    const controller = new AbortController();
    const timer = setTimeout(async () => {
        try {
            const result = await request(controller.signal);
            if (!controller.signal.aborted) receive(result);
        } catch (error) {
            if (!controller.signal.aborted) fail(error);
        }
    }, 500);

    return () => {
        clearTimeout(timer);
        controller.abort();
    };
}
