import DatePicker, { type DateObject } from 'react-multi-date-picker';
import persian from 'react-date-object/calendars/persian';
import persianFa from 'react-date-object/locales/persian_fa';
import { dateToGregorianISO } from '../Utils/jalali';
import { OrderBreakdown, type OrderCalculation } from './OrderBreakdown';
import { filterOrderHistory, orderDateLabel } from './orderHistory';
import { ordersFromReceipt } from './orderNavigation';
import { orderStatusLabels, type OrderStatus } from './orderStatus';
import { useState } from 'react';

export type Order = { OrderID: string; BrandName: string; CreatedAt: string; PayableRial: string;
    CustomerName: string; CustomerCode?: string; ItemCount?: number; SupplierName?: string; OperationalSellerName?: string; RegisteredByName?: string;
    Status: OrderStatus | 'CONFIRMED'; StatusChangedAt?: string | null; RejectionReason?: string | null; details: OrderCalculation };
type SellerOption = { value: string; label: string };
export type OrderHistoryPage = { orders: Order[]; total: number; pageSize: number; options?: { sellers?: SellerOption[] } };
const digits = new Intl.NumberFormat('fa-IR');
const codeDigits = new Intl.NumberFormat('fa-IR', { useGrouping: false });

type Props = {
    history: { data?: Order[]; loading: boolean; error?: string; retry: () => void };
    receiptIds: string[];
    showAll: () => void;
    search: string;
    onSearch: (value: string) => void;
    dates: DateObject[];
    onDates: (value: DateObject[], from: string | null, through: string | null) => void;
    money: (value: string | number) => string;
    issue: string;
    locked: boolean;
    canRepeat: (order: Order) => boolean;
    repeat: (orderId: string, brandId?: number) => Promise<void>;
    seller?: { options: SellerOption[]; value: string; onChange: (value: string) => void;
        search: string; onSearch: (value: string) => void; loading: boolean; error?: string };
    pagination?: { page: number; pageSize: number; total: number; onPage: (page: number) => void;
        status: string; onStatus: (value: string) => void };
};

export default function OrderHistoryPanel({
    history, receiptIds, showAll, search, onSearch, dates, onDates, money, issue, locked, canRepeat, repeat, pagination, seller,
}: Props) {
    const showingReceipt = receiptIds.length > 0;
    const [status, setStatus] = useState('');
    function changeDates(value: DateObject[]) {
        onDates(value, dateToGregorianISO(value[0]?.toDate() ?? null), dateToGregorianISO(value[1]?.toDate() ?? null));
    }
    const orders = history.data && (showingReceipt
        ? ordersFromReceipt(history.data, receiptIds)
        : pagination ? history.data
        : filterOrderHistory(history.data, search, dateToGregorianISO(dates[0]?.toDate() ?? null),
            dateToGregorianISO(dates[1]?.toDate() ?? null)).filter(order => !status || order.Status === status));

    return <section className="v-panel">
        {showingReceipt ? <div className="v-orders-selection">
            <h2>{receiptIds.length === 1 ? 'جزئیات سفارش' : 'جزئیات سفارش‌های رسید'}</h2>
            <button className="v-outline" type="button" onClick={showAll}>همه سفارش‌ها</button>
        </div> : <>
            <label>جست‌وجوی سفارش<input value={search} placeholder={seller ? 'شماره سفارش یا نام فروشنده' : 'شماره، برند یا مشتری'}
                onChange={event => onSearch(event.target.value)} /></label>
            {seller && <>
                <label>جست‌وجوی فروشنده<input value={seller.search} placeholder="نام یا کد فروشنده"
                    onChange={event => seller.onSearch(event.target.value)} /></label>
                <label>فروشنده<select value={seller.value} onChange={event => seller.onChange(event.target.value)}>
                    <option value="">همه فروشندگان</option>{seller.options.map(option => <option key={option.value} value={option.value}>{option.label}</option>)}
                </select></label>
                <small role="status">{seller.loading ? 'در حال جست‌وجو…' : seller.error ?? (seller.options.length ? '' : 'فروشنده‌ای پیدا نشد.')}</small>
            </>}
            <label>وضعیت سفارش<select value={pagination?.status ?? status} onChange={event =>
                (pagination?.onStatus ?? setStatus)(event.target.value)}>
                <option value="">همه وضعیت‌ها</option>
                {pagination
                    ? Object.entries(orderStatusLabels).map(([key, label]) => <option key={key} value={key}>{label}</option>)
                    : <option value="CONFIRMED">ثبت‌شده</option>}
            </select></label>
            <label htmlFor="visitor-order-dates">بازهٔ تاریخ ثبت</label>
            <div className="v-order-date">
                <DatePicker id="visitor-order-dates" value={dates} onChange={value => changeDates(value ?? [])}
                    range calendar={persian} locale={persianFa} format="YYYY/MM/DD" calendarPosition="bottom-right"
                    placeholder="انتخاب از تقویم شمسی" inputClass="v-order-date-input" />
                {dates.length > 0 && <button className="v-outline" type="button" onClick={() => changeDates([])}>پاک کردن</button>}
            </div>
        </>}
        {history.loading && <p role="status">در حال دریافت سفارش‌ها…</p>}
        {history.error && <p className="v-error" role="alert">{history.error} <button onClick={history.retry}>تلاش دوباره</button></p>}
        {issue && <p className="v-error" role="alert">{issue}</p>}
        {orders?.map((order, index) => {
            const date = orderDateLabel(order.CreatedAt);
            return <details className="v-order" key={order.OrderID + (showingReceipt ? ':receipt' : '')} open={showingReceipt && index === 0}>
                <summary>{order.OperationalSellerName ?? order.details?.group?.OperationalSellerName ?? order.SupplierName ?? order.BrandName} · سفارش {order.OrderID}
                    <small className="v-order-date-label">{order.BrandName}</small>
                    {date && <small className="v-order-date-label">ثبت {date}</small>}
                    <small className="v-order-date-label">{order.Status === 'CONFIRMED'
                        ? (pagination ? orderStatusLabels.PENDING : 'ثبت‌شده') : orderStatusLabels[order.Status]}</small>
                    {order.StatusChangedAt && <small className="v-order-date-label">آخرین تغییر وضعیت {orderDateLabel(order.StatusChangedAt)}</small>}
                    {order.CustomerCode && <small className="v-order-date-label">{order.CustomerName} · کد مشتری {codeDigits.format(BigInt(order.CustomerCode))}</small>}
                    {order.RegisteredByName && <small className="v-order-date-label">ثبت‌کننده {order.RegisteredByName}</small>}
                    {order.ItemCount != null && <small className="v-order-date-label">{digits.format(order.ItemCount)} قلم</small>}
                    <b>{money(order.PayableRial)}</b>
                </summary>
                <p>مشتری {order.CustomerName}</p>
                {order.details?.group?.OperationalSellerName && <p>فروشنده {order.details.group.OperationalSellerName}</p>}
                <p>تأمین‌کننده {order.SupplierName || order.details?.group?.SupplierName || '—'}</p>
                {order.Status === 'REJECTED' && order.RejectionReason && <p>دلیل رد سفارش {order.RejectionReason}</p>}
                {order.details && <OrderBreakdown order={order.details} money={money} />}
                {canRepeat(order) && (order.details?.lines?.length || order.details?.segments?.length) ? (
                    <button className="v-outline" disabled={locked}
                        onClick={() => void repeat(order.OrderID, order.details?.group?.BrandID)}>تکرار و محاسبه دوباره</button>) : null}
            </details>;
        })}
        {orders?.length === 0 && <p>{showingReceipt ? 'جزئیات این سفارش در سوابق قابل مشاهده موجود نیست.'
            : (pagination ? search || dates.length || pagination.status : history.data?.length)
                ? 'سفارشی مطابق فیلترها پیدا نشد.' : 'هنوز سفارشی ثبت نشده است.'}</p>}
        {!showingReceipt && pagination && (pagination.page > 1 || pagination.total > pagination.pageSize) && <div className="v-pagination">
            <button type="button" disabled={pagination.page <= 1 || history.loading} onClick={() => pagination.onPage(pagination.page - 1)}>قبلی</button>
            <span>صفحه {digits.format(pagination.page)}</span>
            <button type="button" disabled={pagination.page * pagination.pageSize >= pagination.total || history.loading}
                onClick={() => pagination.onPage(pagination.page + 1)}>بعدی</button>
        </div>}
    </section>;
}
