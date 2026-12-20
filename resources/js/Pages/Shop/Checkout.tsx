import { Head, Link, usePage } from '@inertiajs/react';
import { Alert, Button, Card, Empty, List, Space } from 'antd';
import axios from 'axios';
import { useEffect, useRef, useState } from 'react';
import ShopLayout, { digits, useCompleteShopCart, useShopCart } from './ShopLayout';
import { checkoutPendingMessage, validCheckoutReceipt, withCheckoutLock } from '../../Utils/checkoutReceipt';
import { messageRequestId } from '../../Utils/messageRequestId';

type Group = { BrandID: number; BrandName: string; SupplierName: string; ResponsibleName: string };
type Line = { LineID: number; BrandID: number; ProductName: string; UnitName: string; Quantity: number; UnitPrice?: string | null };
type Checkout = { groups: Group[]; lines: Line[] };
type OfferResult = { group: Group; lines: Line[]; complete: boolean;
    awards: { RuleID: number; GiftProductID: number; GiftProductName: string; GiftUnit: string; GiftQuantity: string }[];
    discounts: { RuleID: number; DiscountRial: string }[];
    summary: { GrossRial: string; LineDiscountRial: string; OrderDiscountRial: string; PayableRial: string } | null };
type Calculation = { orders: OfferResult[]; quote: string | null; requestId: string };
type Receipt = { OrderID: string; BrandName: string };
type Confirmation = { input: string; data: Calculation; cart: ReturnType<typeof useShopCart> };
const amount = (value: string | number) => digits.format(BigInt(value)) + ' ریال';
function readConfirmation(key: string): Confirmation | null {
    try { return JSON.parse(localStorage.getItem(key) ?? 'null'); } catch { return null; }
}

function CheckoutContents() {
    const cart = useShopCart();
    const completeCart = useCompleteShopCart();
    const { shopAccount } = usePage<{ shopAccount: number }>().props;
    const items = JSON.stringify(cart.lines.map(({ product, unit, quantity }) => ({
        productId: product.ProductID, unitId: unit.PackagingTypeID, quantity,
    })));
    const [result, setResult] = useState<Checkout>();
    const [error, setError] = useState('');
    const [loading, setLoading] = useState(false);
    const [retry, setRetry] = useState(0);
    const input = JSON.stringify({ items: JSON.parse(items), payment: cart.payment, notes: cart.notes });
    const storageKey = 'raga-shop-confirmation:' + shopAccount;
    const confirmationKey = storageKey + ':pending';
    const [calculated, setCalculated] = useState<{ input: string; data: Calculation }>();
    const [pending, setPending] = useState<'calculate' | 'confirm'>();
    const [recovery, setRecovery] = useState(() => readConfirmation(confirmationKey));
    const inFlight = useRef(false);
    const [receipt, setReceipt] = useState<Receipt[]>([]);
    const quote = calculated?.input === input ? calculated.data : undefined;

    useEffect(() => {
        try {
            const saved = JSON.parse(localStorage.getItem(storageKey) ?? 'null');
            if (saved?.input === input) setCalculated(saved);
        } catch { /* Storage may be unavailable. */ }
    }, [storageKey, input]);
    useEffect(() => {
        setRecovery(readConfirmation(confirmationKey));
        const sync = (event: StorageEvent) => {
            if (event.key === confirmationKey || event.key === null) setRecovery(readConfirmation(confirmationKey));
        };
        window.addEventListener('storage', sync);
        return () => window.removeEventListener('storage', sync);
    }, [confirmationKey]);

    async function submit(action: 'calculate' | 'confirm') {
        if (inFlight.current) return;
        inFlight.current = true;
        setPending(action);
        setError('');
        let attempt: Confirmation | null = null;
        try {
            const headers = { Accept: 'application/json' };
            if (action === 'calculate') {
                const requestId = await withCheckoutLock(confirmationKey, () => {
                    const shared = readConfirmation(confirmationKey);
                    if (shared) { setRecovery(shared); setError(checkoutPendingMessage); return null; }
                    const saved = readConfirmation(storageKey);
                    const id = saved?.input === input ? saved.data.requestId : messageRequestId();
                    const draft = { input, data: { requestId: id, quote: null, orders: [] } };
                    try { localStorage.setItem(storageKey, JSON.stringify(draft)); }
                    catch { setError('ذخیرهٔ شناسهٔ سفارش در حافظهٔ مرورگر ممکن نشد.'); return null; }
                    return id;
                });
                if (!requestId) return;
                const { data } = await axios.post<Calculation>('/shop/checkout/calculate', { ...JSON.parse(input), requestId }, { headers });
                const next = { input, data };
                await withCheckoutLock(confirmationKey, () => {
                    const shared = readConfirmation(confirmationKey);
                    if (shared) { setRecovery(shared); return; }
                    setCalculated(next);
                    try { localStorage.setItem(storageKey, JSON.stringify(next)); } catch { /* Confirm requires persistent storage. */ }
                });
            } else {
                attempt = await withCheckoutLock(confirmationKey, () => {
                    const shared = readConfirmation(confirmationKey);
                    if (shared) return shared;
                    if (!quote?.quote || !quote.requestId) return null;
                    const next = { input, data: quote, cart };
                    // Persist the precise request before sending it, including across reloads or tabs.
                    try { localStorage.setItem(confirmationKey, JSON.stringify(next)); }
                    catch { setError('ذخیرهٔ شناسهٔ سفارش در حافظهٔ مرورگر ممکن نشد.'); return null; }
                    return next;
                });
                if (!attempt) return;
                setRecovery(attempt);
                const { data } = await axios.post<{ orders: Receipt[] }>('/shop/checkout/confirm', {
                    ...JSON.parse(attempt.input), quote: attempt.data.quote, requestId: attempt.data.requestId,
                }, { headers, timeout: 30_000 });
                if (!validCheckoutReceipt(data?.orders)) { setError(checkoutPendingMessage); return; }
                const completed = attempt;
                await withCheckoutLock(confirmationKey, () => {
                    if (readConfirmation(confirmationKey)?.data.requestId !== completed.data.requestId) return;
                    completeCart?.(completed.cart);
                    localStorage.removeItem(confirmationKey);
                    localStorage.removeItem(storageKey);
                });
                setRecovery(readConfirmation(confirmationKey));
                setReceipt(data.orders);
            }
        } catch (err) {
            if (attempt && axios.isAxiosError(err) && err.response?.status === 409) {
                const rejected = attempt;
                await withCheckoutLock(confirmationKey, () => {
                    if (readConfirmation(confirmationKey)?.data.requestId === rejected.data.requestId) {
                        localStorage.removeItem(confirmationKey);
                        localStorage.setItem(storageKey, JSON.stringify({ input: rejected.input,
                            data: { requestId: rejected.data.requestId, quote: null, orders: [] } }));
                    }
                });
                setRecovery(readConfirmation(confirmationKey));
                setCalculated(undefined);
            }
            setError(axios.isAxiosError(err) && err.response?.data?.message
                || (attempt ? checkoutPendingMessage : 'عملیات سفارش انجام نشد.'));
        } finally {
            inFlight.current = false;
            setPending(undefined);
        }
    }

    useEffect(() => {
        if (items === '[]') return;
        const controller = new AbortController();
        setLoading(true);
        setResult(undefined);
        setError('');
        axios.post<Checkout>('/shop/checkout/groups', { items: JSON.parse(items) }, {
            signal: controller.signal, headers: { Accept: 'application/json' },
        }).then(({ data }) => setResult(data))
            .catch((err) => {
                if (!controller.signal.aborted) setError(
                    axios.isAxiosError(err) && err.response?.data?.message || 'بازبینی سبد انجام نشد.',
                );
            }).finally(() => { if (!controller.signal.aborted) setLoading(false); });
        return () => controller.abort();
    }, [items, retry]);

    return <div className="shop-shell shop-detail">
        <Link href="/shop" className="shop-back">بازگشت به فروشگاه</Link>
        <h1>بازبینی سفارش</h1>
        {receipt.length > 0 ? <Alert type="success" showIcon message="سفارش‌ها ثبت شدند"
            description={<Space direction="vertical">
                {receipt.map((order) => <div key={order.OrderID}>{order.BrandName} · سفارش {order.OrderID}</div>)}
                <Link href="/shop/orders">سفارش‌های من</Link>
            </Space>} /> : !cart.lines.length && !recovery ? <Empty description="سبد خرید خالی است." /> :
            <Space direction="vertical" size="middle" style={{ width: '100%', textAlign: 'start' }}>
                <Card loading={loading} title="خلاصه سبد">
                    <p>نحوه پرداخت {cart.payment === 'CASH' ? 'نقدی' : cart.payment === 'NON_CASH' ? 'غیرنقدی' : 'انتخاب نشده'}</p>
                    {cart.notes && <p>توضیحات سفارش {cart.notes}</p>}
                    <List dataSource={cart.lines} renderItem={({ product, unit, quantity }) =>
                        <List.Item>{product.Name} · {digits.format(quantity)} × {unit.Name}</List.Item>} />
                </Card>
                {error && <Alert type="error" showIcon message={error}
                    action={<Button onClick={() => setRetry((value) => value + 1)}>تلاش دوباره</Button>} />}
                {result?.groups.map((group) => <Card key={group.BrandID} title={group.BrandName}>
                    <p>تأمین‌کننده {group.SupplierName}</p>
                    <p>مسئول سفارش {group.ResponsibleName}</p>
                    <List dataSource={result.lines.filter((line) => line.BrandID === group.BrandID)} renderItem={(line) =>
                        <List.Item key={line.LineID}>
                            {line.ProductName} · {digits.format(line.Quantity)} × {line.UnitName}
                        </List.Item>} />
                </Card>)}
                {quote?.orders.map((order) => <Card key={order.group.BrandID} title={'محاسبه نهایی · ' + order.group.BrandName}>
                    <List dataSource={order.lines} renderItem={(line) => <List.Item>
                        {line.ProductName} · {line.UnitPrice == null ? 'قیمت معتبر موجود نیست' : amount(line.UnitPrice) + ' برای هر ' + line.UnitName}
                    </List.Item>} />
                    {order.awards.map((gift) => <p key={gift.RuleID + ':' + gift.GiftProductID}>
                        جایزه {digits.format(BigInt(gift.GiftQuantity))} {gift.GiftUnit} {gift.GiftProductName}
                    </p>)}
                    {order.summary && <>
                        <p>مبلغ خرید {amount(order.summary.GrossRial)}</p>
                        <p>تخفیف اقلام {amount(order.summary.LineDiscountRial)}</p>
                        <p>تخفیف کل سفارش {amount(order.summary.OrderDiscountRial)}</p>
                        <strong>قابل پرداخت {amount(order.summary.PayableRial)}</strong>
                    </>}
                    {!order.complete && <Alert type="warning" showIcon message="محاسبه مالی ناقص است." />}
                </Card>)}
                {recovery && <Alert type="info" showIcon message={checkoutPendingMessage} />}
                {(result || recovery) && <Space wrap>
                    <Button type="primary" disabled={!cart.payment || !!pending || !!recovery} loading={pending === 'calculate'} onClick={() => void submit('calculate')}>محاسبه نهایی</Button>
                    <Button disabled={(!recovery && !quote?.quote) || !!pending} loading={pending === 'confirm'} onClick={() => void submit('confirm')}>{recovery ? 'بررسی نتیجهٔ ثبت' : 'تأیید و ثبت سفارش‌ها'}</Button>
                </Space>}
            </Space>}
    </div>;
}

export default function CheckoutPage() {
    return <ShopLayout><Head title="بازبینی سفارش" /><CheckoutContents /></ShopLayout>;
}
