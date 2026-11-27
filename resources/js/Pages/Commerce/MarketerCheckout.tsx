import OrderSimulator from './OrderSimulator';

export default function MarketerCheckout({ orderDate }: { orderDate: string }) {
    return <OrderSimulator checkoutDate={orderDate} />;
}
