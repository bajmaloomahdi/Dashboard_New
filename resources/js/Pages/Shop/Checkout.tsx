import { Head, Link, usePage } from '@inertiajs/react';
import { Alert, Button, Card, Empty, List, Space } from 'antd';
import axios from 'axios';
import { useEffect, useState } from 'react';
import ShopLayout, { digits, useCompleteShopCart, useShopCart } from './ShopLayout';

type Group = { BrandID: number; BrandName: string; SupplierName: string; ResponsibleName: string };
type Line = { LineID: number; BrandID: number; ProductName: string; UnitName: string; Quantity: number; UnitPrice?: string | null };
type Checkout = { groups: Group[]; lines: Line[] };
type OfferResult = { group: Group; lines: Line[]; complete: boolean;
    awards: { RuleID: number; GiftProductID: number; GiftProductName: string; GiftUnit: string; GiftQuantity: string }[];
    discounts: { RuleID: number; DiscountRial: string }[];
    summary: { GrossRial: string; LineDiscountRial: string; OrderDiscountRial: string; PayableRial: string } | null };
type Calculation = { orders: OfferResult[]; quote: string | null; requestId: string };
type Receipt = { OrderID: string; BrandName: string };
const amount = (value: string | number) => digits.format(BigInt(value)) + ' ریال';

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
    const [calculated, setCalculated] = useState<{ input: string; data: Calculation }>();
    const [pending, setPending] = useState<'calculate' | 'confirm'>();
    const [receipt, setReceipt] = useState<Receipt[]>([]);
    const quote = calculated?.input === input ? calculated.data : undefined;

    useEffect(() => {
        try {
            const saved = JSON.parse(localStorage.getItem(storageKey) ?? 'null');
            if (saved?.input === input) setCalculated(saved);
        } catch { /* Storage may be unavailable. */ }
    }, [storageKey, input]);

    async function submit(action: 'calculate' | 'confirm') {
        if (pending || action === 'confirm' && !quote?.quote) return;
        setPending(action);
        setError('');
        try {
            const headers = { Accept: 'application/json' };
            if (action === 'calculate') {
                const { data } = await axios.post<Calculation>('/shop/checkout/calculate', JSON.parse(input), { headers });
                const next = { input, data };
                setCalculated(next);
                try { localStorage.setItem(storageKey, JSON.stringify(next)); } catch { /* Optional recovery. */ }
            } else {
                const { data } = await axios.post<{ orders: Receipt[] }>('/shop/checkout/confirm', {
                    ...JSON.parse(input), quote: quote?.quote, requestId: quote?.requestId,
                }, { headers });
                setReceipt(data.orders);
                completeCart?.(cart);
                try { localStorage.removeItem(storageKey); } catch { /* Optional recovery. */ }
            }
        } catch (err) {
            setError(axios.isAxiosError(err) && err.response?.data?.message || 'عملیات سفارش انجام نشد.');
        } finally {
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
            </Space>} /> : !cart.lines.length ? <Empty description="سبد خرید خالی است." /> :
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
                {result && <Space wrap>
                    <Button type="primary" disabled={!cart.payment || !!pending} loading={pending === 'calculate'} onClick={() => void submit('calculate')}>محاسبه نهایی</Button>
                    <Button disabled={!quote?.quote || !!pending} loading={pending === 'confirm'} onClick={() => void submit('confirm')}>تأیید و ثبت سفارش‌ها</Button>
                </Space>}
            </Space>}
    </div>;
}

export default function CheckoutPage() {
    return <ShopLayout><Head title="بازبینی سفارش" /><CheckoutContents /></ShopLayout>;
}
