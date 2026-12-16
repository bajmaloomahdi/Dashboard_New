import { Head } from '@inertiajs/react';
import ShopLayout, { digits } from './ShopLayout';
import { Card, Empty, Space } from 'antd';
import { OrderBreakdown, type OrderCalculation } from '../../Visitor/OrderBreakdown';

export type ConfirmedOrder = { OrderID: string; BrandName: string; SupplierName: string; ResponsibleName: string;
    CustomerName: string; PayableRial: string; Notes?: string; details: OrderCalculation;
};

export function ConfirmedOrders({ orders, incoming = false }: { orders: ConfirmedOrder[]; incoming?: boolean }) {
    return orders.length === 0 ? <Empty description="سفارشی ثبت نشده است." /> :
        <Space direction="vertical" size="middle" style={{ width: '100%', textAlign: 'start' }}>
            {orders.map((order) => <Card key={order.OrderID} title={'سفارش ' + digits.format(BigInt(order.OrderID)) + ' · ' + order.BrandName}
                extra={<strong>{digits.format(BigInt(order.PayableRial))} ریال</strong>}>
                <p>{incoming ? 'مشتری ' + order.CustomerName : 'تأمین‌کننده ' + order.SupplierName}</p>
                <p>مسئول سفارش {order.ResponsibleName}</p>
                {order.Notes && <p>توضیحات {order.Notes}</p>}
                <OrderBreakdown order={order.details} money={value => digits.format(BigInt(value)) + ' ریال'} />
            </Card>)}
        </Space>;
}

export default function Orders({ orders }: { orders: ConfirmedOrder[] }) {
    return <ShopLayout>
        <Head title="سفارش‌های من" />
        <div className="shop-shell shop-detail"><h1>سفارش‌های من</h1><ConfirmedOrders orders={orders} /></div>
    </ShopLayout>;
}
