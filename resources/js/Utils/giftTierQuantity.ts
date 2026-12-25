const digits = new Intl.NumberFormat('fa-IR');

export function giftPurchaseQuantityLabel(
    min: number | string | null | undefined,
    max: number | string | null | undefined,
    method: string,
) {
    if (min == null) return '—';

    const from = digits.format(BigInt(min));
    if (method === 'MULTIPLE') return 'به‌ازای هر ' + from;
    if (max == null) return 'با خرید حداقل ' + from;
    return 'از ' + from + ' تا ' + digits.format(BigInt(max));
}
