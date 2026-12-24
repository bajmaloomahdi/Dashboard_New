import { Head, Link, useRemember } from '@inertiajs/react';
import { AppstoreOutlined, ExperimentOutlined, FilterOutlined, GiftOutlined, SearchOutlined, SkinOutlined, StarOutlined, TagsOutlined } from '@ant-design/icons';
import { Alert, Button, Checkbox, Drawer, Empty, Input, Pagination, Select, Skeleton, Tree } from 'antd';
import axios from 'axios';
import { useEffect, useRef, useState } from 'react';
import ShopLayout, { AddToCart, digits, ProductPhoto, shopTheme, type Product } from './ShopLayout';

type Category = { ProductCategoryID: number; ParentCategoryID: number | null; DisplayName: string };
type Banner = { id: string; url: string; destination?: string | null; placement?: 'home' | 'catalog' };
type CatalogData = { items: Product[]; total: number; brands: { BrandID: number; Name: string; LogoUrl?: string | null }[]; categories: Category[] };
const empty: CatalogData = { items: [], total: 0, brands: [], categories: [] };
const defaults = { search: '', brands: [] as number[], categories: [] as number[], direction: 'asc', page: 1 };
const displayName = (product: Product) => product.ShortName?.trim() || product.Name;

export default function Catalog({ shopBanners = [], showAllProducts = false }: { shopBanners?: Banner[]; showAllProducts?: boolean }) {
    const [query, setQuery] = useRemember(defaults, 'Shop/Catalog');
    const [data, setData] = useState(empty);
    const [pending, setPending] = useState(true);
    const [error, setError] = useState(false);
    const [drawer, setDrawer] = useState(false);
    const [retry, setRetry] = useState(0);
    const [homeProducts, setHomeProducts] = useState<Product[]>([]);
    const [listing, setListing] = useRemember(showAllProducts, 'Shop/Listing');
    const [brandOverflow, setBrandOverflow] = useState(false);
    const [featuredOnly, setFeaturedOnly] = useState(false);
    const [featured, setFeatured] = useState<Product[]>([]);
    const [recent, setRecent] = useState<Product[]>([]);
    const [slide, setSlide] = useState(0);
    const [paused, setPaused] = useState(false);
    const touchStart = useRef<number | null>(null);
    const results = useRef<HTMLElement>(null);
    const brandsRail = useRef<HTMLDivElement>(null);
    const categoriesRail = useRef<HTMLDivElement>(null);
    function change(patch: Partial<typeof defaults>) {
        setPending(true);
        setListing(true);
        setQuery((old) => ({ ...old, page: 1, ...patch }));
    }

    useEffect(() => {
        const controller = new AbortController();
        const timer = setTimeout(() => {
            const params = new URLSearchParams({ page: String(query.page), direction: query.direction, search: query.search.trim() });
            if (featuredOnly) params.set('section', 'featured');
            query.brands.forEach((id) => params.append('brands[]', String(id)));
            query.categories.forEach((id) => params.append('categories[]', String(id)));
            axios.get<CatalogData>('/shop/catalog', { params, signal: controller.signal, headers: { Accept: 'application/json' } })
                .then(({ data: result }) => { if (!controller.signal.aborted) { setData(result); setError(false); if (!featuredOnly && !query.search && !query.brands.length && !query.categories.length && query.page === 1) setHomeProducts(result.items); } })
                .catch(() => { if (!controller.signal.aborted) setError(true); })
                .finally(() => { if (!controller.signal.aborted) setPending(false); });
        }, 220);
        return () => { clearTimeout(timer); controller.abort(); };
    }, [query, retry, featuredOnly]);

    useEffect(() => {
        const rail = brandsRail.current;
        if (!rail) return;
        const measure = () => setBrandOverflow(rail.scrollWidth > rail.clientWidth + 1);
        const observer = new ResizeObserver(measure);
        observer.observe(rail);
        measure();
        return () => observer.disconnect();
    }, [data.brands, listing]);

    useEffect(() => {
        if (listing) return;
        const controller = new AbortController();
        const loadSection = (section: 'featured' | 'recent', save: (items: Product[]) => void) =>
            axios.get<CatalogData>('/shop/catalog', {
                params: { section, size: 8 }, signal: controller.signal, headers: { Accept: 'application/json' },
            }).then(({ data: result }) => { if (!controller.signal.aborted) save(result.items); })
                .catch(() => { if (!controller.signal.aborted) save([]); });
        void loadSection('featured', setFeatured);
        void loadSection('recent', setRecent);
        return () => controller.abort();
    }, [listing, retry]);

    const pageBanners = shopBanners.filter(item => (item.placement ?? 'home') === (listing ? 'catalog' : 'home'));
    const productBanners = listing || pageBanners.length ? [] : homeProducts.filter((item) => item.ImageID).slice(0, 4);
    const bannerKeys = pageBanners.length ? pageBanners.map((item) => item.id) : productBanners.map((item) => item.ProductID);
    const slideCount = bannerKeys.length;
    const currentSlide = slide % Math.max(1, slideCount);
    const banner = productBanners[currentSlide];
    const customBanner = pageBanners[currentSlide];
    const bannerImage = customBanner && <img className="shop-custom-banner" src={customBanner.url} alt={'بنر فروشگاه ' + digits.format(currentSlide + 1)} />;
    useEffect(() => {
        if (paused || slideCount < 2 || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
        const timer = setInterval(() => setSlide((index) => (index + 1) % slideCount), 6200);
        return () => clearInterval(timer);
    }, [paused, listing, slideCount]);
    useEffect(() => { setSlide(0); setPaused(false); }, [listing]);
    const moveSlide = (delta: number) => { if (slideCount) setSlide((index) => (index % slideCount + delta + slideCount) % slideCount); };

    const showCatalog = () => { setFeaturedOnly(false); setListing(true); window.scrollTo({ top: 0, behavior: 'auto' }); };
    const choose = (key: 'brands' | 'categories', id: number) => {
        const current = query[key];
        change({ [key]: current.includes(id) ? current.filter((value) => value !== id) : [...current, id] });
        if (!listing) window.scrollTo({ top: 0, behavior: 'auto' });
    };
    const filterCount = query.brands.length + query.categories.length;
    const brandOptions = data.brands.map((brand) => ({ value: Number(brand.BrandID), label: brand.Name }));
    const categoryTree = data.categories.map((item) => ({ id: Number(item.ProductCategoryID), pId: item.ParentCategoryID == null ? 0 : Number(item.ParentCategoryID),
        value: Number(item.ProductCategoryID), title: item.DisplayName }));
    const categoryNodes = new Map(categoryTree.map(item => [item.id, { key: item.id, title: item.title, children: [] as { key: number; title: string }[] }]));
    const categoryRoots = categoryTree.flatMap(item => {
        const node = categoryNodes.get(item.id)!;
        const parent = categoryNodes.get(item.pId);
        if (!parent) return [node];
        parent.children.push(node);
        return [];
    });
    const filters = () => <>
        <fieldset className="shop-filter-group">
            <legend>دسته‌بندی</legend>
            {categoryRoots.length ? <Tree checkable checkStrictly selectable={false} treeData={categoryRoots}
                checkedKeys={{ checked: query.categories, halfChecked: [] }}
                onCheck={keys => { if (!Array.isArray(keys) && keys.checked.length <= 100) change({ categories: keys.checked.map(Number) }); }} />
                : <span>دسته‌بندی موجود نیست</span>}
        </fieldset>
        <fieldset className="shop-filter-group">
            <legend>برند</legend>
            {brandOptions.length ? <div className="shop-filter-checks">{brandOptions.map(brand =>
                <Checkbox key={brand.value} checked={query.brands.includes(brand.value)}
                    disabled={query.brands.length >= 100 && !query.brands.includes(brand.value)}
                    onChange={() => choose('brands', brand.value)}>{brand.label}</Checkbox>)}</div>
                : <span>برندی موجود نیست</span>}
        </fieldset>
        <Button block disabled={!filterCount && !query.search} onClick={() => change(defaults)}>پاک کردن فیلترها</Button>
    </>;
    const categoryIcon = (name: string) => {
        if (/پوست|آرایش/.test(name)) return <SkinOutlined />;
        if (/بو|عطر|رایحه/.test(name)) return <ExperimentOutlined />;
        if (/هدیه|پک/.test(name)) return <GiftOutlined />;
        return <TagsOutlined />;
    };
    const shownItems = data.items;
    const card = (product: Product, index: number) => <article className="shop-card" key={product.ProductID}>
        <Link href={'/shop/products/' + product.ProductID} className="shop-card-image" aria-label={product.Name}>
            <ProductPhoto product={product} eager={index < 2 && listing} />
        </Link>
        <div className="shop-card-body">
            <span className="shop-card-brand">{product.BrandName || product.CategoryName}</span>
            <Link href={'/shop/products/' + product.ProductID} className="shop-card-name">{displayName(product)}</Link>
            {product.BaseSaleAmount != null && /^\d+$/.test(product.BaseSaleAmount) &&
                <span className="shop-card-price"><bdi>{digits.format(BigInt(product.BaseSaleAmount))}</bdi> ریال <small>برای هر عدد</small></span>}
            <span className="shop-muted shop-code">کد کالا <bdi>{product.ProductCode}</bdi></span>
            {(product.HasGift || product.HasDiscount) && <small className="shop-muted">
                {[product.HasGift && 'شرایط جایزه', product.HasDiscount && 'شرایط تخفیف'].filter(Boolean).join(' · ')}
            </small>}
            <AddToCart product={product} />
        </div>
    </article>;
    const search = <Input size="large" allowClear prefix={<SearchOutlined />} aria-label="جست‌وجوی کالا"
        placeholder="جست‌وجوی کالا، برند یا کد کالا…" value={query.search} maxLength={150}
        onChange={(event) => change({ search: event.target.value })} />;
    const showcase = <section className={customBanner ? 'shop-showcase shop-showcase-custom' : 'shop-showcase'} aria-label={listing ? 'بنر تمام محصولات' : 'ویترین فروشگاه'} aria-roledescription="اسلایدر"
                onMouseEnter={() => setPaused(true)} onMouseLeave={() => setPaused(false)}
                onFocusCapture={() => setPaused(true)} onBlurCapture={(event) => { if (!event.currentTarget.contains(event.relatedTarget)) setPaused(false); }}
                onTouchStart={(event) => { touchStart.current = event.touches[0].clientX; setPaused(true); }}
                onTouchEnd={(event) => {
                    const distance = event.changedTouches[0].clientX - (touchStart.current ?? event.changedTouches[0].clientX);
                    if (Math.abs(distance) > 40) moveSlide(distance > 0 ? 1 : -1);
                    touchStart.current = null; setPaused(false);
                }}>
                {customBanner ? (customBanner.destination
                    ? <a className="shop-custom-banner-link" href={customBanner.destination}>{bannerImage}</a>
                    : bannerImage) : <>
                <div className="shop-showcase-copy">
                    <span>{banner?.BrandName || shopTheme.name}</span>
                    <h1>{banner ? displayName(banner) : listing ? 'تمام محصولات' : 'کالاهای فروشگاه'}</h1>
                    <p>{banner?.CategoryName || 'عرضهٔ سازمانی و خرید عمده'}</p>
                    {!listing && <Button type="primary" size="large" onClick={showCatalog}>مشاهده محصولات</Button>}
                </div>
                {banner && <Link href={'/shop/products/' + banner.ProductID} className="shop-showcase-photo"><ProductPhoto product={banner} eager /></Link>}
                </>}
                {slideCount > 1 && <>
                    <button className="shop-slider-arrow shop-slider-prev" aria-label="اسلاید قبلی" onClick={() => moveSlide(-1)}>‹</button>
                    <button className="shop-slider-arrow shop-slider-next" aria-label="اسلاید بعدی" onClick={() => moveSlide(1)}>›</button>
                    <div className="shop-slider-dots">{bannerKeys.map((key, index) => <button key={key}
                        aria-label={'اسلاید ' + digits.format(index + 1)} aria-pressed={index === currentSlide} onClick={() => setSlide(index)} />)}</div>
                </>}
            </section>;
    return <ShopLayout search={search} onCategories={() => listing ? setDrawer(true) : document.getElementById('shop-categories')?.scrollIntoView({ behavior: 'smooth' })}>
        <Head title={listing ? 'تمام محصولات' : 'فروشگاه'} />
        {listing && <div className="shop-shell shop-catalog-banner">{showcase}</div>}
        {!listing && <div className="shop-shell shop-home">
            {showcase}
            {data.brands.length > 0 && <section id="shop-brands" className="shop-home-section">
                <h2>برندهای ما</h2>
                <div className="shop-rail-wrap">
                    {brandOverflow && <button aria-label="برند قبلی" className="shop-rail-arrow" onClick={() => brandsRail.current?.scrollBy({ left: 250, behavior: 'smooth' })}>›</button>}
                    <div className="shop-rail" ref={brandsRail}>
                        {data.brands.map((brand) => <button key={brand.BrandID} className="shop-brand-tile" aria-pressed={query.brands.includes(Number(brand.BrandID))}
                            onClick={() => choose('brands', Number(brand.BrandID))}>
                            {brand.LogoUrl && <img src={brand.LogoUrl} alt="" loading="lazy" onError={(event) => { event.currentTarget.hidden = true; }} />}
                            <strong>{brand.Name}</strong>
                        </button>)}
                    </div>
                    {brandOverflow && <button aria-label="برند بعدی" className="shop-rail-arrow" onClick={() => brandsRail.current?.scrollBy({ left: -250, behavior: 'smooth' })}>‹</button>}
                </div>
            </section>}
            {data.categories.length > 0 && <section id="shop-categories" className="shop-home-section"><h2>دسته‌بندی محصولات</h2>
                <div className="shop-rail shop-category-rail" ref={categoriesRail}>
                    {data.categories.filter((item) => item.ParentCategoryID == null).map((item) => {
                        const image = homeProducts.find((product) => product.CategoryName === item.DisplayName && product.ImageID);
                        const children = data.categories.filter((entry) => Number(entry.ParentCategoryID) === Number(item.ProductCategoryID));
                        return <div className="shop-category-tile" key={item.ProductCategoryID}>
                            <button type="button" className="shop-category-link" onClick={() => choose('categories', Number(item.ProductCategoryID))}>
                                <span className="shop-category-media">{image ? <ProductPhoto product={image} /> : categoryIcon(item.DisplayName)}</span>
                                <strong>{item.DisplayName}</strong>
                            </button>
                            {children.length > 0 && <div className="shop-category-children">
                                {children.map((child) => <button type="button" key={child.ProductCategoryID} onClick={() => choose('categories', Number(child.ProductCategoryID))}>{child.DisplayName}</button>)}
                            </div>}
                        </div>;
                    })}
                </div>
            </section>}
            {featured.length > 0 && <section className="shop-home-section shop-product-section">
                <header><h2><StarOutlined /> محصولات منتخب</h2>
                    <Button type="link" onClick={() => { setPending(true); setQuery(defaults); setFeaturedOnly(true); setListing(true); window.scrollTo({ top: 0, behavior: 'auto' }); }}>مشاهده همه محصولات منتخب</Button>
                </header>
                <div className="shop-rail shop-product-rail">{featured.map(card)}</div>
            </section>}
            {recent.length > 0 && <section className="shop-home-section shop-product-section">
                <header><h2>جدیدترین محصولات ویترین</h2></header>
                <div className="shop-rail shop-product-rail">{recent.map(card)}</div>
            </section>}
            <div className="shop-all-products"><Button type="primary" size="large" onClick={showCatalog}>مشاهده همه محصولات</Button></div>
        </div>}
        {(listing || error || (pending && !homeProducts.length)) && <div className={'shop-shell shop-catalog' + (listing ? ' shop-listing' : ' shop-home-catalog')}>
            <div className="shop-catalog-toolbar">
                <div className="shop-toolbar"><h2>{featuredOnly ? 'محصولات منتخب' : 'همه محصولات'} {!pending && !error && <small>{digits.format(data.total)} کالا</small>}</h2>
                    <div>
                        {!listing && <Button type="link" onClick={showCatalog}>مشاهده همه محصولات</Button>}
                        {listing && <Button type="text" onClick={() => { setQuery(defaults); setListing(false); setFeaturedOnly(false); }}>بازگشت به خانه</Button>}
                        <Button className="shop-filter-button" icon={<FilterOutlined />} onClick={() => setDrawer(true)}>
                            فیلتر{filterCount ? ' (' + digits.format(filterCount) + ')' : ''}
                        </Button>
                        <Select aria-label="مرتب‌سازی" value={query.direction} onChange={(direction) => change({ direction })}
                            options={[{ value: 'asc', label: 'نام، صعودی' }, { value: 'desc', label: 'نام، نزولی' }]} />
                    </div>
                </div>
                {listing && filterCount > 0 && <div className="shop-filter-chips">
                    {query.brands.map((id) => <Button key={'brand-' + id} size="small" onClick={() => choose('brands', id)}>{brandOptions.find((item) => item.value === id)?.label ?? id} ×</Button>)}
                    {query.categories.map((id) => <Button key={'category-' + id} size="small" onClick={() => choose('categories', id)}>{categoryTree.find((item) => item.value === id)?.title ?? id} ×</Button>)}
                </div>}
            </div>
            <aside className="shop-filters"><h2><FilterOutlined /> فیلتر کالاها</h2>{filters()}</aside>
            <section ref={results} className="shop-results" aria-busy={pending}>
                {error ? <Alert showIcon type="error" message="دریافت فهرست کالاها انجام نشد."
                    action={<Button onClick={() => { setPending(true); setRetry((n) => n + 1); }}>تلاش دوباره</Button>} />
                    : pending && !data.items.length ? <div className="shop-grid">
                        {Array.from({ length: 4 }, (_, index) => <div key={index} className="shop-card"><Skeleton active /></div>)}
                    </div> : shownItems.length ? <div className={'shop-grid' + (pending ? ' shop-updating' : '')}>{shownItems.map(card)}</div>
                        : <Empty description="کالایی با این مشخصات پیدا نشد." />}
                {data.total > 24 && !error && <Pagination className="shop-pagination" current={query.page} pageSize={24} total={data.total}
                    showSizeChanger={false} onChange={(page) => { change({ page }); window.scrollTo({ top: 0, behavior: 'auto' }); }} />}
            </section>
        </div>}
        <Drawer placement="bottom" height="min(76vh, 520px)" title="دسته‌بندی و فیلترها" open={drawer} onClose={() => setDrawer(false)}
            footer={<Button block type="primary" onClick={() => setDrawer(false)}>نمایش کالاها</Button>}>
            {filters()}
        </Drawer>
    </ShopLayout>;
}
