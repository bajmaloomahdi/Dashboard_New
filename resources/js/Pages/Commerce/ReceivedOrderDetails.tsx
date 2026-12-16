import { Alert, Button, Descriptions, Divider, Form, Input, Modal, Space, Spin, Tag, theme } from 'antd';
import Table from '../../Components/GridTable';
import axios from 'axios';
import { useEffect, useRef, useState } from 'react';
import { gregorianToJalaliDisplay } from '../../Utils/jalali';
import { messageRequestId } from '../../Utils/messageRequestId';
import { orderStatusLabels, type OrderStatus } from '../../Visitor/orderStatus';
import type { IncomingOrder } from './ReceivedOrders';

const colors = { PENDING: 'orange', APPROVED: 'green', REJECTED: 'red' };
const actions = { PENDING: 'بازگرداندن به وضعیت در انتظار تأیید', APPROVED: 'تأیید سفارش', REJECTED: 'رد سفارش' };
const digits = new Intl.NumberFormat('fa-IR');

export function OrderStatusTag({ status }: { status: OrderStatus }) {
    return <Tag color={colors[status]} style={{ marginInlineEnd: 0 }}>{orderStatusLabels[status] ?? status}</Tag>;
}

type History = {
    StatusVersion: number; PreviousStatus: OrderStatus; NewStatus: OrderStatus;
    ChangedBy: number; ChangedByName: string | null; ChangedAt: string; Reason: string | null;
};
type Details = {
    order: IncomingOrder; status: OrderStatus; version: number;
    actions: Record<OrderStatus, boolean>; history: History[];
    products: Record<number, { ProductCode: string; BrandName: string | null }>;
};
type Item = {
    id: number; gift: boolean; code?: string; name: string; brand: string; unit: string;
    quantity: string | number; base?: string; unitPrice?: string | null;
    gross?: string; discount?: string; orderDiscount?: string; net?: string;
};
const paymentLabels: Record<string, string> = { CASH: 'نقدی', NON_CASH: 'غیرنقدی' };
const channels: Record<string, string> = { SHOP: 'مشتری', MARKETER: 'بازاریاب' };
const timestamp = (value: string) => [gregorianToJalaliDisplay(value), value.match(/\d{2}:\d{2}(?::\d{2})?/)?.[0]]
    .filter(Boolean).join(' · ');
const number = (value: string | number | undefined | null) => value == null ? '—' : digits.format(BigInt(value));

function orderItems({ order, products }: Details): Item[] {
    const snapshot = order.details;
    const groups = snapshot.segments?.length ? snapshot.segments : [snapshot];
    const items: Omit<Item, 'id'>[] = groups.flatMap(group => {
        const byLine = new Map((group.financial ?? []).map(line => [Number(line.LineID), line]));
        const orderRule = group.discounts?.find(discount => discount.AppliesTo === 'ORDER');
        const orderShares = new Map((group.allocations ?? []).filter(allocation =>
            orderRule && Number(allocation.RuleID) === Number(orderRule.RuleID) && allocation.AllocatedRial != null)
            .map(allocation => [Number(allocation.LineID), allocation.AllocatedRial!]));
        const purchases = (group.lines ?? []).map((line, index) => {
            const candidate = byLine.get(index + 1);
            const amounts = candidate && Number(candidate.ProductID) === Number(line.ProductID)
                && Number(candidate.UnitID) === Number(line.UnitID) ? candidate : undefined;
            const share = amounts?.OrderDiscountRial ?? orderShares.get(index + 1);
            const net = amounts?.PayableRial ?? (amounts?.NetRial != null && share != null
                ? (BigInt(amounts.NetRial) - BigInt(share)).toString() : amounts?.NetRial);
            return {
                gift: false, code: line.ProductCode ?? products[line.ProductID]?.ProductCode, name: line.ProductName,
                brand: group.group.BrandName, unit: line.UnitName, quantity: line.Quantity,
                base: amounts?.BaseQuantity ?? line.BaseQuantity, unitPrice: line.UnitPrice,
                gross: amounts?.Gross, discount: amounts?.LineDiscount, orderDiscount: share, net,
            };
        });
        const gifts = (group.awards ?? []).map(award => ({
            gift: true, code: award.GiftProductID == null ? undefined : products[award.GiftProductID]?.ProductCode,
            name: award.GiftProductName,
            brand: (award.GiftProductID == null ? null : products[award.GiftProductID]?.BrandName) ?? group.group.BrandName,
            unit: award.GiftUnit,
            quantity: award.GiftQuantity, base: award.GiftBaseQuantity,
        }));
        return [...purchases, ...gifts];
    });
    return items.map((item, index) => ({ ...item, id: index + 1 }));
}

function errorText(error: unknown, fallback: string) {
    return axios.isAxiosError(error) ? error.response?.data?.message ?? fallback : fallback;
}

export default function ReceivedOrderDetails({ orderId, onClose, onChanged }: {
    orderId: string; onClose: () => void; onChanged: () => void;
}) {
    const { token } = theme.useToken();
    const [details, setDetails] = useState<Details>();
    const [revision, setRevision] = useState(0);
    const [loading, setLoading] = useState(true);
    const [issue, setIssue] = useState('');
    const [target, setTarget] = useState<OrderStatus>();
    const [reason, setReason] = useState('');
    const [saving, setSaving] = useState(false);
    const request = useRef<{ payload: string; id: string } | undefined>(undefined);
    const url = '/commerce/received-orders/' + orderId;

    useEffect(() => {
        const controller = new AbortController();
        setLoading(true);
        axios.get<Details>(url, { signal: controller.signal, headers: { Accept: 'application/json' } })
            .then(response => { if (!controller.signal.aborted) setDetails(response.data); })
            .catch(error => {
                if (!controller.signal.aborted) {
                    setDetails(undefined);
                    setIssue(errorText(error, 'دریافت جزئیات سفارش انجام نشد.'));
                }
            })
            .finally(() => { if (!controller.signal.aborted) setLoading(false); });
        return () => controller.abort();
    }, [url, revision]);

    async function confirm() {
        if (!details || !target || saving || (target !== 'APPROVED' && !reason.trim())) return;
        const payload = { status: target, version: details.version, reason: reason.trim() || null };
        const key = JSON.stringify(payload);
        if (request.current?.payload !== key) request.current = { payload: key, id: messageRequestId() };
        setSaving(true);
        setIssue('');
        try {
            await axios.patch(url + '/status', { ...payload, requestId: request.current.id }, { headers: { Accept: 'application/json' } });
            setTarget(undefined);
            setRevision(value => value + 1);
            onChanged();
        } catch (error) {
            setIssue(errorText(error, 'تغییر وضعیت انجام نشد. دوباره تلاش کنید.'));
            if (axios.isAxiosError(error) && error.response?.status === 409) {
                setTarget(undefined);
                setRevision(value => value + 1);
                onChanged();
            }
        } finally {
            setSaving(false);
        }
    }

    const order = details?.order;
    const rows = details ? orderItems(details) : [];
    const summary = order?.details.summary;
    const available = details ? (Object.keys(actions) as OrderStatus[]).filter(status =>
        details.actions[status] && (details.status === 'PENDING' ? status !== 'PENDING' : status === 'PENDING')) : [];
    return <Modal open onCancel={onClose} closable={!saving} maskClosable={!saving} keyboard={!saving}
        title={'جزئیات سفارش ' + orderId} width={1420}
        footer={<Space wrap>
            <Button onClick={onClose} disabled={saving}>بستن</Button>
            {available.map(status => <Button key={status} type={status === 'APPROVED' ? 'primary' : 'default'}
                danger={status === 'REJECTED'} disabled={loading || saving} onClick={() => {
                    setIssue('');
                    setReason('');
                    setTarget(status);
                }}>{actions[status]}</Button>)}
        </Space>}>
        {issue && !target && <Alert type="error" showIcon message={issue} />}
        {loading && <Spin size="small" />}
        {order && details && <>
            <Descriptions bordered size="small" column={{ xs: 1, sm: 2, lg: 3 }} items={[
                { label: 'شماره سفارش', children: order.OrderID },
                { label: 'زمان ثبت', children: timestamp(order.CreatedAt) },
                { label: 'وضعیت فعلی', children: <OrderStatusTag status={details.status} /> },
                { label: 'مشتری', children: order.CustomerName },
                { label: 'کد مشتری', children: order.CustomerCode },
                { label: 'فروشنده', children: order.OperationalSellerName },
                { label: 'تأمین‌کننده', children: order.SupplierName },
                { label: 'برندها', children: order.BrandName },
                { label: 'بازاریاب', children: order.MarketerName ?? '—' },
                { label: 'روش ثبت', children: channels[order.Channel] ?? order.Channel },
                { label: 'روش پرداخت', children: paymentLabels[order.Payment] ?? order.Payment },
                ...(order.Notes ? [{ label: 'توضیحات', children: order.Notes }] : []),
            ]} />
            <Divider>اقلام سفارش</Divider>
            <Table<Item> rowKey="id" size="small" pagination={false} scroll={{ x: 1220 }} dataSource={rows}
                onRow={row => row.gift ? { style: { background: token.colorInfoBg } } : {}}
                columns={[
                    { title: 'ردیف', dataIndex: 'id', width: 52, render: number },
                    { title: 'کد کالا', dataIndex: 'code', width: 82, render: value => value ?? '—' },
                    { title: 'نام کالا', dataIndex: 'name', width: 185 },
                    { title: 'برند', dataIndex: 'brand', width: 100 },
                    { title: 'نوع ردیف', dataIndex: 'gift', width: 72, render: gift => gift ? <Tag color="purple">جایزه</Tag> : 'خرید' },
                    { title: 'بسته‌بندی', dataIndex: 'unit', width: 88 },
                    { title: 'تعداد بسته', dataIndex: 'quantity', width: 75, render: number },
                    { title: 'واحد پایه', dataIndex: 'base', width: 75, render: number },
                    { title: 'قیمت واحد', dataIndex: 'unitPrice', width: 96, render: number },
                    { title: 'مبلغ اولیه', dataIndex: 'gross', width: 96, render: number },
                    { title: 'تخفیف ردیف', dataIndex: 'discount', width: 96, render: number },
                    { title: 'سهم تخفیف کل', dataIndex: 'orderDiscount', width: 112, render: number },
                    { title: 'مبلغ خالص ردیف', dataIndex: 'net', width: 112, render: number },
                ]} />
            <Divider>خلاصه مالی (ریال)</Divider>
            <Descriptions bordered size="small" column={{ xs: 1, sm: 2, lg: 3 }} items={[
                { label: 'اقلام خرید', children: number(rows.filter(row => !row.gift).length) },
                { label: 'اقلام جایزه', children: number(rows.filter(row => row.gift).length) },
                { label: 'مبلغ ناخالص', children: number(summary?.GrossRial) },
                { label: 'مجموع تخفیف ردیفی', children: number(summary?.LineDiscountRial) },
                { label: 'تخفیف کل سفارش', children: number(summary?.OrderDiscountRial) },
                { label: 'مجموع تخفیف‌ها', children: number(order.DiscountRial) },
                { label: 'مبلغ قابل پرداخت', children: <strong>{number(order.PayableRial)}</strong> },
            ]} />
            <Divider>تاریخچه وضعیت</Divider>
            <Table<History> rowKey="StatusVersion" size="small" pagination={false} scroll={{ x: 640 }} dataSource={details.history}
                locale={{ emptyText: 'تغییر وضعیتی ثبت نشده است.' }} columns={[
                    { title: 'زمان', dataIndex: 'ChangedAt', render: timestamp },
                    { title: 'کاربر', render: (_, row) => row.ChangedByName ?? row.ChangedBy },
                    { title: 'وضعیت قبلی', dataIndex: 'PreviousStatus', render: status => <OrderStatusTag status={status} /> },
                    { title: 'وضعیت جدید', dataIndex: 'NewStatus', render: status => <OrderStatusTag status={status} /> },
                    { title: 'دلیل یا توضیح', dataIndex: 'Reason', render: value => value ?? '—' },
                ]} />
        </>}
        {target && <Modal open title={actions[target]} confirmLoading={saving} onOk={() => void confirm()}
            onCancel={() => { if (!saving) setTarget(undefined); }} cancelButtonProps={{ disabled: saving }}
            okText="تأیید نهایی" cancelText="انصراف" okButtonProps={{ disabled: target !== 'APPROVED' && !reason.trim() }}>
            <p>تغییر وضعیت سفارش {orderId} به «{orderStatusLabels[target]}» را تأیید می‌کنید؟</p>
            <Form layout="vertical">
                <Form.Item label={target === 'APPROVED' ? 'توضیحات اختیاری' : 'دلیل تغییر وضعیت'} required={target !== 'APPROVED'}>
                    <Input.TextArea value={reason} onChange={event => setReason(event.target.value)} maxLength={1000} disabled={saving} />
                </Form.Item>
            </Form>
            {issue && <Alert type="error" showIcon message={issue} />}
        </Modal>}
    </Modal>;
}
