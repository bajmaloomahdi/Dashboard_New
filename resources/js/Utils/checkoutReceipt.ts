export const checkoutPendingMessage = 'نتیجه ثبت سفارش هنوز مشخص نیست. سبد خرید حفظ شده است. دوباره نتیجه همین سفارش را بررسی کنید.';

export function validCheckoutReceipt(value: unknown): boolean {
    if (!Array.isArray(value) || value.length === 0) return false;
    const ids = new Set<string>();
    for (const order of value) {
        if (!order || typeof order !== 'object') return false;
        const id = String(order.OrderID ?? '');
        if (!/^[1-9][0-9]*$/.test(id) || ids.has(id)
            || !/^[0-9]+$/.test(String(order.PayableRial ?? ''))
            || !Number.isInteger(Number(order.ItemCount)) || Number(order.ItemCount) < 1) return false;
        ids.add(id);
    }
    return true;
}

export function withCheckoutLock<T>(key: string, action: () => T): Promise<T> {
    return navigator.locks ? navigator.locks.request(key, action) : Promise.resolve(action());
}
