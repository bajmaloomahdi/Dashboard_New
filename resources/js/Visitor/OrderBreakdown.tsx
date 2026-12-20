type OrderLine = {
    LineID?: number;
    ProductID: number;
    UnitID: number;
    ProductName: string;
    UnitName: string;
    Quantity: number;
    ProductCode?: string;
    BaseQuantity?: string;
    UnitPrice?: string | null;
};

type LineFinancial = {
    LineID: number;
    ProductID: number;
    UnitID: number;
    Gross: string;
    LineDiscount: string;
    NetRial: string;
    BaseQuantity?: string;
    OrderDiscountRial?: string;
    PayableRial?: string;
};

export type OrderCalculation = {
    group: { BrandID: number; BrandName: string; SupplierName: string; CustomerPartyID?: number; ResponsibleName?: string;
        OperationalSellerName?: string | null; OperationalSellerPartyID?: number; SupplierPartyID?: number };
    lines: OrderLine[];
    financial?: LineFinancial[];
    discounts?: { RuleID: number; AppliesTo: 'LINE' | 'ORDER' }[];
    allocations?: { RuleID: number; LineID: number; AllocatedRial: string | null }[];
    complete: boolean;
    awards: { RuleID: number; GiftProductID?: number; GiftProductName: string; GiftUnit: string; GiftQuantity: string; GiftBaseQuantity?: string }[];
    summary: { GrossRial: string; LineDiscountRial: string; OrderDiscountRial: string; PayableRial: string } | null;
    segments?: OrderCalculation[];
};

const digits = new Intl.NumberFormat('fa-IR');

export function payableForAllBrands(orders: OrderCalculation[]) {
    if (!orders.length || orders.some(order => !order.complete || !order.summary)) return undefined;
    return orders.reduce((total, order) => total + BigInt(order.summary!.PayableRial), 0n).toString();
}

export function OrderBreakdown({ order, money }: { order: OrderCalculation; money: (value: string) => string }) {
    if (order.segments?.length) {
        return <>
            <OrderAmounts summary={order.summary} money={money} />
            {order.segments.map((segment, index) => <section key={segment.group?.BrandID ?? index}>
                {segment.group?.BrandName && <h4>{segment.group.BrandName}</h4>}
                {segment.group?.SupplierName && <p>تأمین‌کننده {segment.group.SupplierName}</p>}
                <OrderBreakdown order={segment} money={money} />
            </section>)}
        </>;
    }
    // Discount lines are numbered within each brand's payload. Checkout lines are numbered within the full cart.
    const financial = new Map((order.financial ?? []).map(line => [Number(line.LineID), line]));
    return <>
        <details className="v-breakdown" open={!order.complete}>
            <summary>جزئیات مبلغ کالاها</summary>
            <ul className="v-breakdown-lines">
                {order.lines?.map((line, index) => {
                    const row = financial.get(index + 1);
                    const amounts = row && Number(row.ProductID) === Number(line.ProductID) && Number(row.UnitID) === Number(line.UnitID) ? row : null;
                    return <li key={line.LineID ?? index}>
                        <strong>{line.ProductName}</strong>
                        <span>{digits.format(line.Quantity)} {line.UnitName}</span>
                        {line.UnitPrice == null
                            ? <span className="v-missing-price">قیمت معتبر موجود نیست</span>
                            : <span>قیمت هر {line.UnitName} {money(line.UnitPrice)}</span>}
                        {amounts && <dl className="v-line-prices">
                            <div><dt>مبلغ ردیف</dt><dd>{money(amounts.Gross)}</dd></div>
                            {BigInt(amounts.LineDiscount) > 0n && <>
                                <div><dt>تخفیف ردیف</dt><dd>{money(amounts.LineDiscount)}</dd></div>
                                <div><dt>خالص ردیف</dt><dd>{money(amounts.NetRial)}</dd></div>
                            </>}
                        </dl>}
                    </li>;
                })}
            </ul>
        </details>
        {order.awards?.length > 0 && <section className="v-breakdown-awards">
            <h4>جوایز سفارش</h4>
            <ul>{order.awards.map((award, index) =>
                <li key={index}>{digits.format(BigInt(award.GiftQuantity))} {award.GiftUnit} {award.GiftProductName}</li>)}</ul>
        </section>}
        <OrderAmounts summary={order.summary} money={money} />
    </>;
}

function OrderAmounts({ summary, money }: { summary: OrderCalculation['summary']; money: (value: string) => string }) {
    const format = (value: string | undefined) => value != null && /^\d+$/.test(String(value)) ? money(value) : '—';
    return summary && <dl className="v-order-amounts">
        <div><dt>جمع کالاها</dt><dd>{format(summary.GrossRial)}</dd></div>
        <div><dt>تخفیف ردیف‌ها</dt><dd>{format(summary.LineDiscountRial)}</dd></div>
        <div><dt>تخفیف کل سفارش</dt><dd>{format(summary.OrderDiscountRial)}</dd></div>
        <div className="v-payable"><dt>مبلغ نهایی</dt><dd>{format(summary.PayableRial)}</dd></div>
    </dl>;
}
