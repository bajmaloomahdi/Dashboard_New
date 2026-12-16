function validReceiptIds(ids: string[]) {
    return [...new Set(ids.filter(id => /^[1-9]\d{0,18}$/.test(id)))].slice(0, 100);
}

export function receiptOrdersHash(orderIds: string[]): string {
    const ids = validReceiptIds(orderIds);
    return ids.length ? '#orders?receipt=' + ids.join(',') : '#orders';
}

export function orderIdsFromHash(hash: string): string[] {
    const [page, query] = hash.slice(1).split('?', 2);
    if (page !== 'orders' || !query) return [];
    return validReceiptIds((new URLSearchParams(query).get('receipt') ?? '').split(','));
}

export function ordersFromReceipt<T extends { OrderID: string }>(orders: T[], ids: string[]): T[] {
    const matching = new Set(ids);
    return orders.filter(order => matching.has(order.OrderID));
}
