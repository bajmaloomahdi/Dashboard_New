export interface PartyOption {
    value: number;
    label: string;
    code?: string;
}

export type PartySearchState =
    | { status: 'loading' | 'error'; options: [] }
    | { status: 'ready'; options: PartyOption[] };

export function createPartySearch(
    lookup: (query: string, signal: AbortSignal) => Promise<PartyOption[]>,
    update: (state: PartySearchState) => void,
    delay = 300,
) {
    let active: AbortController | undefined;
    let timer: ReturnType<typeof setTimeout> | undefined;

    function cancel() {
        clearTimeout(timer);
        active?.abort();
        active = undefined;
    }

    return {
        cancel,
        search(query: string) {
            cancel();
            const request = new AbortController();
            active = request;
            update({ status: 'loading', options: [] });
            timer = setTimeout(async () => {
                try {
                    const options = await lookup(query.trim(), request.signal);
                    if (!request.signal.aborted) update({ status: 'ready', options });
                } catch {
                    if (!request.signal.aborted) update({ status: 'error', options: [] });
                }
            }, delay);
        },
    };
}

export function partyOptions(rows: unknown): PartyOption[] {
    if (!Array.isArray(rows)) throw new Error('Invalid party search results');
    const options = new Map<number, PartyOption>();
    for (const row of rows) {
        const value = Number(row?.value ?? row?.PartyID ?? row?.SupplierPartyID);
        const label = row?.label ?? row?.DisplayName ?? row?.OfficialName ?? row?.Name ?? row?.TradeName;
        if (!Number.isSafeInteger(value) || value <= 0 || typeof label !== 'string' || !label.trim()) continue;
        options.set(value, { value, label, code: String(row.CustomerCode ?? row.PartyCode ?? value) });
    }
    return [...options.values()];
}

export async function fetchPartyOptions(url: string, query: string, signal: AbortSignal, queryParam = 'search'): Promise<PartyOption[]> {
    const [path, currentParams] = url.split('?', 2);
    const params = new URLSearchParams(currentParams);
    params.set(queryParam, query);
    const response = await fetch(`${path}?${params}`, {
        headers: { 'X-Requested-With': 'XMLHttpRequest', Accept: 'application/json' },
        credentials: 'same-origin',
        signal,
    });
    if (!response.ok) throw new Error('Party search failed');
    const data = await response.json();
    if (data.success === false) throw new Error('Party search rejected');
    return partyOptions(data.items ?? data.parties ?? data.customers ?? data.suppliers);
}
