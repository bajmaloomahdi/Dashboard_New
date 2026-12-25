import '@fontsource/vazirmatn/400.css';
import '@fontsource/vazirmatn/600.css';
import '@fontsource/vazirmatn/700.css';
import './Visitor/visitor.css';
import { AppstoreOutlined, BellOutlined, CheckOutlined, CloseOutlined, DeleteOutlined, FilterOutlined, GiftOutlined, HomeOutlined, LeftOutlined, MinusOutlined, PlusOutlined, SearchOutlined, ShoppingCartOutlined, SolutionOutlined, TagsOutlined, UserOutlined } from '@ant-design/icons';
import axios from 'axios';
import { lazy, Suspense, useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { createRoot } from 'react-dom/client';
import type { DateObject } from 'react-multi-date-picker';
import { messageRequestId } from './Utils/messageRequestId';
import { giftPurchaseQuantityLabel } from './Utils/giftTierQuantity';
import { OrderBreakdown, payableForAllBrands, type OrderCalculation as Result } from './Visitor/OrderBreakdown';
import { captureInstallPrompt } from './Visitor/installPrompt';
import { queueQuote } from './Visitor/quoteTiming';
import { orderIdsFromHash, receiptOrdersHash } from './Visitor/orderNavigation';
import type { Order, OrderHistoryPage } from './Visitor/OrderHistoryPanel';
import { appName, shortName, BannerCarousel, BrandDirectory, BrandRail, CatalogFilters, Sheet, emptyFilters, type Brand, type Category, type Filters } from './Visitor/Storefront';
import { AccountPassword } from './Visitor/AccountPassword';
import { useVisitorNotifications } from './Visitor/NotificationPrompt';
import { ProductGallery } from './Visitor/ProductGallery';
import { observeIdleSession, registerIdleHttpClient, type IdleSessionState } from './Utils/idleSession';
import { checkoutPendingMessage, validCheckoutReceipt, withCheckoutLock as withDraftLock } from './Utils/checkoutReceipt';

const OrderHistoryPanel = lazy(() => import('./Visitor/OrderHistoryPanel').catch(() => ({
    default: () => <section className="v-panel">
        <p role="alert">صفحهٔ سوابق بارگذاری نشد.</p>
        <button className="v-outline" type="button" onClick={() => window.location.reload()}>بارگذاری دوباره</button>
    </section>,
})));

type Customer = { PartyID: number; DisplayName: string; CustomerCode?: string; AddressText?: string; ContactValue?: string };
type Operation = 'sales' | 'purchase';
type OperatorScope = { brand?: number; party: number; operation: Operation };
type CatalogScope = Omit<OperatorScope, 'party'> & { party?: number };
type Unit = { PackagingTypeID: number; Name: string; BaseUnits?: string };
type Product = { ProductID: number; ProductCode: string; Name: string; ShortName?: string; BrandID?: number; ImageID?: number; BaseSaleAmount?: string; HasGift?: boolean; HasDiscount?: boolean; units: Unit[] };
type Item = { productId: number; unitId: number; quantity: number };
type DraftLine = Item & { name: string; units: Unit[]; image?: number; brandId?: number };
type CustomerSelection = { kind: 'choose' | 'cart' } | { kind: 'add'; line: DraftLine; delta?: number };
type ApprovedAddition = { party: number; line: DraftLine; delta?: number };
type PutLine = (line: DraftLine, delta?: number) => void;
type Draft = { lines: DraftLine[]; payment: string; requestId?: string };
const emptyDraft: Draft = { lines: [], payment: '' };
type Catalog = { items: Product[]; brands: Brand[]; categories: Category[]; categoryOptions?: Category[]; total: number };
type HomeCatalog = Pick<Catalog, 'brands' | 'categories'> & Record<'initial' | 'featured' | 'recent', Pick<Catalog, 'items' | 'total'>>;
type OfferTerms = { RuleID: number; PaymentMethod?: 'CASH' | 'NON_CASH'; RestrictedCustomer: boolean };
type ProductOffers = {
    gifts: (OfferTerms & { Scope: string; Method: string; PurchaseUnit: string; GiftUnit: string; GiftProduct: string;
        Tiers: { MinQuantity: number; GiftQuantity: number; MaxQuantity?: number | null }[] })[];
    discounts: (OfferTerms & { AppliesTo: string; Method: string; Kind: string; Basis: string; MinAmount?: string; MinQuantity?: string;
        Tiers: { Threshold: string; DiscountValue: string }[] })[];
};
type Calculation = { quote: string | null; requestId: string; orders: Result[] };
type ReceiptOrder = Pick<Order, 'OrderID' | 'BrandName' | 'OperationalSellerName' | 'SupplierName' | 'PayableRial' | 'ItemCount'> & {
    GrossRial?: string; LineDiscountRial?: string; OrderDiscountRial?: string; GiftLineCount?: number; GiftSummary?: string;
};
type Notification = { MessageID: number; Subject: string; IsRead: boolean };
type Boot = {
    login?: boolean; username?: string; loginError?: string; sessionExpired?: boolean; idleSession?: IdleSessionState;
    account: number; name: string; mode: 'customer' | 'operator' | 'blocked'; customer: Customer | null; pushSession: string;
    brands: Brand[]; banners: { id: string; url: string; destination: string | null }[];
    salesPartyId?: number; salesPartyName?: string; purchaseBrands?: Brand[]; purchaseParty?: Customer;
    operatorRoles?: { Code: string; DisplayName: string }[]; managedCustomer?: boolean;
};
type Tab = 'home' | 'brands' | 'products' | 'cart' | 'orders' | 'profile';
type Section = 'featured' | 'recent';
const sectionTitles: Record<Section, string> = { featured: 'کالاهای منتخب', recent: 'جدیدترین محصولات' };
type Pending = { input: string; quote: string; requestId: string };

const boot = (window as Window & { visitorBoot?: Boot }).visitorBoot!;
const csrf = document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')!.content;
const api = axios.create({ headers: { Accept: 'application/json', 'X-CSRF-TOKEN': csrf } });
registerIdleHttpClient(api);
observeIdleSession(boot.idleSession, true);
const visitorInstall = captureInstallPrompt(window);
const digits = new Intl.NumberFormat('fa-IR');
const rial = (value: string | number) => {
    const raw = String(value);
    return ( /^\d+$/.test(raw) ? digits.format(BigInt(raw)) : digits.format(Number(raw))) + ' ریال';
};
const errors = (error: unknown) => axios.isAxiosError(error)
    ? error.response?.data?.message || 'ارتباط با راگا برقرار نشد. دوباره تلاش کنید.'
    : 'عملیات انجام نشد.';
const load = <T,>(key: string, fallback: T): T => {
    try { return JSON.parse(localStorage.getItem(key) ?? 'null') ?? fallback; } catch { return fallback; }
};
function save(key: string, value: unknown) {
    try { localStorage.setItem(key, JSON.stringify(value)); return true; } catch { return false; }
}
function clear(key: string) {
    try { localStorage.removeItem(key); } catch { /* Storage is optional for drafts. */ }
}
function readApi<T>(path: string, params?: object, signal?: AbortSignal) {
    return api.get<T>('/visitor/' + path, { params, signal }).then(({ data }) => data);
}
function useRead<T>(path: string | null, params: object = {}, delay = 0, paused = false, refreshOnVisible = false) {
    const key = JSON.stringify(params);
    const [state, set] = useState<{ key: string; data?: T; error?: string }>({ key: '' });
    const [retry, setRetry] = useState(0);
    const token = path + key + retry;
    useEffect(() => {
        if (!path) {
            set({ key: '' });
            return;
        }
        if (paused) return;
        const request = new AbortController();
        const timer = window.setTimeout(() => {
            readApi<T>(path, JSON.parse(key), request.signal).then(data => {
                if (!request.signal.aborted) set({ key: token, data });
            }).catch(error => {
                if (!request.signal.aborted) set({ key: token, error: errors(error) });
            });
        }, delay);
        return () => { window.clearTimeout(timer); request.abort(); };
    }, [path, key, token, delay, paused]);
    useEffect(() => {
        if (!path || paused || !refreshOnVisible) return;
        const refresh = () => {
            if (document.visibilityState === 'visible') setRetry(value => value + 1);
        };
        document.addEventListener('visibilitychange', refresh);
        return () => document.removeEventListener('visibilitychange', refresh);
    }, [path, paused, refreshOnVisible]);
    return { ...(state.key === token ? state : {}), loading: !paused && !!path && state.key !== token, retry: () => setRetry(value => value + 1) };
}

function Logo() {
    return <span className="v-logo">
        <img src="/visitor-assets/raga-192.png" alt="" />
        <span className="v-logo-copy">
            <span>{appName}</span>
            <span className="v-logo-slogan">تخصص - تعهد - آرامش - امنیت</span>
        </span>
    </span>;
}
function VisitorInstall() {
    const status = useSyncExternalStore(visitorInstall.subscribe, visitorInstall.snapshot);
    if (status === 'installed') return null;

    return <div className="v-install">
        {(status === 'available' || status === 'prompting') && <button type="button" className="v-outline"
            disabled={status === 'prompting'} onClick={() => void visitorInstall.install()}>
            {status === 'prompting' ? 'در انتظار پاسخ مرورگر…' : 'نصب ' + shortName}
        </button>}
        <details>
            <summary>راهنمای نصب روی گوشی</summary>
            <p>در iOS، از منوی اشتراک‌گذاری Safari، «افزودن به صفحهٔ اصلی» را بزنید تا «{shortName}» روی گوشی اضافه شود.</p>
            <p>در Android، «نصب برنامه» را از منوی مرورگر انتخاب کنید.</p>
        </details>
    </div>;
}
function Login() {
    return <main className="v-shell v-login"><header className="v-ocean"><Logo /></header>
        <form className="v-panel" action="/visitor/login" method="post">
            <input type="hidden" name="_token" value={csrf} />
            <h1>ورود به {shortName}</h1>
            {boot.sessionExpired && <p role="status" className="v-error">به دلیل عدم فعالیت، لطفاً مجدداً وارد شوید</p>}
            {boot.loginError && <p role="alert" className="v-error">{boot.loginError}</p>}
            <label>نام کاربری<input name="UserName" defaultValue={boot.username} autoComplete="username" required /></label>
            <label>رمز عبور<input name="Password" type="password" autoComplete="current-password" required /></label>
            <button className="v-primary">ورود</button>
            <VisitorInstall />
        </form>
    </main>;
}
function Quantity({ count, onChange, onStep, name, disabled }: {
    count: number; onChange: (value: number) => void; onStep: (delta: number) => void; name: string; disabled?: boolean;
}) {
    const [editing, setEditing] = useState(false);
    const [text, setText] = useState('');
    function change(value: string) {
        const normalized = value.replace(/[۰-۹٠-٩]/g, digit => String(digit.charCodeAt(0) & 15));
        if (!/^\d{0,10}$/.test(normalized)) return;
        setText(value);
        if (normalized !== '' && Number(normalized) <= 2147483647) onChange(Number(normalized));
    }
    return <div className="v-step" dir="ltr">
        <button type="button" aria-label={'کاهش تعداد ' + name} disabled={disabled || count === 0} onClick={() => onStep(-1)}><MinusOutlined /></button>
        <input aria-label={'تعداد ' + name} inputMode="numeric" enterKeyHint="next" data-visitor-quantity disabled={disabled}
            value={editing ? text : count ? digits.format(count).replaceAll('٬', '') : '۰'}
            onFocus={event => { setText(count ? String(count) : ''); setEditing(true); const input = event.target; requestAnimationFrame(() => input.select()); }}
            onBlur={() => setEditing(false)} onChange={event => change(event.target.value)}
            onKeyDown={event => {
                if (event.key !== 'Enter') return;
                event.preventDefault();
                const fields = Array.from(document.querySelectorAll<HTMLInputElement>('input[data-visitor-quantity]:enabled'));
                const next = fields[fields.indexOf(event.currentTarget) + 1];
                if (next) next.focus();
                else event.currentTarget.blur();
            }} />
        <button type="button" aria-label={'افزایش تعداد ' + name} disabled={disabled || count === 2147483647} onClick={() => onStep(1)}><PlusOutlined /></button>
    </div>;
}
function Picture({ id, image, scope, name }: { id: number; image?: number; scope?: CatalogScope; name: string }) {
    const [open, setOpen] = useState(false);
    const endpoint = `products/${id}/images`;
    const gallery = useRead<{ images: number[] }>(open ? endpoint : null, scope);
    const query = scope?.brand ? '?' + new URLSearchParams({
        brand: String(scope.brand), operation: scope.operation, ...(scope.party ? { party: String(scope.party) } : {}),
    }) : '';
    const source = (file: number) => '/visitor/' + endpoint + '/' + file + query;
    if (!image) return <div className="v-picture"><ShoppingCartOutlined /></div>;
    return <>
        <button type="button" className="v-picture v-gallery-trigger" aria-label={'تصاویر ' + name} onClick={() => setOpen(true)}>
            <img src={source(image)} alt="" loading="lazy" decoding="async" />
        </button>
        {open && <ProductGallery images={gallery.data?.images ?? [image]} loading={gallery.loading}
            error={gallery.error} retry={gallery.retry} name={name} source={source} onClose={() => setOpen(false)} />}
    </>;
}
const discountDigits = new Intl.NumberFormat('fa-IR', { maximumFractionDigits: 4 });
function offerNumber(value: string) {
    return /^\d+$/.test(value) ? digits.format(BigInt(value)) : discountDigits.format(Number(value));
}
function OfferConditions({ offer }: { offer: OfferTerms }) {
    return <p className="v-offer-conditions">
        {offer.PaymentMethod && <span>{offer.PaymentMethod === 'CASH' ? 'پرداخت نقدی' : 'پرداخت غیرنقدی'}</span>}
        {offer.RestrictedCustomer && <span>ویژهٔ مشتریان مشمول</span>}
    </p>;
}
function ProductOfferDetails({ product, scope }: { product: number; scope: (OperatorScope & { unit: number }) | null }) {
    const offers = useRead<ProductOffers>('products/' + product + '/offers', scope ?? {});
    if (offers.loading) return <p role="status">در حال دریافت پیشنهادها…</p>;
    if (offers.error) return <p className="v-error" role="alert">{offers.error} <button type="button" onClick={offers.retry}>تلاش مجدد</button></p>;
    if (!offers.data || (!offers.data.gifts.length && !offers.data.discounts.length)) return <p>پیشنهاد فعالی برای این کالا ثبت نشده است.</p>;

    return <div className="v-offer-details">
        <p>پیشنهادهای فعال امروز. اعمال آن‌ها هنگام محاسبهٔ سفارش مشخص می‌شود.</p>
        {offers.data.gifts.map(gift => <section key={'gift-' + gift.RuleID}>
            <h4>{gift.Scope === 'BASKET' ? 'جایزهٔ خرید سبد' : 'جایزهٔ خرید'}</h4>
            <OfferConditions offer={gift} />
            <ul>{gift.Tiers.map(tier => <li key={tier.MinQuantity}>
                {giftPurchaseQuantityLabel(tier.MinQuantity, tier.MaxQuantity, gift.Method)} {gift.PurchaseUnit}،
                {' '}{digits.format(tier.GiftQuantity)} {gift.GiftUnit} {gift.GiftProduct} جایزه
            </li>)}</ul>
        </section>)}
        {offers.data.discounts.map(discount => <section key={'discount-' + discount.RuleID}>
            <h4>{discount.AppliesTo === 'ORDER' ? 'تخفیف کل سفارش' : 'تخفیف خرید کالا'}</h4>
            <OfferConditions offer={discount} />
            {discount.MinQuantity && <p>حداقل تعداد {offerNumber(discount.MinQuantity)} عدد</p>}
            {discount.MinAmount && <p>حداقل مبلغ {offerNumber(discount.MinAmount)} ریال</p>}
            <ul>{discount.Tiers.map(tier => <li key={tier.Threshold}>
                {Number(tier.Threshold) > 0 && <>{discount.Method === 'MULTIPLE' ? 'به‌ازای هر' : 'از'} {offerNumber(tier.Threshold)}
                    {' '}{discount.Basis === 'AMOUNT' ? 'ریال' : 'عدد'}، </>}
                {offerNumber(tier.DiscountValue)} {discount.Kind === 'PERCENT' ? 'درصد' : 'ریال'} تخفیف
                {discount.Method === 'PER_UNIT' && ' به‌ازای هر عدد'}
            </li>)}</ul>
        </section>)}
    </div>;
}
function CatalogRow({ product, lines, onChange, locked, scope, online, onDetail }: {
    product: Product; lines: DraftLine[]; locked: boolean; onChange: PutLine;
    scope?: CatalogScope; online: boolean; onDetail?: () => void;
}) {
    const mine = lines.filter(line => line.productId === product.ProductID);
    const [selected, setSelected] = useState(mine[0]?.unitId ?? product.units[0]?.PackagingTypeID);
    const unit = product.units.find(option => option.PackagingTypeID === selected) ?? product.units[0];
    const [offersOpen, setOffersOpen] = useState(false);
    const browsingOnly = scope?.operation === 'sales' && !scope.party;
    const name = product.ShortName || product.Name;
    function setQuantity(unitId: number, quantity: number, delta?: number) {
        onChange({ productId: product.ProductID, unitId, quantity, name, units: product.units, image: product.ImageID,
            brandId: product.BrandID }, delta);
    }
    return <article className="v-product">
        <Picture id={product.ProductID} image={product.ImageID} scope={scope} name={name} />
        <div className="v-product-copy"><h3>{onDetail
            ? <button className="v-product-name" type="button" onClick={onDetail}>{name}</button> : name}</h3><small>کد کالا {product.ProductCode}</small>
            {(product.HasGift || product.HasDiscount) && <div className="v-home-offers">
                {product.HasGift && <span><GiftOutlined /> شرایط جایزه</span>}
                {product.HasDiscount && <span>شرایط تخفیف</span>}
            </div>}
            {product.BaseSaleAmount && <b className="v-price">{rial(product.BaseSaleAmount)} <small>قیمت پایه</small></b>}
            {!browsingOnly && (!scope || unit) && <button type="button" className="v-offer-toggle" aria-expanded={offersOpen}
                onClick={() => setOffersOpen(open => !open)}><GiftOutlined /> تخفیف و جایزه</button>}
        </div>
        <div className="v-product-actions">
            {unit && <>
                <select aria-label={'بسته‌بندی ' + name} value={unit.PackagingTypeID} onChange={event => setSelected(Number(event.target.value))}>
                    {product.units.map(option => <option key={option.PackagingTypeID} value={option.PackagingTypeID}>{option.Name}</option>)}
                </select>
                {browsingOnly ? <button className="v-outline" type="button" disabled={locked}
                    aria-label={'افزودن ' + name + ' به سبد خرید'} onClick={() => setQuantity(unit.PackagingTypeID, 0, 1)}>
                    <PlusOutlined /> افزودن
                </button> : <Quantity name={name} count={mine.find(line => line.unitId === unit.PackagingTypeID)?.quantity ?? 0}
                    disabled={locked} onChange={quantity => setQuantity(unit.PackagingTypeID, quantity)}
                    onStep={delta => setQuantity(unit.PackagingTypeID, 0, delta)} />}
            </>}
        </div>
        {!browsingOnly && product.units.length > 1 && <div className="v-quick">
            {product.units.map(option => {
                const count = mine.find(line => line.unitId === option.PackagingTypeID)?.quantity ?? 0;
                return <button key={option.PackagingTypeID} disabled={locked || count === 2147483647}
                    onClick={() => { setSelected(option.PackagingTypeID); setQuantity(option.PackagingTypeID, 0, 1); }}>
                    <PlusOutlined /> یک {option.Name}
                </button>;
            })}
        </div>}
        {offersOpen && !browsingOnly && <div className="v-product-offers">
            {online ? <ProductOfferDetails product={product.ProductID} scope={scope?.party && unit
                ? { ...scope, party: scope.party, unit: unit.PackagingTypeID } : null} /> : <p>برای دریافت پیشنهادها به اینترنت متصل شوید.</p>}
        </div>}
    </article>;
}

function HomeProducts({ section, items, onAll, onProduct, add, locked, lines }: {
    section: Section; items: Product[]; onAll: () => void; onProduct: (product: Product) => void; add: PutLine; locked: boolean; lines: DraftLine[];
}) {
    if (!items.length) return null;
    return <section>
        <div className="v-heading"><h2>{sectionTitles[section]}</h2><button onClick={onAll}
            aria-label={'مشاهده همه ' + sectionTitles[section]}>مشاهده همه</button></div>
        <div className="v-home-products">{items.map(product => {
            const name = product.ShortName || product.Name;
            const unit = product.units[0];
            const count = unit && (lines.find(line => line.productId === product.ProductID && line.unitId === unit.PackagingTypeID)?.quantity ?? 0);
            return <article key={product.ProductID}>
                <Picture id={product.ProductID} image={product.ImageID} name={name} />
                <button type="button" className="v-home-product-link" onClick={() => onProduct(product)}><strong>{name}</strong></button>
                {product.BaseSaleAmount && <b className="v-price">{rial(product.BaseSaleAmount)} <small>قیمت پایه</small></b>}
                {(product.HasGift || product.HasDiscount) && <div className="v-home-offers">
                    {product.HasGift && <span><GiftOutlined /> شرایط جایزه</span>}
                    {product.HasDiscount && <span>شرایط تخفیف</span>}
                </div>}
                {section === 'featured' && unit && <button className="v-outline" type="button" disabled={locked || count === 2147483647}
                    aria-label={'افزودن یک ' + unit.Name + ' ' + name} onClick={() => add({
                        productId: product.ProductID, unitId: unit.PackagingTypeID, quantity: 0,
                        name, units: product.units, image: product.ImageID,
                    }, 1)}><PlusOutlined /> یک {unit.Name}{!!count && ' · ' + digits.format(count)}</button>}
            </article>;
        })}</div>
    </section>;
}

function HomeCategories({ categories, select }: { categories: Category[]; select: (id: number) => void }) {
    if (!categories.length) return null;
    const roots = categories.filter(entry => entry.ParentCategoryID == null);
    const descendants = (parent: number): Category[] => categories
        .filter(entry => entry.ParentCategoryID === parent)
        .flatMap(entry => [entry, ...descendants(entry.ProductCategoryID)]);
    return <section>
        <div className="v-heading"><h2>دسته‌بندی کالاها</h2></div>
        <div className="v-brand-grid">{roots.map(entry => <button key={entry.ProductCategoryID}
            onClick={() => select(entry.ProductCategoryID)}><AppstoreOutlined />{entry.DisplayName}</button>)}</div>
        <div className="v-category-links">{roots.map(entry => {
            const children = descendants(entry.ProductCategoryID);
            return children.length > 0 && <details key={entry.ProductCategoryID}>
                <summary>زیرگروه‌های {entry.DisplayName}</summary>
                <div className="v-chips">{children.map(child => <button key={child.ProductCategoryID} type="button"
                    onClick={() => select(child.ProductCategoryID)}>{child.DisplayName}</button>)}</div>
            </details>;
        })}</div>
    </section>;
}

const navigation = [
    { id: 'home', title: 'خانه', Icon: HomeOutlined },
    { id: 'brands', title: 'برندها', Icon: TagsOutlined },
    { id: 'products', title: 'کاتالوگ کالا', Icon: AppstoreOutlined },
    { id: 'orders', title: 'سفارش‌ها', Icon: SolutionOutlined },
    { id: 'profile', title: 'پروفایل', Icon: UserOutlined },
] as const;

function VisitorRoot() {
    const purchase = !!boot.purchaseBrands?.length;
    const sales = !!boot.brands?.length;
    const [operation, setOperation] = useState<Operation>(() => purchase && (!sales
        || load<string>('raga-visitor:' + boot.account + ':operation', 'sales') === 'purchase') ? 'purchase' : 'sales');

    return <Visitor key={operation} operation={operation} changeOperation={sales && purchase ? next => {
        save('raga-visitor:' + boot.account + ':operation', next);
        window.history.replaceState(null, '', '#home');
        setOperation(next);
    } : undefined} />;
}

function salesCart(preferences: string, party: number, brands: Brand[]) {
    const current = { key: preferences + ':buyer:' + party, brand: undefined };
    // Keep an older draft, including a pending confirmation, under its original lock and request key.
    const choices: { key: string; brand?: number }[] = [current, ...brands.map(brand => ({
        key: preferences + ':' + brand.BrandID + ':' + party, brand: brand.BrandID,
    }))];
    return choices.find(({ key }) => load(key + ':confirm', null))
        ?? choices.find(({ key }) => load(key + ':draft', emptyDraft).lines.length) ?? current;
}

function Visitor({ operation, changeOperation }: { operation: Operation; changeOperation?: (value: Operation) => void }) {
    const push = useVisitorNotifications(boot.account, boot.pushSession, boot.mode !== 'blocked');
    const tabs = [...navigation.map(entry => entry.id), 'cart'] as string[];
    const hashTab = window.location.hash.slice(1).split('?', 1)[0];
    const [tab, setTab] = useState<Tab>(tabs.includes(hashTab) ? hashTab as Tab : 'home');
    const operator = boot.mode === 'operator';
    const buying = operator && operation === 'purchase';
    const marketer = operator && !buying;
    const availableBrands = buying ? boot.purchaseBrands ?? [] : boot.brands;
    const accountKey = 'raga-visitor:' + boot.account;
    const preferences = operator
        ? accountKey + ':' + operation + ':' + (buying ? boot.purchaseParty?.PartyID : boot.salesPartyId)
        : accountKey;
    const [brand, setBrand] = useState<number>(() => operator
        ? availableBrands.find(option => option.BrandID === load(preferences + ':brand', 0))?.BrandID ?? 0 : 0);
    const [category, setCategory] = useState(0);
    const [filters, setFilters] = useState<Filters>(emptyFilters);
    const [filterOpen, setFilterOpen] = useState(false);
    const [section, setSection] = useState<Section>();
    const [productDetail, setProductDetail] = useState<Product | null>(null);
    const [customer, setCustomer] = useState<Customer | null>(() => buying ? boot.purchaseParty ?? null
        : marketer ? load(preferences + ':customer', brand ? load(preferences + ':customer:' + brand, null) : null)
        : boot.customer);
    const [search, setSearch] = useState('');
    const [customerSearch, setCustomerSearch] = useState('');
    const [showRecentCustomers, setShowRecentCustomers] = useState(false);
    const [selection, setSelection] = useState<CustomerSelection>();
    const [selectionError, setSelectionError] = useState('');
    const [selectionBusy, setSelectionBusy] = useState(false);
    const [approvedAddition, setApprovedAddition] = useState<ApprovedAddition>();
    const selectionRequest = useRef<AbortController | null>(null);
    const restoreCatalog = useRef<{ page: number; scroll: number } | null>(null);
    const [page, setPage] = useState(1);
    const [online, setOnline] = useState(navigator.onLine);
    const [notifications, setNotifications] = useState(false);
    const [receipt, setReceipt] = useState<ReceiptOrder[]>([]);
    const [receiptOrderIds, setReceiptOrderIds] = useState(() => orderIdsFromHash(window.location.hash));
    const [orderSearch, setOrderSearch] = useState('');
    const [orderDates, setOrderDates] = useState<{ value: DateObject[]; from: string | null; through: string | null }>({
        value: [], from: null, through: null,
    });
    const [orderPage, setOrderPage] = useState(1);
    const [orderStatus, setOrderStatus] = useState('');
    const [orderSeller, setOrderSeller] = useState('');
    const [orderSellerSearch, setOrderSellerSearch] = useState('');
    const [offer, setOffer] = useState<'gift' | 'discount' | ''>('');
    const [facets, setFacets] = useState<{ brands: Brand[]; categories: Category[] }>({ brands: [], categories: [] });
    const scope = operator && customer && (marketer || brand)
        ? { brand: buying ? brand : undefined, party: customer.PartyID, operation } : undefined;
    const catalogScope: CatalogScope | undefined = marketer ? { party: customer?.PartyID, operation } : scope;
    const customerCart = useMemo(() => marketer && customer ? salesCart(preferences, customer.PartyID, availableBrands) : null,
        [marketer, customer, preferences, availableBrands]);
    const cartKey = customerCart?.key ?? preferences + ':' + (operator ? brand : 'shop') + ':' + (customer?.PartyID ?? 0);
    const cartScope = scope && { ...scope, brand: customerCart?.brand ?? scope.brand };
    const picker = operator && (tab === 'home' || (buying && tab === 'products' && !scope));
    const customers = useRead<Customer[]>((picker || selection) && marketer && online
        ? (showRecentCustomers ? 'customers/recent' : 'customers') : null, {
        ...(showRecentCustomers ? {} : { search: customerSearch }),
    }, showRecentCustomers || !customerSearch.trim() ? 0 : 300);
    const browseCatalog = tab === 'products';
    const catalogParams = operator
        ? { ...catalogScope, search, size: 24, offer: customer ? offer || undefined : undefined,
            ...(buying ? { category: category || undefined } : { ...filters, allBrands: filters.brands.length ? undefined : 1 }) }
        : { ...filters, search, size: 24, section };
    const catalogKey = JSON.stringify(catalogParams);
    const catalog = useRead<Catalog>(boot.mode !== 'blocked' && (!operator || catalogScope)
        && browseCatalog ? 'catalog' : null, { ...catalogParams, page }, 220, !online, !operator);
    const [catalogPages, setCatalogPages] = useState<{ key: string; pages: Record<number, Product[]>; total: number }>();
    useEffect(() => {
        if (!catalog.data) return;
        const { items, total } = catalog.data;
        setCatalogPages(previous => ({ key: catalogKey, total, pages: {
            ...(page > 1 && previous?.key === catalogKey ? previous.pages : {}), [page]: items,
        } }));
    }, [catalog.data, catalogKey, page]);
    const visibleCatalog = catalogPages?.key === catalogKey && online && browseCatalog && !catalog.error ? catalogPages : undefined;
    const catalogItems = page === 1 ? catalog.data?.items ?? []
        : [...new Map(Object.values(visibleCatalog?.pages ?? {}).flat().map(product => [product.ProductID, product])).values()];
    const catalogTotal = catalog.data?.total ?? (page > 1 ? visibleCatalog?.total : undefined);
    useEffect(() => {
        const restore = restoreCatalog.current;
        if (!restore || !catalog.data || tab !== 'products') return;
        if (page < restore.page && catalog.data.total > page * 24) {
            setPage(page + 1);
            return;
        }
        restoreCatalog.current = null;
        requestAnimationFrame(() => window.scrollTo(0, restore.scroll));
    }, [catalog.data, page, tab]);
    const showHome = boot.mode === 'customer' && tab === 'home' && !receipt.length;
    const homeCatalog = useRead<HomeCatalog>(showHome ? 'home-catalog' : null, {}, 0, !online, true);
    const brandDirectory = useRead<Pick<Catalog, 'brands'>>(tab === 'brands' && boot.mode !== 'blocked' && !buying ? 'catalog' : null,
        { ...catalogScope, size: 1 }, 0, !online, true);
    const directoryBrands = buying ? availableBrands : brandDirectory.data?.brands;
    const marketerHistory = marketer;
    const pagedHistory = marketerHistory || !operator;
    const history = useRead<Order[] | OrderHistoryPage>(tab === 'orders' && online && boot.mode !== 'blocked' ? 'orders' : null,
        pagedHistory ? { operation, page: orderPage, ...(receiptOrderIds.length ? {
            orderIds: receiptOrderIds, ...(!operator && !boot.managedCustomer ? { receiptOnly: 1 } : {}),
        } : {
            search: orderSearch, status: orderStatus || undefined,
            sellers: !operator && orderSeller ? [orderSeller] : undefined,
            remoteSellerOptions: !operator && !boot.managedCustomer ? 1 : undefined,
            from: orderDates.from ?? undefined, through: orderDates.through ?? undefined,
        }) } : { operation }, pagedHistory && !receiptOrderIds.length ? 220 : 0);
    const historyPage = !Array.isArray(history.data) ? history.data : undefined;
    const historyRows = Array.isArray(history.data) ? history.data : historyPage?.orders;
    const orderSellers = useRead<{ items: { value: number; label: string }[] }>(
        tab === 'orders' && !operator && !boot.managedCustomer && boot.mode === 'customer' && !receiptOrderIds.length
            ? 'orders/seller-options' : null,
        { search: orderSellerSearch.trim() }, 300, !online);
    const sellerOptions = [...new Map([
        ...(historyPage?.options?.sellers ?? []),
        ...(orderSellers.data?.items ?? []).map(option => ({ value: String(option.value), label: option.label })),
    ].map(option => [option.value, option])).values()];
    const inbox = useRead<Notification[]>(notifications && online ? 'notifications' : null);
    const lists = useRef<Record<string, number>>({});
    const filterCount = filters.brands.length + filters.categories.length;
    const orderTitle = buying ? 'سوابق خرید از تأمین‌کننده' : 'سفارش‌های من';
    const brandTitle = filters.brands.length === 1 && !filters.categories.length
        ? facets.brands.find(entry => entry.BrandID === filters.brands[0])?.Name : undefined;
    const categoryTitle = filters.categories.length === 1 && !filters.brands.length
        ? facets.categories.find(entry => entry.ProductCategoryID === filters.categories[0])?.DisplayName : undefined;
    const listingTitle = search.trim() ? 'نتایج جست‌وجو' : section ? sectionTitles[section]
        : brandTitle ?? categoryTitle ?? 'کاتالوگ کالا';
    const pageTitle = tab === 'home' ? appName : tab === 'orders' ? orderTitle
        : tab === 'products' ? listingTitle : tab === 'cart' ? 'سبد خرید' : navigation.find(entry => entry.id === tab)?.title ?? appName;
    useEffect(() => { document.title = pageTitle === appName ? appName : pageTitle + ' | ' + appName; }, [pageTitle]);
    useEffect(() => {
        if (catalog.data) {
            const available = { brands: catalog.data.brands, categories: catalog.data.categoryOptions ?? catalog.data.categories };
            setFacets(available);
            if (marketer || boot.mode === 'customer') {
                const next = { brands: filters.brands.filter(id => available.brands.some(row => row.BrandID === id)),
                    categories: filters.categories.filter(id => available.categories.some(row => row.ProductCategoryID === id)) };
                if (next.brands.length !== filters.brands.length || next.categories.length !== filters.categories.length) {
                    setFilters(next);
                    setPage(1);
                }
            }
        } else if (marketer && catalog.error) {
            setFacets({ brands: [], categories: [] });
            if (filters.brands.length || filters.categories.length) {
                setFilters(emptyFilters);
                setPage(1);
            }
        }
    }, [catalog.data, catalog.error, marketer, filters]);
    useEffect(() => {
        if (homeCatalog.data) setFacets({ brands: homeCatalog.data.brands, categories: homeCatalog.data.categories });
    }, [homeCatalog.data]);

    useEffect(() => {
        function network() { setOnline(navigator.onLine); }
        function navigate() {
            const hash = window.location.hash;
            const name = hash.slice(1).split('?', 1)[0];
            setTab(tabs.includes(name) ? name as Tab : 'home');
            setProductDetail(null);
            selectionRequest.current?.abort();
            selectionRequest.current = null;
            setSelection(undefined);
            setSelectionBusy(false);
            setReceiptOrderIds(orderIdsFromHash(hash));
            if (name !== 'home') setReceipt([]);
        }
        window.addEventListener('online', network);
        window.addEventListener('offline', network);
        window.addEventListener('popstate', navigate);
        window.addEventListener('hashchange', navigate);
        return () => {
            window.removeEventListener('online', network);
            window.removeEventListener('offline', network);
            window.removeEventListener('popstate', navigate);
            window.removeEventListener('hashchange', navigate);
        };
    }, []);
    useEffect(() => { window.scrollTo(0, lists.current[tab] || 0); }, [tab]);
    useEffect(() => () => { selectionRequest.current?.abort(); }, []);
    useEffect(() => {
        if (marketer && tab === 'cart' && !customer && !selection) openSelection({ kind: 'cart' });
    }, [marketer, tab, customer, selection]);

    function openSelection(next: CustomerSelection) {
        if (selectionRequest.current) return;
        setCustomerSearch('');
        setShowRecentCustomers(false);
        setSelectionError('');
        setSelection(next);
    }
    function closeSelection() {
        selectionRequest.current?.abort();
        selectionRequest.current = null;
        setSelectionBusy(false);
        setSelection(undefined);
        setSelectionError('');
        if (tab === 'cart' && !customer) go('products');
    }

    function go(next: Tab, ids: string[] = [], customerChosen = false) {
        if (next === 'cart' && marketer && !customer && !customerChosen) {
            openSelection({ kind: 'cart' });
            return;
        }
        if (tab !== next) lists.current[tab] = window.scrollY;
        if (tab !== next) setProductDetail(null);
        const hash = next === 'orders' ? receiptOrdersHash(ids) : '#' + next;
        if (window.location.hash !== hash) window.history.pushState(null, '', hash);
        setReceiptOrderIds(orderIdsFromHash(hash));
        if (next === 'orders') setOrderPage(1);
        if (next === 'products' && tab !== 'products') setPage(1);
        setTab(next);
    }
    function selectBrand(id: number) {
        setPage(1);
        setCategory(0);
        setOffer('');
        setBrand(id);
        setFilters(id ? { ...emptyFilters, brands: [id] } : emptyFilters);
        if (operator) {
            if (!buying) setCustomer(null);
            setSearch('');
            save(preferences + ':brand', id);
            if (buying && id) go('products');
        }
    }
    function openCatalog(nextFilters: Filters = emptyFilters, nextSection?: Section) {
        restoreCatalog.current = null;
        setFilters(nextFilters);
        setSection(nextSection);
        setSearch('');
        setOffer('');
        setPage(1);
        lists.current.products = 0;
        if (tab === 'products') window.scrollTo(0, 0);
        go('products');
    }
    function openAllProducts() {
        if (tab !== 'products') go('products');
    }
    function applyFilters(next: Filters) {
        restoreCatalog.current = null;
        setFilters(next);
        setPage(1);
        setFilterOpen(false);
    }
    async function selectCustomer(value: Customer) {
        const selected = { PartyID: Number(value.PartyID), DisplayName: value.DisplayName, CustomerCode: value.CustomerCode };
        const action = selection;
        if (selectionRequest.current) return;
        if (action?.kind === 'add') {
            const request = new AbortController();
            selectionRequest.current = request;
            setSelectionBusy(true);
            setSelectionError('');
            try {
                const destination = salesCart(preferences, selected.PartyID, availableBrands);
                if (load<Pending | null>(destination.key + ':confirm', null)) {
                    setSelectionError('ابتدا وضعیت ثبت قبلی سفارش این مشتری را بررسی کنید.');
                    return;
                }
                const existing = load<Draft>(destination.key + ':draft', emptyDraft).lines
                    .find(row => row.productId === action.line.productId && row.unitId === action.line.unitId)?.quantity ?? 0;
                const quantity = action.delta === undefined ? action.line.quantity : Math.min(2147483647, existing + action.delta);
                await api.post('/visitor/products/' + action.line.productId + '/validate-selection', {
                    party: selected.PartyID, brand: action.line.brandId, unitId: action.line.unitId, quantity,
                }, { signal: request.signal });
                if (request.signal.aborted) return;
                setApprovedAddition({ party: selected.PartyID, line: action.line, delta: action.delta });
            } catch (error) {
                if (!request.signal.aborted) setSelectionError(errors(error));
                return;
            } finally {
                if (selectionRequest.current === request) {
                    selectionRequest.current = null;
                    setSelectionBusy(false);
                }
            }
        }
        if (tab === 'products' && action) {
            restoreCatalog.current = { page, scroll: window.scrollY };
        } else {
            setFilters(emptyFilters);
            setFacets({ brands: [], categories: [] });
            setSearch('');
            lists.current.products = 0;
        }
        setCustomer(selected);
        setPage(1);
        setOffer('');
        setProductDetail(null);
        setSelection(undefined);
        setSelectionError('');
        save(preferences + ':customer', selected);
        if (action?.kind === 'cart') go('cart', [], true);
        else go('products');
    }
    function changeCustomer() {
        restoreCatalog.current = tab === 'products' ? { page, scroll: window.scrollY } : null;
        setCustomer(null);
        setProductDetail(null);
        setPage(1);
        setOffer('');
        save(preferences + ':customer', null);
        if (brand) clear(preferences + ':customer:' + brand);
        setCustomerSearch('');
        setShowRecentCustomers(false);
        if (tab !== 'products') go('home');
    }
    function searchFor(value: string) {
        restoreCatalog.current = null;
        if (tab === 'home') {
            setFilters(emptyFilters);
            setSection(undefined);
            lists.current.products = 0;
        }
        setPage(1);
        setSearch(value);
        go('products');
    }
    function addCatalogLine(put: PutLine, line: DraftLine, delta?: number) {
        if (marketer && !customer) {
            if ((delta ?? line.quantity) > 0) openSelection({ kind: 'add', line, delta });
            return;
        }
        put(line, delta);
    }
    function logout() {
        try {
            for (const key of Object.keys(localStorage)) if (key.startsWith('raga-visitor:' + boot.account + ':')) clear(key);
        } catch { /* Browser storage is optional. */ }
    }

    const customerChoices = <>
        <div className="v-chips" aria-label="فهرست مشتریان">
            <button type="button" disabled={selectionBusy} aria-pressed={!showRecentCustomers} onClick={() => setShowRecentCustomers(false)}>جست‌وجوی مشتریان مجاز</button>
            <button type="button" disabled={selectionBusy} aria-pressed={showRecentCustomers} onClick={() => setShowRecentCustomers(true)}>مشتریان اخیر</button>
        </div>
        {!showRecentCustomers && <label className="v-customer-search">جست‌وجوی مشتری<input placeholder="نام یا کد طرف‌حساب" value={customerSearch}
            disabled={selectionBusy} onChange={event => setCustomerSearch(event.target.value)} /></label>}
        {selectionBusy && <p role="status">در حال بررسی دسترسی کالا و قیمت مشتری…</p>}
        {selectionError && <p className="v-error" role="alert">{selectionError}</p>}
        {customers.loading && <p role="status">{customerSearch.trim() && !showRecentCustomers ? 'در حال جست‌وجوی مشتریان…' : 'در حال دریافت مشتریان…'}</p>}
        {customers.error && <p role="alert">{customers.error} <button onClick={customers.retry}>تلاش مجدد</button></p>}
        {customers.data?.map(entry => <button key={entry.PartyID} className="v-customer" disabled={selectionBusy} onClick={() => void selectCustomer(entry)}>
            <span>{entry.DisplayName}{entry.CustomerCode && <small>کد {digits.format(Number(entry.CustomerCode))}</small>}
                {entry.AddressText && <small>{entry.AddressText}</small>}
                {entry.ContactValue && <small dir="auto">{entry.ContactValue}</small>}</span><LeftOutlined />
        </button>)}
        {customers.data?.length === 0 && <p>{showRecentCustomers
            ? 'مشتری اخیر در محدودهٔ فعلی پیدا نشد.'
            : customerSearch.trim() ? 'مشتری مطابق جست‌وجوی شما پیدا نشد.' : 'مشتری مجازی در محدودهٔ فروش شما پیدا نشد.'}</p>}
    </>;

    return <main className="v-shell">
        <header className={'v-ocean' + (tab === 'home' && !receipt.length ? ' v-home-header' : '')}>
            <div className="v-top">
                {tab === 'home' ? <Logo /> : <h1>{pageTitle}</h1>}
                <button className="v-icon" aria-label={tab === 'home' ? 'اعلان‌ها' : 'بازگشت به خانه'}
                    onClick={() => tab === 'home' ? setNotifications(true) : go('home')} disabled={boot.mode === 'blocked'}>
                    {tab === 'home' ? <BellOutlined /> : <LeftOutlined />}
                </button>
            </div>
            {tab === 'home' && !receipt.length && <div className="v-greeting"><h1>سلام، {boot.customer?.DisplayName || boot.name}</h1><p>به {appName} خوش آمدید</p></div>}
            {!operator && boot.mode === 'customer' && (tab === 'home' || tab === 'products') && <label className="v-search">
                <input aria-label="جست‌وجوی کالا" placeholder="نام، برند یا کد کالا" value={search}
                    onChange={event => searchFor(event.target.value)} />
                <SearchOutlined />
            </label>}
        </header>
        {!online && <p className="v-alert" role="status">ارتباط اینترنت قطع است. پیش‌نویس این دستگاه حفظ می‌شود.</p>}
        {boot.mode === 'blocked' ? <section className="v-panel"><h2>دسترسی سفارش‌گیری فعال نیست</h2><p>ارتباط تجاری فعال و مجوز سفارش‌گیری این حساب را با مدیر سیستم بررسی کنید.</p>
            <form action="/visitor/logout" method="post" onSubmit={logout}><input type="hidden" name="_token" value={csrf} /><button className="v-primary">خروج</button></form>
        </section> : <CartSession key={cartKey} storageKey={cartKey} customer={customer} online={online} tab={tab} go={go} openAllProducts={openAllProducts}
            receipt={receipt} onReceipt={setReceipt} scope={cartScope} approvedAddition={approvedAddition}
            onAdditionConsumed={() => setApprovedAddition(undefined)}
            renderCatalog={(lines, put, locked, repeat, issue) => <>
                {tab === 'home' && receipt.length > 0 && <section className="v-panel v-success">
                    <span><CheckOutlined /></span><h2>سفارش با موفقیت ثبت شد</h2>
                    {receipt.map(order => <article className="v-totals" key={order.OrderID}>
                        <h3>{order.OperationalSellerName || order.BrandName} · سفارش {order.OrderID}</h3>
                        <p>{order.BrandName} · {digits.format(order.ItemCount ?? 0)} قلم · ثبت‌شده</p>
                        {order.SupplierName && <p>تأمین‌کننده‌ها {order.SupplierName}</p>}
                        {order.GrossRial && <p>مبلغ سفارش {rial(order.GrossRial)}</p>}
                        {order.LineDiscountRial && order.OrderDiscountRial && <p>تخفیف {rial(
                            (BigInt(order.LineDiscountRial) + BigInt(order.OrderDiscountRial)).toString())}</p>}
                        {order.GiftSummary && <p>جایزه {order.GiftSummary}</p>}
                        <p>مبلغ نهایی {rial(order.PayableRial)}</p>
                        {receipt.length > 1 && <button className="v-outline" onClick={() => go('orders', [order.OrderID])}>
                            جزئیات سفارش {order.OrderID}
                        </button>}
                    </article>)}
                    <button className="v-primary" onClick={() => { go('orders', receipt.map(order => order.OrderID)); setReceipt([]); }}>
                        {receipt.length === 1 ? 'مشاهده جزئیات سفارش' : 'مشاهده جزئیات سفارش‌ها'}
                    </button>
                    <button className="v-outline" onClick={() => setReceipt([])}>بازگشت به خانه</button>
                </section>}
                {tab === 'home' && !operator && !receipt.length && <>
                    {boot.banners.length ? <BannerCarousel banners={boot.banners} onCatalog={() => openCatalog()} />
                        : <section className="v-promo"><div className="v-promo-fallback">
                            {homeCatalog.data?.initial.items.find(product => product.ImageID)
                                ? <div className="v-promo-product">{homeCatalog.data.initial.items.filter(product => product.ImageID).slice(0, 2).map(product =>
                                    <Picture key={product.ProductID} id={product.ProductID} image={product.ImageID} name={product.Name} />)}</div>
                                : <GiftOutlined />}
                            <h2>خرید عمده</h2><button className="v-outline" onClick={() => openCatalog()}>مشاهده کالاها</button>
                        </div></section>}
                    {homeCatalog.loading && <p role="status" className="v-empty">در حال دریافت کالاها…</p>}
                    {homeCatalog.error && <section className="v-panel" role="alert"><p>{homeCatalog.error}</p>
                        <button className="v-outline" onClick={homeCatalog.retry}>تلاش مجدد</button></section>}
                    {homeCatalog.data && (homeCatalog.data.initial.total === 0
                        ? <p className="v-empty" role="status">در حال حاضر کالای قابل سفارش برای شما وجود ندارد.</p>
                        : <>
                            <BrandRail brands={homeCatalog.data.brands} onSelect={id => openCatalog({ ...emptyFilters, brands: [id] })} onAll={() => go('brands')} />
                            <HomeCategories categories={homeCatalog.data.categories}
                                select={id => openCatalog({ ...emptyFilters, categories: [id] })} />
                            <HomeProducts section="featured" items={homeCatalog.data.featured.items} onAll={() => openCatalog(emptyFilters, 'featured')}
                                onProduct={setProductDetail} add={put} locked={locked} lines={lines} />
                            <HomeProducts section="recent" items={homeCatalog.data.recent.items} onAll={() => openCatalog(emptyFilters, 'recent')}
                                onProduct={setProductDetail} add={put} locked={locked} lines={lines} />
                        </>)}
                </>}
                {tab === 'brands' && <>
                    {brandDirectory.loading && <p className="v-empty" role="status">در حال دریافت برندها…</p>}
                    {brandDirectory.error && <p className="v-error" role="alert">{brandDirectory.error} <button type="button" onClick={brandDirectory.retry}>تلاش مجدد</button></p>}
                    {directoryBrands && <BrandDirectory brands={directoryBrands}
                        onSelect={id => buying ? selectBrand(id) : openCatalog({ ...emptyFilters, brands: [id] })} />}
                </>}
                {picker && !receipt.length && <section className="v-panel">
                    <h2>{buying ? 'خرید از تأمین‌کننده' : tab === 'home' ? 'ثبت سفارش جدید' : 'انتخاب مشتری'}</h2>
                    {!buying && boot.salesPartyName && <p>فروشنده {boot.salesPartyName}</p>}
                    {changeOperation && <div className="v-chips" aria-label="نوع عملیات">
                        <button type="button" aria-pressed={!buying} onClick={() => changeOperation('sales')}>سفارش مشتری</button>
                        <button type="button" aria-pressed={buying} onClick={() => changeOperation('purchase')}>خرید از تأمین‌کننده</button>
                    </div>}
                    {buying && <label>برند<select aria-label="برند" value={brand} onChange={event => selectBrand(Number(event.target.value))}>
                        <option value={0}>انتخاب برند</option>{availableBrands.map(entry => <option value={entry.BrandID} key={entry.BrandID}>{entry.Name}</option>)}
                    </select></label>}
                    {buying && brand > 0 && <button className="v-outline" onClick={() => go('products')}>مشاهدهٔ کالاها</button>}
                    {marketer && !selection && customerChoices}
                </section>}
                {tab === 'products' && (!operator || catalogScope) && <section className="v-list">
                    {operator && <><div className="v-heading"><div><h2>{customer?.DisplayName ?? 'کاتالوگ محصولات'}</h2>
                        {marketer && customer && <small className="v-order-date-label">کد مشتری {String(customer.CustomerCode ?? customer.PartyID)}</small>}</div>
                        <button onClick={buying ? () => go('home') : customer ? changeCustomer : () => openSelection({ kind: 'choose' })}>
                            {buying ? 'انتخاب برند' : customer ? 'لغو انتخاب مشتری' : 'شروع سفارش‌گیری'}</button></div>
                        <div className="v-search"><input aria-label="جست‌وجوی کالا" placeholder="نام یا کد کالا" value={search} onChange={event => searchFor(event.target.value)} />
                            {marketer && search && <button className="v-icon" type="button" aria-label="پاک کردن جست‌وجوی کالا"
                                onClick={() => searchFor('')}><CloseOutlined /></button>}<SearchOutlined /></div>
                    </>}
                    {!buying && <><div className="v-filter-bar">
                        <button className="v-outline" type="button" aria-label={'فیلتر کالاها' + (filterCount ? '، ' + digits.format(filterCount) + ' فیلتر فعال' : '')}
                            onClick={() => setFilterOpen(true)}><FilterOutlined aria-hidden="true" /> فیلتر کالاها
                            {filterCount > 0 && <b>{digits.format(filterCount)}</b>}</button>
                        {catalogTotal !== undefined && <span>{digits.format(catalogTotal)} کالا</span>}
                    </div>
                        {filterCount > 0 && <div className="v-chips v-active-filters" aria-label="فیلترهای فعال">
                            {(['brands', 'categories'] as const).flatMap(key => filters[key].map(id => {
                                const label = key === 'brands' ? facets.brands.find(entry => entry.BrandID === id)?.Name
                                    : facets.categories.find(entry => entry.ProductCategoryID === id)?.DisplayName;
                                return <button aria-label={'حذف فیلتر ' + (label ?? digits.format(id))} type="button" key={key + id}
                                    onClick={() => applyFilters({ ...filters, [key]: filters[key].filter(value => value !== id) })}>{label ?? digits.format(id)} <CloseOutlined /></button>;
                            }))}
                            <button type="button" onClick={() => applyFilters(emptyFilters)}>پاک کردن همه</button>
                        </div>}
                        {filterOpen && <CatalogFilters value={filters} {...facets} brandScopedCategories={marketer} total={catalogTotal}
                            onClose={() => setFilterOpen(false)} onApply={applyFilters} />}
                    </>}
                    {buying && <div className="v-chips"><button aria-pressed={!category} onClick={() => { setPage(1); setCategory(0); }}>همه دسته‌ها</button>
                            {facets.categories.map(entry => <button key={entry.ProductCategoryID}
                                aria-pressed={category === entry.ProductCategoryID} onClick={() => { setPage(1); setCategory(entry.ProductCategoryID); }}>{entry.DisplayName}</button>)}</div>}
                    {operator && customer && <div className="v-chips" aria-label="پیشنهادهای فروش">
                        {([['', 'همه کالاها'], ['gift', 'دارای شرایط جایزه'], ['discount', 'دارای شرایط تخفیف']] as const).map(([id, label]) =>
                            <button key={id} type="button" aria-pressed={offer === id} onClick={() => { setOffer(id); setPage(1); }}>{label}</button>)}
                    </div>}
                    {issue && <p className="v-error" role="alert">{issue}</p>}
                    {catalogItems.map(product => <CatalogRow key={product.ProductID} product={product} lines={lines} onChange={(line, delta) => addCatalogLine(put, line, delta)}
                        locked={locked || (marketer && !customer && !online)}
                        online={online} scope={catalogScope && { ...catalogScope, brand: product.BrandID ?? catalogScope.brand }}
                        onDetail={() => setProductDetail(product)} />)}
                    {catalog.loading && <p role="status" className="v-empty">در حال دریافت کالاها…</p>}
                    {catalog.error && <p className="v-error" role="alert">{catalog.error}<button onClick={catalog.retry}>تلاش دوباره</button></p>}
                    {page === 1 && catalog.data?.items.length === 0 && <p className="v-empty">کالایی پیدا نشد.</p>}
                    {!catalog.loading && !catalog.error && (catalogTotal ?? 0) > page * 24 && <div className="v-pagination">
                        <button className="v-outline" type="button" onClick={() => setPage(previous => previous + 1)}>نمایش کالاهای بیشتر</button>
                    </div>}
                </section>}
                {tab === 'orders' && online && <Suspense fallback={<p className="v-empty" role="status">در حال باز کردن سوابق…</p>}>
                    <OrderHistoryPanel history={{ ...history, data: historyRows }} receiptIds={receiptOrderIds} showAll={() => go('orders')}
                        search={orderSearch} onSearch={value => { setOrderSearch(value); setOrderPage(1); }}
                        dates={orderDates.value} onDates={(value, from, through) => { setOrderDates({ value, from, through }); setOrderPage(1); }}
                        pagination={pagedHistory ? { page: orderPage, pageSize: historyPage?.pageSize ?? 25, total: historyPage?.total ?? 0,
                            onPage: setOrderPage, status: orderStatus, onStatus: value => { setOrderStatus(value); setOrderPage(1); } } : undefined}
                        seller={!operator && !boot.managedCustomer ? { options: sellerOptions, value: orderSeller,
                            search: orderSellerSearch, onSearch: setOrderSellerSearch, loading: orderSellers.loading, error: orderSellers.error,
                            onChange: value => { setOrderSeller(value); setOrderPage(1); } } : undefined}
                        money={rial} issue={issue} locked={locked || !online} repeat={repeat}
                        canRepeat={order => !lines.length && (!operator || (availableBrands.some(entry => entry.BrandID === Number(order.details?.group.BrandID))
                            && Number(order.details?.group.CustomerPartyID) === customer?.PartyID))} />
                </Suspense>}
                {tab === 'profile' && <section className="v-panel"><h2>{boot.name}</h2>
                    {marketerHistory ? <dl className="v-order-amounts">
                        <div><dt>شرکت مرتبط</dt><dd>{boot.salesPartyName}</dd></div>
                        <div><dt>نقش عملیاتی</dt><dd>{boot.operatorRoles?.filter(role => role.Code !== 'PURCHASE_OPERATOR')
                            .map(role => role.DisplayName).join('، ')}</dd></div>
                    </dl> : customer && <p>{customer.DisplayName}</p>}
                    <button className="v-outline v-profile-orders" type="button" onClick={() => go('orders')}><SolutionOutlined />{orderTitle}</button>
                    <AccountPassword csrf={csrf} />
                    <VisitorInstall />
                    {push.accountButton}
                    <form action="/visitor/logout" method="post" onSubmit={logout}>
                        <input type="hidden" name="_token" value={csrf} /><button className="v-outline">خروج از حساب</button>
                    </form></section>}
                {(tab === 'home' || tab === 'products') && productDetail && <Sheet title="جزئیات کالا" onClose={() => setProductDetail(null)}>
                    <CatalogRow product={productDetail} lines={lines} onChange={(line, delta) => addCatalogLine(put, line, delta)}
                        locked={locked || (marketer && !customer && !online)} online={online}
                        scope={catalogScope && { ...catalogScope, brand: productDetail.BrandID ?? catalogScope.brand }} />
                </Sheet>}
            </>} />}
        {selection && <Sheet title="انتخاب مشتری" onClose={closeSelection}>
            {selection.kind === 'add' && <p>مشتری خرید «{selection.line.name}» را انتخاب کنید.</p>}
            {customerChoices}
        </Sheet>}
        {push.prompt}
        {notifications && <aside className="v-overlay" role="dialog" aria-modal="true" aria-label="اعلان‌ها"><section className="v-panel">
            <button className="v-icon" aria-label="بستن" onClick={() => setNotifications(false)}><CloseOutlined /></button><h2>اعلان‌ها</h2>
            {inbox.loading && <p role="status">در حال دریافت اعلان‌ها…</p>}
            {inbox.error && <p role="alert">{inbox.error}</p>}
            {inbox.data?.map((row, index) => <p key={row.MessageID + ':' + index} className={row.IsRead ? undefined : 'v-unread'}>{row.Subject}</p>)}
            {inbox.data?.length === 0 && <p>اعلانی وجود ندارد.</p>}
        </section></aside>}
    </main>;
}

function CartSession({ storageKey, customer, scope, online, tab, go, openAllProducts, receipt, onReceipt, renderCatalog, approvedAddition, onAdditionConsumed }: {
    storageKey: string; customer: Customer | null; scope?: OperatorScope; online: boolean;
    tab: Tab; go: (tab: Tab) => void; openAllProducts: () => void; receipt: ReceiptOrder[]; onReceipt: (orders: ReceiptOrder[]) => void;
    approvedAddition?: ApprovedAddition; onAdditionConsumed: () => void;
    renderCatalog: (lines: DraftLine[], put: PutLine, locked: boolean,
        repeat: (orderId: string, brandId?: number) => Promise<void>, issue: string) => React.ReactNode;
}) {
    const draftKey = storageKey + ':draft';
    const confirmKey = storageKey + ':confirm';
    const [draft, setDraft] = useState(() => load(draftKey, emptyDraft));
    const [pending, setPending] = useState(() => load<Pending | null>(confirmKey, null));
    const [preview, setPreview] = useState<{ input: string; data: Calculation }>();
    const [quoteRetry, setQuoteRetry] = useState(0);
    const [quoteFailure, setQuoteFailure] = useState<{ input: string; message: string }>();
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const inFlight = useRef(false);
    const canEdit = !pending && !busy;
    const isCurrent = useRef(true);
    useEffect(() => { isCurrent.current = true; return () => { isCurrent.current = false; }; }, []);
    useEffect(() => {
        function synchronize(event: StorageEvent) {
            if (event.key === draftKey) setDraft(load(draftKey, emptyDraft));
            if (event.key === confirmKey) setPending(load<Pending | null>(confirmKey, null));
        }
        window.addEventListener('storage', synchronize);
        return () => window.removeEventListener('storage', synchronize);
    }, [draftKey, confirmKey]);
    useEffect(() => { if (!online) setPreview(undefined); }, [online]);
    const serialize = (source: Draft) => JSON.stringify({
        items: source.lines.map(({ productId, unitId, quantity }) => ({ productId, unitId, quantity })),
        payment: source.payment, requestId: source.requestId, ...scope,
        ...(scope?.operation === 'sales' && source.lines.some(line => line.brandId && line.brandId !== scope.brand) ? { brand: undefined } : {}),
    });
    const input = serialize(draft);
    const calc = online && preview?.input === input ? preview.data : undefined;
    const showingSummary = tab === 'products' && draft.lines.length > 0;
    const payable = calc ? payableForAllBrands(calc.orders) : undefined;
    const readyForQuote = tab === 'cart' && online && !pending && !!draft.payment && draft.lines.length > 0 && !!customer;
    const quoteError = quoteFailure?.input === input ? quoteFailure.message : undefined;
    const calculating = readyForQuote && !calc && !quoteError;
    useEffect(() => {
        if (!readyForQuote) {
            setQuoteFailure(undefined);
            return;
        }
        const shared = load<Pending | null>(confirmKey, null);
        if (shared) {
            setPending(shared);
            return;
        }
        const request = JSON.parse(input) as { items: Item[]; payment: string; requestId?: string; party?: number };
        if (!request.requestId) {
            let cancelled = false;
            void withDraftLock(draftKey, () => {
                if (cancelled) return;
                const saved = load(draftKey, emptyDraft);
                const current = saved.requestId ? saved : { ...saved, requestId: messageRequestId() };
                if (saved.requestId || save(draftKey, current)) setDraft(current);
                else setQuoteFailure({ input, message: 'ذخیرهٔ سبد در حافظهٔ مرورگر ممکن نشد.' });
            }).catch(error => { if (!cancelled) setQuoteFailure({ input, message: errors(error) }); });
            return () => { cancelled = true; };
        }
        setQuoteFailure(undefined);
        setPreview(undefined);
        return queueQuote(
            signal => api.post<Calculation>('/visitor/calculate', request, { signal }).then(({ data }) => data),
            data => setPreview({ input, data }),
            issue => setQuoteFailure({ input, message: errors(issue) }),
        );
    }, [readyForQuote, input, quoteRetry, confirmKey, draftKey]);
    function editDraft(update: (current: Draft) => Draft) {
        return withDraftLock(draftKey, () => {
            const saved = load<Pending | null>(confirmKey, null);
            if (saved) {
                if (isCurrent.current) setPending(saved);
                return;
            }
            const current = load(draftKey, draft);
            const updated = update(current);
            if (updated === current) return;
            const next = { ...updated, requestId: messageRequestId() };
            const stored = save(draftKey, next);
            if (isCurrent.current) {
                if (stored) setDraft(next);
                else setError('ذخیرهٔ سبد در حافظهٔ مرورگر ممکن نشد.');
            }
        }).catch(issue => { if (isCurrent.current) setError(errors(issue)); });
    }
    function put(line: DraftLine, delta?: number) {
        if (!canEdit) return;
        setError('');
        editDraft(previous => {
            const index = previous.lines.findIndex(row => row.productId === line.productId && row.unitId === line.unitId);
            const lines = [...previous.lines];
            const count = lines[index]?.quantity ?? 0;
            const quantity = delta === undefined ? line.quantity : Math.min(2147483647, Math.max(0, count + delta));
            if (count === quantity) return previous;
            if (index >= 0) {
                if (quantity) lines[index] = { ...line, quantity };
                else lines.splice(index, 1);
            } else if (quantity) lines.push({ ...line, quantity });
            return { ...previous, lines };
        });
    }
    const consumedAddition = useRef<ApprovedAddition | undefined>(undefined);
    useEffect(() => {
        if (!approvedAddition || approvedAddition.party !== customer?.PartyID || consumedAddition.current === approvedAddition) return;
        consumedAddition.current = approvedAddition;
        onAdditionConsumed();
        if (!canEdit) {
            setError('ابتدا وضعیت ثبت قبلی سفارش را بررسی کنید.');
            return;
        }
        put(approvedAddition.line, approvedAddition.delta);
    }, [approvedAddition, customer?.PartyID]);
    function changeUnit(line: DraftLine, unitId: number) {
        if (!canEdit) return;
        setError('');
        editDraft(previous => {
            const current = previous.lines.find(row => row.productId === line.productId && row.unitId === line.unitId);
            if (!current || current.unitId === unitId) return previous;
            if (previous.lines.some(row => row.productId === line.productId && row.unitId === unitId)) {
                setError('این بسته‌بندی در سبد وجود دارد. تعداد همان ردیف را ویرایش کنید.');
                return previous;
            }
            const from = current.units.find(unit => unit.PackagingTypeID === current.unitId)?.BaseUnits;
            const to = current.units.find(unit => unit.PackagingTypeID === unitId)?.BaseUnits;
            if (!from || !to || BigInt(to) <= 0n) {
                setError('برای تغییر بسته‌بندی این قلم، واحد و تعداد را در فهرست کالاها انتخاب کنید.');
                return previous;
            }
            const total = BigInt(current.quantity) * BigInt(from);
            const converted = total / BigInt(to);
            if (total % BigInt(to) !== 0n || converted < 1n || converted > 2147483647n) {
                setError('تعداد این قلم دقیقاً به بسته‌بندی انتخاب‌شده تبدیل نمی‌شود.');
                return previous;
            }
            return { ...previous, lines: previous.lines.map(row =>
                row === current ? { ...row, unitId, quantity: Number(converted) } : row) };
        });
    }
    async function repeat(orderId: string, brandId?: number) {
        if (!online || inFlight.current || pending || draft.lines.length) return;
        inFlight.current = true;
        setBusy(true);
        setError('');
        try {
            const lines = await readApi<DraftLine[]>('orders/' + encodeURIComponent(orderId) + '/repeat',
                scope && { ...scope, brand: brandId ?? scope.brand });
            if (isCurrent.current) {
                await editDraft(current => current.lines.length ? current : { lines, payment: '' });
                go('cart');
                setPreview(undefined);
            }
        } catch (error) {
            if (isCurrent.current) setError(errors(error));
        } finally {
            inFlight.current = false;
            if (isCurrent.current) setBusy(false);
        }
    }
    async function confirm() {
        if (!online || inFlight.current) return;
        inFlight.current = true;
        setBusy(true);
        setError('');
        let attempt: Pending | null = null;
        try {
            attempt = await withDraftLock(draftKey, () => {
                const shared = load<Pending | null>(confirmKey, null);
                if (shared) return shared;
                const persisted = load(draftKey, emptyDraft);
                if (serialize(persisted) !== input || !calc?.quote) {
                    setDraft(persisted);
                    setPending(null);
                    setPreview(undefined);
                    setError('سبد در تب دیگری تغییر کرده است. دوباره محاسبه کنید.');
                    return null;
                }
                const next = { input, quote: calc.quote, requestId: calc.requestId };
                if (!save(confirmKey, next)) {
                    setError('ذخیرهٔ شناسهٔ سفارش در حافظهٔ مرورگر ممکن نشد.');
                    return null;
                }
                return next;
            });
            if (!attempt) return;
            setPending(attempt);
            const { data } = await api.post<{ orders: ReceiptOrder[] }>('/visitor/confirm', {
                ...JSON.parse(attempt.input), quote: attempt.quote, requestId: attempt.requestId,
            }, { timeout: 30_000 });
            if (!validCheckoutReceipt(data?.orders)) {
                if (isCurrent.current) setError(checkoutPendingMessage);
                return;
            }
            const completed = attempt;
            const next = await withDraftLock(draftKey, () => {
                const latest = load(draftKey, emptyDraft);
                if (load<Pending | null>(confirmKey, null)?.requestId !== completed.requestId) return latest;
                const updated = serialize(latest) === completed.input ? emptyDraft : latest;
                if (!save(draftKey, updated)) return latest;
                clear(confirmKey);
                return updated;
            });
            if (isCurrent.current) {
                setDraft(next);
                setPending(load<Pending | null>(confirmKey, null));
                setPreview(undefined);
                onReceipt(data.orders);
                go('home');
            }
        } catch (error) {
            if (attempt && axios.isAxiosError(error) && error.response?.status === 409) {
                const rejected = attempt;
                await withDraftLock(draftKey, () => {
                    if (load<Pending | null>(confirmKey, null)?.requestId === rejected.requestId) clear(confirmKey);
                });
                if (isCurrent.current) { setPending(load<Pending | null>(confirmKey, null)); setPreview(undefined); }
            }
            if (isCurrent.current) setError(attempt && axios.isAxiosError(error) && !error.response ? checkoutPendingMessage : errors(error));
        } finally {
            inFlight.current = false;
            if (isCurrent.current) setBusy(false);
        }
    }
    return <>
        {tab !== 'cart' && renderCatalog(draft.lines, put, !canEdit, repeat, error)}
        {tab === 'cart' && <section className="v-list">
            {draft.lines.length === 0 && !pending && <p className="v-empty">سبد خرید خالی است.</p>}
            {draft.lines.map(line => <article className="v-product" key={`${line.productId}:${line.unitId}`}>
                <Picture id={line.productId} image={line.image} scope={scope && { ...scope, brand: line.brandId ?? scope.brand }} name={line.name} />
                <div className="v-product-copy"><h3>{line.name}</h3><select aria-label={'بسته‌بندی ' + line.name} disabled={!canEdit}
                    value={line.unitId} onChange={event => changeUnit(line, Number(event.target.value))}>{line.units.map(unit =>
                        <option key={unit.PackagingTypeID} value={unit.PackagingTypeID}>{unit.Name}</option>)}</select></div>
                <div className="v-product-actions"><button className="v-icon" aria-label={'حذف ' + line.name}
                    disabled={!canEdit} onClick={() => put({ ...line, quantity: 0 })}><DeleteOutlined /></button>
                    <Quantity name={line.name} count={line.quantity} disabled={!canEdit} onChange={quantity => put({ ...line, quantity })}
                        onStep={delta => put(line, delta)} /></div>
            </article>)}
            {(draft.lines.length > 0 || pending) && <div className="v-panel">
                {customer && <p>مشتری {customer.DisplayName}</p>}
                <label>نحوه پرداخت<select value={draft.payment} disabled={!canEdit}
                    onChange={event => { const payment = event.target.value; setError(''); editDraft(previous => ({ ...previous, payment })); }}>
                    <option value="">انتخاب روش پرداخت</option><option value="CASH">نقدی</option><option value="NON_CASH">غیرنقدی</option>
                </select></label>
                {calc?.orders.map(order => <section key={order.group.BrandID} className="v-totals">
                    <h3>{order.group.BrandName}</h3>
                    {order.group.OperationalSellerName && <p>فروشنده {order.group.OperationalSellerName}</p>}
                    <p>تأمین‌کننده {order.group.SupplierName}</p>
                    {order.group.ResponsibleName && <p>مسئول سفارش {order.group.ResponsibleName}</p>}
                    <OrderBreakdown order={order} money={rial} />
                    {!order.complete && <p role="alert" className="v-alert">محاسبه مالی ناقص است.</p>}
                </section>)}
                {calc && calc.orders.length > 1 && payable !== undefined && <p className="v-payable">مجموع قابل پرداخت {rial(payable)}</p>}
                {error && <p role="alert" className="v-error">{error}</p>}
                {calculating && <p role="status">در حال به‌روزرسانی مبلغ سفارش…</p>}
                {quoteError && <p role="alert" className="v-error">{quoteError}</p>}
                {pending && <p role="status">نتیجهٔ ثبت قبلی مشخص نیست. برای بازیابی نتیجه، همین درخواست را دوباره بررسی کنید.</p>}
                {(pending || calc?.quote) && <button className="v-primary" disabled={busy || calculating || !online}
                    onClick={() => void confirm()}>{busy ? 'در حال بررسی…' : pending ? 'بررسی نتیجهٔ ثبت' : 'تأیید و ثبت سفارش'}</button>}
                {!pending && (quoteError || (calc && !calc.quote)) && <button className="v-outline" disabled={!online}
                    onClick={() => { setError(''); setQuoteRetry(count => count + 1); }}>محاسبهٔ دوباره</button>}
            </div>}
        </section>}
        {!receipt.length && showingSummary && <div className="v-cart-summary-spacer" aria-hidden="true" />}
        {!receipt.length && <nav aria-label={'منوی ' + shortName} className="v-nav">
            {showingSummary && <button type="button" className="v-cart-summary" onClick={() => go('cart')}>
                <span>مشاهدهٔ سبد · {digits.format(draft.lines.length)} قلم</span>
                <span>{payable === undefined ? 'محاسبه در سبد خرید' : rial(payable)}</span>
            </button>}
            {navigation.map(({ id, title, Icon }) => <button key={id} onClick={id === 'products' ? openAllProducts : () => go(id)}
                aria-current={tab === id ? 'page' : undefined}>
                <span><Icon /></span><small>{title}</small>
            </button>)}
            <button type="button" className="v-cart-entry" aria-label={'سبد خرید، ' + digits.format(draft.lines.length) + ' قلم'}
                aria-current={tab === 'cart' ? 'page' : undefined} onClick={() => go('cart')}>
                <span><ShoppingCartOutlined /><b>{digits.format(draft.lines.length)}</b></span><small>سبد خرید</small>
            </button>
        </nav>}
    </>;
}

if ('serviceWorker' in navigator && window.isSecureContext) {
    navigator.serviceWorker.register('/visitor-worker.js', { scope: '/visitor/' }).catch(() => undefined);
}
createRoot(document.getElementById('visitor')!).render(boot.login ? <Login /> : <VisitorRoot />);
