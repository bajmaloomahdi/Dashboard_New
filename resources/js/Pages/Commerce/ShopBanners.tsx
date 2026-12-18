import { PictureOutlined, PlusOutlined } from '@ant-design/icons';
import { Head, Link } from '@inertiajs/react';
import { Alert, Button, Card, Empty, Image, Input, InputNumber, Popconfirm, Space, Tabs } from 'antd';
import axios from 'axios';
import { registerIdleHttpClient } from '../../Utils/idleSession';
import { useRef, useState, type FormEvent } from 'react';
import PageHeader from '../../Components/PageHeader';
import MainLayout from '../../Layouts/MainLayout';

type Placement = 'home' | 'catalog';
type Banner = { id: string; url: string; destination?: string | null; order: number | null; placement?: Placement };
const endpoint = '/commerce/shop-banners';
const api = axios.create({ headers: { Accept: 'application/json' } });
registerIdleHttpClient(api);
const digits = new Intl.NumberFormat('fa-IR');

export default function ShopBanners({ banners }: { banners: Banner[] }) {
    const [allBanners, setItems] = useState(banners);
    const [placement, setPlacement] = useState<Placement>('home');
    const items = allBanners.filter(item => (item.placement ?? 'home') === placement);
    const [files, setFiles] = useState<File[]>([]);
    const [destination, setDestination] = useState('');
    const [linkDrafts, setLinkDrafts] = useState<Record<string, string>>({});
    const [orderDrafts, setOrderDrafts] = useState<Record<string, number | null>>({});
    const [pending, setPending] = useState<string>();
    const [error, setError] = useState('');
    const input = useRef<HTMLInputElement>(null);

    async function change(banner?: Banner, operation?: 'link' | 'order') {
        if (pending || (!banner && !files.length)) return;
        setPending(banner?.id ?? 'upload');
        setError('');
        try {
            const body = new FormData();
            if (!banner) {
                files.forEach((file) => body.append('images[]', file));
                body.append('destination', destination.trim());
                body.append('placement', placement);
            }
            const path = banner ? endpoint + '/' + encodeURIComponent(banner.id) : endpoint;
            const { data } = banner
                ? operation === 'order'
                    ? await api.patch<{ banners: Banner[] }>(path + '/order', { order: orderDrafts[banner.id] })
                    : operation === 'link'
                    ? await api.patch<{ banners: Banner[] }>(path, { destination: linkDrafts[banner.id]?.trim() || null })
                    : await api.delete<{ banners: Banner[] }>(path)
                : await api.post<{ banners: Banner[] }>(path, body);
            setItems(data.banners);
            if (!banner) {
                setFiles([]);
                setDestination('');
                if (input.current) input.current.value = '';
            } else {
                if (operation !== 'link') setOrderDrafts((previous) => {
                    const next = { ...previous };
                    delete next[banner.id];
                    return next;
                });
                if (operation === 'order') return;
                setLinkDrafts((previous) => {
                    const next = { ...previous };
                    delete next[banner.id];
                    return next;
                });
            }
        } catch (err) {
            const errors = axios.isAxiosError(err) && err.response?.data?.errors;
            if (errors?.destination?.[0] || errors?.order?.[0]) {
                setError(errors.destination?.[0] || 'ترتیب نمایش باید عدد صحیح بین ۱ تا ۹۹۹٬۹۹۹ باشد.');
                return;
            }
            setError(axios.isAxiosError(err) && err.response?.status === 422
                ? 'در هر نوبت حداکثر ۱۰ تصویر JPG، PNG یا WebP با حجم هر تصویر تا ۲ مگابایت و هر ضلع تا ۶۰۰۰ پیکسل مجاز است.'
                : 'تغییر بنر ذخیره نشد. دوباره تلاش کنید.');
        } finally {
            setPending(undefined);
        }
    }

    function submit(event: FormEvent<HTMLFormElement>) {
        event.preventDefault();
        void change();
    }

    return <MainLayout>
        <Head title="مدیریت بنرهای فروشگاه" />
        <PageHeader title="مدیریت بنرهای فروشگاه" icon={<PictureOutlined />} />
        <Space direction="vertical" size="middle" style={{ width: '100%' }}>
            <Tabs activeKey={placement} onChange={key => {
                setPlacement(key === 'catalog' ? 'catalog' : 'home');
                setFiles([]);
                setDestination('');
                setError('');
                if (input.current) input.current.value = '';
            }} items={[
                { key: 'home', label: 'صفحه اصلی فروشگاه', disabled: !!pending },
                { key: 'catalog', label: 'تمام محصولات', disabled: !!pending },
            ]} />
            <Card extra={<Link href={placement === 'catalog' ? '/shop?view=products' : '/shop'}>مشاهده صفحه</Link>}>
                <form onSubmit={submit}>
                    <Space wrap align="center">
                        <label htmlFor="commerce-banner-file">تصاویر بنر</label>
                        <input id="commerce-banner-file" ref={input} type="file" multiple accept="image/jpeg,image/png,image/webp"
                            aria-describedby="commerce-banner-format" disabled={!!pending} onChange={(event) => setFiles(Array.from(event.target.files ?? []))} />
                        <Button type="primary" htmlType="submit" icon={<PlusOutlined />}
                            loading={pending === 'upload'} disabled={!files.length || !!pending}>افزودن بنرها</Button>
                    </Space>
                    <p id="commerce-banner-format" style={{ margin: '12px 0 0' }}>حداکثر ۱۰ تصویر JPG، PNG یا WebP در هر نوبت، هر تصویر تا ۲ مگابایت. اندازه پیشنهادی ۲۶۴۰ × ۷۲۰ پیکسل است.</p>
                    <div style={{ marginBlockStart: 12 }}>
                        <label htmlFor="commerce-banner-destination">لینک مقصد مشترک تصاویر انتخابی (اختیاری)</label>
                        <Input id="commerce-banner-destination" dir="ltr" placeholder="/shop/products/123"
                            maxLength={2048} disabled={!!pending} value={destination} onChange={(event) => setDestination(event.target.value)} />
                    </div>
                </form>
            </Card>
            {error && <Alert type="error" showIcon message={error} />}
            <Card title="بنرهای فروشگاه">
                {items.length > 0 && <p>عدد کوچک‌تر زودتر نمایش داده می‌شود. بنرهای بدون شماره پس از بنرهای شماره‌دار می‌آیند.</p>}
                {items.length === 0 ? <Empty description="هنوز بنری اضافه نشده است" /> :
                    <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 280px), 1fr))', gap: 16 }}>
                        {items.map((item, index) => <Card key={item.id} size="small"
                            title={'بنر ' + digits.format(index + 1)}
                            extra={<Popconfirm title="این بنر از فروشگاه حذف شود؟" okText="حذف" cancelText="انصراف"
                                onConfirm={() => change(item)}>
                                <Button danger size="small" loading={pending === item.id} disabled={!!pending}>حذف</Button>
                            </Popconfirm>}>
                            <Image width="100%" src={item.url} alt={'پیش‌نمایش بنر ' + digits.format(index + 1)}
                                style={{ aspectRatio: '11 / 3', objectFit: 'contain' }} />
                            <label htmlFor={'banner-destination-' + item.id}>لینک مقصد</label>
                            <Space.Compact style={{ width: '100%' }}>
                                <Input id={'banner-destination-' + item.id} dir="ltr" placeholder="/shop/products/123"
                                    maxLength={2048} disabled={!!pending} value={linkDrafts[item.id] ?? item.destination ?? ''}
                                    onChange={(event) => setLinkDrafts((previous) => ({ ...previous, [item.id]: event.target.value }))}
                                    onPressEnter={() => { if (linkDrafts[item.id] !== undefined) void change(item, 'link'); }} />
                                <Button disabled={!!pending || linkDrafts[item.id] === undefined}
                                    onClick={() => void change(item, 'link')}>ذخیره لینک</Button>
                            </Space.Compact>
                            <div style={{ marginBlockStart: 12 }}>
                                <label htmlFor={'banner-order-' + item.id}>ترتیب نمایش</label>
                                <Space.Compact style={{ width: '100%' }}>
                                    <InputNumber id={'banner-order-' + item.id} min={1} max={999999} precision={0}
                                        placeholder="خودکار" disabled={!!pending} style={{ width: '100%' }}
                                        value={orderDrafts[item.id] === undefined ? item.order : orderDrafts[item.id]}
                                        onChange={(value) => setOrderDrafts((previous) => ({ ...previous, [item.id]: value }))} />
                                    <Button disabled={!!pending || orderDrafts[item.id] === undefined}
                                        onClick={() => void change(item, 'order')}>ذخیره ترتیب</Button>
                                </Space.Compact>
                            </div>
                        </Card>)}
                    </div>}
            </Card>
        </Space>
    </MainLayout>;
}
