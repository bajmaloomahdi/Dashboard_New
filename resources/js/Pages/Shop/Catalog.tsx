import { Head, Link, useRemember } from '@inertiajs/react';
import { AppstoreOutlined, ExperimentOutlined, FilterOutlined, GiftOutlined, SearchOutlined, SkinOutlined, StarOutlined, TagsOutlined } from '@ant-design/icons';
import { Alert, Button, Drawer, Empty, Input, Pagination, Select, Skeleton, TreeSelect } from 'antd';
import axios from 'axios';
import { useEffect, useRef, useState } from 'react';
import ShopLayout, { AddToCart, digits, ProductPhoto, type Product } from './ShopLayout';

type Category = { ProductCategoryID: number; ParentCategoryID: number | null; DisplayName: string };
type CatalogData = { items: Product[]; total: number; brands: { BrandID: number; Name: string; LogoUrl?: string | null }[]; categories: Category[] };
const empty: CatalogData = { items: [], total: 0, brands: [], categories: [] };
const defaults = { search: '', brands: [] as number[], categories: [] as number[], direction: 'asc', page: 1 };

export default function Catalog() {
    const [query, setQuery] = useRemember(defaults, 'Shop/Catalog');
    const [data, setData] = useState(empty);
    const [pending, setPending] = useState(true);
    const [error, setError] = useState(false);
    const [drawer, setDrawer] = useState(false);
    const [retry, setRetry] = useState(0);
    const [homeProducts, setHomeProducts] = useState<Product[]>([]);
    const [listing, setListing] = useRemember(false, 'Shop/Listing');
    const [brandOverflow, setBrandOverflow] = useState(false);
    const [featuredOnly, setFeaturedOnly] = useState(false);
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
        setFeaturedOnly(false);
        setQuery((old) => ({ ...old, page: 1, ...patch }));
    }

    useEffect(() => {
        const controller = new AbortController();
        const timer = setTimeout(() => {
            const params = new URLSearchParams({ page: String(query.page), direction: query.direction, search: query.search.trim() });
            query.brands.forEach((id) => params.append('brands[]', String(id)));
            query.categories.forEach((id) => params.append('categories[]', String(id)));
            axios.get<CatalogData>('/shop/catalog', { params, signal: controller.signal, headers: { Accept: 'application/json' } })
                .then(({ data: result }) => { if (!controller.signal.aborted) { setData(result); setError(false); if (!query.search && !query.brands.length && !query.categories.length && query.page === 1) setHomeProducts(result.items); } })
                .catch(() => { if (!controller.signal.aborted) setError(true); })
                .finally(() => { if (!controller.signal.aborted) setPending(false); });
        }, 220);
        return () => { clearTimeout(timer); controller.abort(); };
    }, [query, retry]);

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
        if (!homeProducts.length || listing) return;
        const controller = new AbortController();
        const params = new URLSearchParams();
        homeProducts.slice(0, 8).forEach((product) => params.append('products[]', String(product.ProductID)));
        axios.get<{ dates: Record<number, string> }>('/shop/catalog/creation-dates', { params, signal: controller.signal, headers: { Accept: 'application/json' } })
            .then(({ data }) => {
                if (controller.signal.aborted) return;
                const dates = data.dates;
                setRecent(homeProducts.slice(0, 8).filter((item) => dates[item.ProductID])
                    .sort((a, b) => dates[b.ProductID].localeCompare(dates[a.ProductID]) || b.ProductID - a.ProductID));
            }).catch(() => { if (!controller.signal.aborted) setRecent([]); });
        return () => controller.abort();
    }, [homeProducts, listing]);

    const banners = homeProducts.filter((item) => item.ImageID).slice(0, 4);
    const banner = banners[slide % Math.max(1, banners.length)];
    useEffect(() => {
        if (paused || listing || banners.length < 2 || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
        const timer = setInterval(() => setSlide((index) => (index + 1) % banners.length), 6200);
        return () => clearInterval(timer);
    }, [paused, listing, banners.length]);
    const moveSlide = (delta: number) => { if (banners.length) setSlide((index) => (index + delta + banners.length) % banners.length); };
    const showCatalog = () => { setFeaturedOnly(false); setListing(true); window.scrollTo({ top: 0, behavior: 'auto' }); };
    const choose = (key: 'brands' | 'categories', id: number) => {
        const current = query[key];
        change({ [key]: current.includes(id) ? current.filter((value) => value !== id) : [...current, id] });
        window.scrollTo({ top: 0, behavior: 'auto' });
    };
    const filterCount = query.brands.length + query.categories.length;
    const brandOptions = data.brands.map((brand) => ({ value: Number(brand.BrandID), label: brand.Name }));
    const categoryTree = data.categories.map((item) => ({ id: Number(item.ProductCategoryID), pId: item.ParentCategoryID == null ? 0 : Number(item.ParentCategoryID),
        value: Number(item.ProductCategoryID), title: item.DisplayName }));
    const filters = () => <>
        <label className="shop-filter-field">دسته‌بندی
            <TreeSelect treeDataSimpleMode multiple showSearch treeNodeFilterProp="title" allowClear maxCount={100} maxTagCount="responsive"
                treeData={categoryTree} value={query.categories} onChange={(categories) => change({ categories })}
                placeholder="همه دسته‌ها" aria-label="فیلتر دسته‌بندی" />
        </label>
        <label className="shop-filter-field">برند
            <Select mode="multiple" showSearch optionFilterProp="label" allowClear maxCount={100} maxTagCount="responsive"
                value={query.brands} options={brandOptions} onChange={(brands) => change({ brands })}
                placeholder="همه برندها" aria-label="فیلتر برند" />
        </label>
        <Button block disabled={!filterCount && !query.search} onClick={() => change(defaults)}>پاک کردن فیلترها</Button>
    </>;
    const categoryIcon = (name: string) => {
        if (/پوست|آرایش/.test(name)) return <SkinOutlined />;
        if (/بو|عطر|رایحه/.test(name)) return <ExperimentOutlined />;
        if (/هدیه|پک/.test(name)) return <GiftOutlined />;
        return <TagsOutlined />;
    };
    const featured = homeProducts.slice(0, 8);
    const shownItems = featuredOnly ? featured : data.items;
    const card = (product: Product, index: number) => <article className="shop-card" key={product.ProductID}>
        <Link href={'/shop/products/' + product.ProductID} className="shop-card-image" aria-label={product.Name}>
            <ProductPhoto product={product} eager={index < 2 && listing} />
        </Link>
        <div className="shop-card-body">
            <span className="shop-card-brand">{product.BrandName || product.CategoryName}</span>
            <Link href={'/shop/products/' + product.ProductID} className="shop-card-name">{product.Name}</Link>
            <span className="shop-muted shop-code">کد کالا <bdi>{product.ProductCode}</bdi></span>
            <AddToCart product={product} />
        </div>
    </article>;
    const search = <Input size="large" allowClear prefix={<SearchOutlined />} aria-label="جست‌وجوی کالا"
        placeholder="جست‌وجوی کالا، برند یا کد کالا…" value={query.search} maxLength={150}
        onChange={(event) => change({ search: event.target.value })} />;
    return <ShopLayout search={search} onCategories={() => listing ? setDrawer(true) : document.getElementById('shop-categories')?.scrollIntoView({ behavior: 'smooth' })}>
        <Head title="فروشگاه" />
        {!listing && <div className="shop-shell shop-home">
            <section className="shop-showcase" aria-label="ویترین فروشگاه" aria-roledescription="اسلایدر"
                onMouseEnter={() => setPaused(true)} onMouseLeave={() => setPaused(false)}
                onFocusCapture={() => setPaused(true)} onBlurCapture={(event) => { if (!event.currentTarget.contains(event.relatedTarget)) setPaused(false); }}
                onTouchStart={(event) => { touchStart.current = event.touches[0].clientX; setPaused(true); }}
                onTouchEnd={(event) => {
                    const distance = event.changedTouches[0].clientX - (touchStart.current ?? event.changedTouches[0].clientX);
                    if (Math.abs(distance) > 40) moveSlide(distance > 0 ? 1 : -1);
                    touchStart.current = null; setPaused(false);
                }}>
                <div className="shop-showcase-copy">
                    <span>{banner?.BrandName || 'فروشگاه تخصصی راگا ۳۶۰'}</span>
                    <h1>{banner?.Name || 'کالاهای فروشگاه'}</h1>
                    <p>{banner?.CategoryName || 'عرضهٔ سازمانی و خرید عمده'}</p>
                    <Button type="primary" size="large" onClick={showCatalog}>مشاهده محصولات</Button>
                </div>
                {banner && <Link href={'/shop/products/' + banner.ProductID} className="shop-showcase-photo"><ProductPhoto product={banner} eager /></Link>}
                {banners.length > 1 && <>
                    <button className="shop-slider-arrow shop-slider-prev" aria-label="اسلاید قبلی" onClick={() => moveSlide(-1)}>‹</button>
                    <button className="shop-slider-arrow shop-slider-next" aria-label="اسلاید بعدی" onClick={() => moveSlide(1)}>›</button>
                    <div className="shop-slider-dots">{banners.map((item, index) => <button key={item.ProductID}
                        aria-label={'اسلاید ' + digits.format(index + 1)} aria-pressed={index === slide % banners.length} onClick={() => setSlide(index)} />)}</div>
                </>}
            </section>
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
                <header><h2><StarOutlined /> محصولات منتخب <small>پیش‌نمایش</small></h2>
                    <Button type="link" onClick={() => { setFeaturedOnly(true); setListing(true); window.scrollTo({ top: 0, behavior: 'auto' }); }}>مشاهده همه محصولات منتخب</Button>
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
            <aside className="shop-filters"><h2><FilterOutlined /> فیلتر کالاها</h2>{filters()}</aside>
            <section ref={results} className="shop-results" aria-busy={pending}>
                <div className="shop-toolbar"><h2>{featuredOnly ? 'پیش‌نمایش محصولات منتخب' : 'همه محصولات'} {!featuredOnly && !pending && !error && <small>{digits.format(data.total)} کالا</small>}</h2>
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
                {error ? <Alert showIcon type="error" message="دریافت فهرست کالاها انجام نشد."
                    action={<Button onClick={() => { setPending(true); setRetry((n) => n + 1); }}>تلاش دوباره</Button>} />
                    : pending && !data.items.length ? <div className="shop-grid">
                        {Array.from({ length: 4 }, (_, index) => <div key={index} className="shop-card"><Skeleton active /></div>)}
                    </div> : shownItems.length ? <div className={'shop-grid' + (pending ? ' shop-updating' : '')}>{shownItems.map(card)}</div>
                        : <Empty description="کالایی با این مشخصات پیدا نشد." />}
                {!featuredOnly && data.total > 24 && !error && <Pagination className="shop-pagination" current={query.page} pageSize={24} total={data.total}
                    showSizeChanger={false} onChange={(page) => { change({ page }); window.scrollTo({ top: 0, behavior: 'auto' }); }} />}
            </section>
        </div>}
        <Drawer placement="bottom" height="min(76vh, 520px)" title="دسته‌بندی و فیلترها" open={drawer} onClose={() => setDrawer(false)}
            footer={<Button block type="primary" onClick={() => setDrawer(false)}>نمایش کالاها</Button>}>
            {filters()}
        </Drawer>
    </ShopLayout>;
}
