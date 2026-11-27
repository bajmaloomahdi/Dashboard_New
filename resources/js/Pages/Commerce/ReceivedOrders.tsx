import { FileTextOutlined } from '@ant-design/icons';
import { Head } from '@inertiajs/react';
import { Button, Card, Modal, Space, Table, type TableColumnsType } from 'antd';
import { useState } from 'react';
import { distinctOptions, FilterHeader, filterHeaderCss, MultiSelectFilterInput, TextFilterInput, useColumnFilters } from '../../Components/Crm/tableFilters';
import { applyGridColumnSettings, useGridColumnSettings } from '../../Components/GridColumnSettings';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import { gregorianToJalaliDisplay } from '../../Utils/jalali';
import { ConfirmedOrders, type ConfirmedOrder } from '../Shop/Orders';
import { digits } from '../Shop/ShopLayout';

type IncomingOrder = ConfirmedOrder & { CreatedAt?: string };
const date = (row: IncomingOrder) => gregorianToJalaliDisplay(row.CreatedAt ?? null);
const compareInteger = (left: string, right: string) => {
    const a = BigInt(left);
    const b = BigInt(right);
    return a < b ? -1 : a > b ? 1 : 0;
};

export default function ReceivedOrders({ orders }: { orders: IncomingOrder[] }) {
    const [selected, setSelected] = useState<IncomingOrder>();
    const [page, setPage] = useState(1);
    const textColumns = {
        OrderID: 'شماره سفارش',
        CustomerName: 'مشتری',
        SupplierName: 'تأمین‌کننده',
        ResponsibleName: 'مسئول سفارش',
    } as const;
    const filters = useColumnFilters(orders, {
        OrderID: { mode: 'text', get: row => row.OrderID },
        CustomerName: { mode: 'text', get: row => row.CustomerName },
        SupplierName: { mode: 'text', get: row => row.SupplierName },
        ResponsibleName: { mode: 'text', get: row => row.ResponsibleName },
        BrandName: { mode: 'exact', get: row => row.BrandName },
        date: { mode: 'exact', get: date },
    });
    const textColumn = (key: keyof typeof textColumns, width: number) => ({
        key, dataIndex: key, width,
        title: <FilterHeader label={textColumns[key]}><TextFilterInput value={filters.values[key]}
            onChange={value => { filters.setValue(key, value); setPage(1); }} /></FilterHeader>,
        sorter: (a: IncomingOrder, b: IncomingOrder) => key === 'OrderID'
            ? compareInteger(a.OrderID, b.OrderID) : (a[key] ?? '').localeCompare(b[key] ?? '', 'fa'),
    });
    const selectHeader = (key: 'date' | 'BrandName', label: string, get: (row: IncomingOrder) => string) =>
        <FilterHeader label={label}><MultiSelectFilterInput label={label} value={filters.selections[key]}
            options={distinctOptions(orders, get)} onChange={values => { filters.setSelection(key, values); setPage(1); }} /></FilterHeader>;
    const columns: TableColumnsType<IncomingOrder> = [
        textColumn('OrderID', 135),
        textColumn('CustomerName', 185),
        { key: 'BrandName', dataIndex: 'BrandName', title: selectHeader('BrandName', 'برند', row => row.BrandName),
            width: 145, sorter: (a, b) => a.BrandName.localeCompare(b.BrandName, 'fa') },
        textColumn('SupplierName', 185),
        textColumn('ResponsibleName', 185),
        { key: 'date', title: selectHeader('date', 'تاریخ ثبت', date), width: 145,
            render: (_, row) => date(row) || '—', sorter: (a, b) => (a.CreatedAt ?? '').localeCompare(b.CreatedAt ?? '') },
        { key: 'PayableRial', title: 'قابل پرداخت (ریال)', width: 155,
            render: (_, row) => digits.format(BigInt(row.PayableRial)), sorter: (a, b) => compareInteger(a.PayableRial, b.PayableRial) },
        { key: 'details', title: 'عملیات', width: 100, render: (_, row) =>
            <Button size="small" onClick={() => setSelected(row)} aria-label={'جزئیات سفارش ' + row.OrderID}>جزئیات</Button> },
    ];
    const settings = useGridColumnSettings('commerce.received-orders.list', columns.map(column => String(column.key)));
    return <MainLayout>
        <Head title="سفارش‌های دریافتی" />
        <PageHeader title="سفارش‌های دریافتی" icon={<FileTextOutlined />} />
        <Card>
            <Space wrap style={{ marginBottom: 16 }}>
                <span>{digits.format(filters.filtered.length)} سفارش</span>
                <Button size="small" disabled={!filters.hasAny} onClick={() => { filters.clear(); setPage(1); }}>پاک‌کردن فیلترهای جدول</Button>
                {settings.control}
            </Space>
            <Table rowKey="OrderID" size="middle" tableLayout="fixed" scroll={{ x: 1235 }}
                columns={applyGridColumnSettings(columns, settings)} dataSource={filters.filtered}
                locale={{ emptyText: filters.hasAny ? 'سفارشی با این فیلترها پیدا نشد.' : 'سفارشی ثبت نشده است.' }}
                pagination={{ current: page, defaultPageSize: 20, showSizeChanger: true, pageSizeOptions: [10, 20, 50, 100] }}
                onChange={(pagination, _, __, extra) => setPage(extra.action === 'sort' ? 1 : pagination.current ?? 1)} />
            <style>{filterHeaderCss}</style>
        </Card>
        <Modal open={!!selected} title="جزئیات سفارش" width={760} onCancel={() => setSelected(undefined)}
            footer={<Button onClick={() => setSelected(undefined)}>بستن</Button>}>
            {selected && <ConfirmedOrders orders={[selected]} incoming />}
        </Modal>
    </MainLayout>;
}
