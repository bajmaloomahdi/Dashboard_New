import { Link, router, usePage } from '@inertiajs/react';
import { AppstoreOutlined, FileTextOutlined, HomeOutlined, TagsOutlined, PictureOutlined, ShoppingCartOutlined, UserOutlined } from '@ant-design/icons';
import { Button, ConfigProvider, Drawer, Input, Select } from 'antd';
import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import './shop.css';
import QuantitySelect from '../../Components/QuantitySelect';

export const shopTheme = { name: 'اکو سیستم اقیانوس آبی', accent: '#591990' };
export const digits = new Intl.NumberFormat('fa-IR');
export type Unit = { PackagingTypeID: number; Name: string };
export type Product = { ProductID: number; ProductCode: string; Name: string; BrandName?: string; CategoryName?: string;
    HasGift?: boolean; HasDiscount?: boolean;
    ShortName?: string | null; BaseSaleAmount?: string | null;
    ImageID?: number | null; units: Unit[]; Description?: string | null; Barcode?: string | null; images?: number[] };
type CartLine = { product: Pick<Product, 'ProductID' | 'Name' | 'ImageID'>; unit: Unit; quantity: number };
type Cart = { lines: CartLine[]; payment?: string; notes?: string };
const empty: Cart = { lines: [] };
const CartContext = createContext<{ cart: Cart; add: (product: Product, unit: Unit, quantity: number) => void; complete: (confirmed: Cart) => void } | null>(null);
export const useShopCart = () => useContext(CartContext)?.cart ?? empty;
export const useCompleteShopCart = () => useContext(CartContext)?.complete;
const maxQuantity = 1000;
function readCart(key: string): Cart {
    try {
        const value = JSON.parse(localStorage.getItem(key) ?? 'null');
        return value && Array.isArray(value.lines) ? value : empty;
    } catch { return empty; }
}

export function ProductPhoto({ product, file, eager = false }: { product: Product | CartLine['product']; file?: number | null; eager?: boolean }) {
    const imageId = file ?? product.ImageID;
    const url = imageId ? '/shop/products/' + product.ProductID + '/images/' + imageId : '';
    const [failedUrl, setFailedUrl] = useState('');
    if (!url || failedUrl === url) return <span className="shop-placeholder" aria-label="بدون تصویر"><PictureOutlined /></span>;
    return <img className="shop-product-photo" src={url} alt={product.Name} loading={eager ? 'eager' : 'lazy'} decoding="async" onError={() => setFailedUrl(url)} />;
}

export function AddToCart({ product }: { product: Product }) {
    const cart = useContext(CartContext);
    const [chosen, setChosen] = useState<number>();
    const [quantity, setQuantity] = useState(1);
    const [added, setAdded] = useState(false);
    const unit = product.units.find((item) => Number(item.PackagingTypeID) === chosen) ?? product.units[0];
    useEffect(() => {
        if (!added) return;
        const timer = setTimeout(() => setAdded(false), 1300);
        return () => clearTimeout(timer);
    }, [added]);
    if (!unit) return <span className="shop-muted">بسته‌بندی قابل سفارش موجود نیست.</span>;

    return <div className="shop-buy">
        <Select aria-label={'بسته‌بندی ' + product.Name} value={Number(unit.PackagingTypeID)} onChange={setChosen}
            options={product.units.map((item) => ({ value: Number(item.PackagingTypeID), label: item.Name }))} />
        <div className="shop-buy-row">
            <QuantitySelect max={maxQuantity} className="shop-quantity" label={'تعداد ' + product.Name} value={quantity} onChange={setQuantity} />
            <Button type="primary" icon={<ShoppingCartOutlined />} onClick={() => { cart?.add(product, unit, quantity); setAdded(true); }}>
                {added ? 'اضافه شد' : 'افزودن'}
            </Button>
        </div>
    </div>;
}

export default function ShopLayout({ children, onCategories, search }: { children: ReactNode; onCategories?: () => void; search?: ReactNode }) {
    const account = usePage<{ shopAccount: number }>().props.shopAccount;
    return <AccountShop key={account} account={account} onCategories={onCategories} search={search}>{children}</AccountShop>;
}

function AccountShop({ account, children, onCategories, search }: { account: number; children: ReactNode; onCategories?: () => void; search?: ReactNode }) {
    const { auth } = usePage<{ auth?: { user?: { FullName?: string; UserName?: string } } }>().props;
    const userName = auth?.user?.FullName?.trim() || auth?.user?.UserName || 'کاربر';
    const [loggingOut, setLoggingOut] = useState(false);
    const key = 'raga-shop-cart:' + account;
    const [cart, setCart] = useState(() => readCart(key));
    const [open, setOpen] = useState<'cart' | 'account'>();
    const navCart = () => setOpen('cart');
    const count = cart.lines.length;
    const lineKey = (line: CartLine) => line.product.ProductID + ':' + line.unit.PackagingTypeID;
    const changeCart = (next: Cart) => {
        setCart(next);
        try { localStorage.setItem(key, JSON.stringify(next)); } catch { /* Storage may be disabled. */ }
    };
    useEffect(() => {
        const sync = (event: StorageEvent) => { if (event.key === key || event.key === null) setCart(readCart(key)); };
        window.addEventListener('storage', sync);
        return () => window.removeEventListener('storage', sync);
    }, [key]);

    function add(product: Product, unit: Unit, quantity: number) {
        const latest = cart;
        const line: CartLine = { product: { ProductID: product.ProductID, Name: product.Name, ImageID: product.ImageID }, unit, quantity };
        const existing = latest.lines.find((item) => lineKey(item) === lineKey(line));
        changeCart({ ...latest, lines: existing
            ? latest.lines.map((item) => lineKey(item) === lineKey(line) ? { ...item, quantity: Math.max(item.quantity, Math.min(item.quantity + quantity, maxQuantity)) } : item)
            : [...latest.lines, line] });
    }

    return <ConfigProvider direction="rtl" theme={{ token: { colorPrimary: shopTheme.accent, borderRadius: 12 } }}>
        <CartContext.Provider value={{ cart, add, complete: (confirmed) => {
            if (JSON.stringify(readCart(key)) === JSON.stringify(confirmed) || cart === confirmed) {
                const latest = readCart(key);
                if (!latest.lines.length || JSON.stringify(latest) === JSON.stringify(confirmed)) changeCart(empty);
            }
        } }}>
            <div className="shop" dir="rtl">
                <header className="shop-header"><div className="shop-shell shop-header-inner">
                    <Link href="/dashboard" className="shop-brand" aria-label={shopTheme.name + '، بازگشت به سیستم اصلی'}>
                        <span className="shop-logo" aria-hidden="true"><span className="shop-logo-wave" /></span>
                        <strong>{shopTheme.name}</strong>
                    </Link>
                    <nav className="shop-desktop-nav" aria-label="فروشگاه">
                        <Link href="/shop" className="shop-nav-home"><HomeOutlined /> خانه</Link>
                        {onCategories ? <button onClick={onCategories}>دسته‌بندی</button> : <Link href="/shop">دسته‌بندی</Link>}
                        <a href="/shop#shop-brands"><TagsOutlined /> برندها</a>
                    </nav>
                    {search && <div className="shop-header-search">{search}</div>}
                    <div className="shop-header-actions">
                        <Button type="text" icon={<UserOutlined />} aria-label="حساب من" onClick={() => setOpen('account')} />
                        <Button icon={<ShoppingCartOutlined />} onClick={navCart}>سبد خرید{count > 0 && <span className="shop-cart-count">{digits.format(count)}</span>}</Button>
                    </div>
                </div></header>
                <main>{children}</main>
                <nav className="shop-mobile-nav" aria-label="مسیرهای فروشگاه">
                    <Link href="/shop"><HomeOutlined />خانه</Link>
                    {onCategories ? <button onClick={onCategories}><AppstoreOutlined />دسته‌بندی</button> : <Link href="/shop"><AppstoreOutlined />دسته‌بندی</Link>}
                    <button onClick={navCart} className="shop-nav-cart"><ShoppingCartOutlined />سبد{count ? ' · ' + digits.format(count) : ''}</button>
                    <Link href="/shop/orders"><FileTextOutlined />سفارش‌ها</Link>
                    <button onClick={() => setOpen('account')}><UserOutlined />حساب من</button>
                </nav>
                <Drawer open={!!open} onClose={() => setOpen(undefined)} placement="left" width="min(100%, 490px)"
                    title={open === 'cart' ? 'سبد خرید' : 'حساب من'}>
                    {open === 'cart' ? <>
                        {!count && <p className="shop-muted">سبد خرید خالی است.</p>}
                        {cart.lines.map((item) => <div key={lineKey(item)} className="shop-cart-line">
                            <Link href={'/shop/products/' + item.product.ProductID} className="shop-cart-image"><ProductPhoto product={item.product} /></Link>
                            <div><strong>{item.product.Name}</strong><p>{item.unit.Name}</p></div>
                            <QuantitySelect max={maxQuantity} className="shop-quantity" label={'تعداد ' + item.product.Name + ' ' + item.unit.Name} value={item.quantity}
                                onChange={(quantity) => changeCart({ ...cart, lines: cart.lines.map((line) =>
                                    lineKey(line) === lineKey(item) ? { ...line, quantity } : line) })} />
                            <Button size="small" danger onClick={() => changeCart({ ...cart, lines: cart.lines.filter((line) => lineKey(line) !== lineKey(item)) })}>حذف</Button>
                        </div>)}
                        {count > 0 && <div className="shop-cart-footer">
                            <label>نحوه پرداخت<Select aria-label="نحوه پرداخت" allowClear value={cart.payment} onChange={(payment) => changeCart({ ...cart, payment })}
                                options={[{ value: 'CASH', label: 'نقدی' }, { value: 'NON_CASH', label: 'غیرنقدی' }]} /></label>
                            <label>توضیحات سفارش<Input.TextArea value={cart.notes} maxLength={1000} onChange={(event) => changeCart({ ...cart, notes: event.target.value })} /></label>
                            <Button block type="primary" onClick={() => { setOpen(undefined); router.visit('/shop/checkout'); }}>بازبینی سفارش</Button>
                        </div>}
                    </> : <div className="shop-account-panel">
                            <strong>{userName}</strong>
                            <Link href="/profile">مشاهده پروفایل راگا</Link>
                            <Link href="/shop/orders">سفارش‌های من</Link>
                            <Button danger loading={loggingOut} onClick={() => router.post('/logout', {}, {
                                onStart: () => setLoggingOut(true),
                                onFinish: () => setLoggingOut(false),
                            })}>خروج از حساب</Button>
                        </div>}
                </Drawer>
            </div>
        </CartContext.Provider>
    </ConfigProvider>;
}
