import { gregorianToJalaliDisplay, toEnglishDigits } from '../Utils/jalali';

type OrderHistoryEntry = { OrderID: string; BrandName: string; CustomerName: string; CreatedAt: string };

export function filterOrderHistory<T extends OrderHistoryEntry>(
    orders: T[],
    search: string,
    from: string | null,
    through: string | null,
): T[] {
    const term = toEnglishDigits(search).trim().toLowerCase();
    return orders.filter(order => {
        const matches = !term || [order.OrderID, order.BrandName, order.CustomerName].some(
            value => toEnglishDigits(value ?? '').toLowerCase().includes(term),
        );
        if (!matches || (!from && !through)) return matches;

        // SQL Server records this as a local datetime. Use its recorded calendar day.
        const day = /^\d{4}-\d{2}-\d{2}/.exec(order.CreatedAt)?.[0];
        return !!day && (!from || day >= from) && (!through || day <= through);
    });
}

export function orderDateLabel(value: string) {
    const date = /^\d{4}-\d{2}-\d{2}/.exec(value)?.[0];
    return date ? gregorianToJalaliDisplay(date).replace(/[0-9]/g, digit => '۰۱۲۳۴۵۶۷۸۹'[Number(digit)]) : '';
}
