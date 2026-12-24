import { CloseOutlined, LeftOutlined, RightOutlined, SearchOutlined } from '@ant-design/icons';
import { useEffect, useRef, useState, type ReactNode } from 'react';

export type Brand = { BrandID: number; Name: string; LogoUrl?: string };
export type Category = { ProductCategoryID: number; ParentCategoryID?: number | null; DisplayName: string; BrandIDs?: number[] };
export type Filters = { brands: number[]; categories: number[] };
export const emptyFilters: Filters = { brands: [], categories: [] };
export const appName = 'اکو سیستم اقیانوس آبی';
export const shortName = 'اکو سیستم اقیانوس آبی';
const digits = new Intl.NumberFormat('fa-IR');

function filterText(value: string) {
    return value.normalize('NFKC').toLowerCase().replace(/ي/g, 'ی').replace(/ك/g, 'ک').replace(/[\s\u200c\u200d]+/g, '');
}

function FilterSearch({ label, value, onChange }: { label: string; value: string; onChange: (value: string) => void }) {
    const input = useRef<HTMLInputElement>(null);
    return <div className="v-filter-search">
        <SearchOutlined aria-hidden="true" />
        <input ref={input} type="search" aria-label={label} placeholder={label} autoComplete="off"
            value={value} onChange={event => onChange(event.target.value)} />
        {value && <button className="v-icon" type="button" aria-label={'پاک کردن ' + label} onClick={() => {
            onChange('');
            input.current?.focus();
        }}><CloseOutlined aria-hidden="true" /></button>}
    </div>;
}

export function Sheet({ title, children, onClose, footer }: {
    title: string; children: ReactNode; onClose: () => void; footer?: ReactNode;
}) {
    const dialog = useRef<HTMLDialogElement>(null);
    useEffect(() => {
        const element = dialog.current!;
        element.showModal();
        return () => element.close();
    }, []);
    return <dialog ref={dialog} className="v-sheet" aria-label={title} onCancel={event => {
        event.preventDefault();
        onClose();
    }} onClick={event => { if (event.target === event.currentTarget) onClose(); }}>
        <section>
            <header><h2>{title}</h2><button type="button" className="v-icon" aria-label="بستن" onClick={onClose}>×</button></header>
            <div className="v-sheet-body">{children}</div>
            {footer && <footer>{footer}</footer>}
        </section>
    </dialog>;
}

export function CatalogFilters({ value, brands, categories, total, onApply, onClose, flatCategories = false }: {
    value: Filters; brands: Brand[]; categories: Category[]; total?: number; flatCategories?: boolean;
    onApply: (value: Filters) => void; onClose: () => void;
}) {
    const [draft, setDraft] = useState(value);
    const [brandSearch, setBrandSearch] = useState('');
    const [categorySearch, setCategorySearch] = useState('');
    const brandTerm = filterText(brandSearch);
    const categoryTerm = filterText(categorySearch);
    const visibleBrands = brandTerm ? brands.filter(brand => filterText(brand.Name).includes(brandTerm)) : brands;
    const categoriesForBrands = (selected: number[]) => flatCategories && selected.length
        ? categories.filter(row => row.BrandIDs?.some(id => selected.includes(id))) : categories;
    const availableCategories = categoriesForBrands(draft.brands);
    const byId = new Map(availableCategories.map(row => [row.ProductCategoryID, row]));
    const visibleCategories = new Set<number>();
    if (categoryTerm) {
        for (const row of availableCategories) {
            if (!filterText(row.DisplayName).includes(categoryTerm)) continue;
            // Keep the full path to a matching subgroup, even when its parents do not match.
            let ancestor: Category | undefined = row;
            while (ancestor && !visibleCategories.has(ancestor.ProductCategoryID)) {
                visibleCategories.add(ancestor.ProductCategoryID);
                ancestor = ancestor.ParentCategoryID == null ? undefined : byId.get(ancestor.ParentCategoryID);
            }
        }
    }
    const byParent = new Map<number | null, Category[]>();
    for (const row of availableCategories) {
        if (categoryTerm && !visibleCategories.has(row.ProductCategoryID)) continue;
        const parent = !flatCategories && row.ParentCategoryID && byId.has(row.ParentCategoryID) ? row.ParentCategoryID : null;
        const siblings = byParent.get(parent);
        if (siblings) siblings.push(row);
        else byParent.set(parent, [row]);
    }
    function toggle(key: keyof Filters, id: number) {
        setDraft(previous => {
            const selected = previous[key].includes(id) ? previous[key].filter(value => value !== id) : [...previous[key], id];
            if (key !== 'brands' || !flatCategories) return { ...previous, [key]: selected };
            const allowed = new Set(categoriesForBrands(selected).map(row => row.ProductCategoryID));
            return { brands: selected, categories: previous.categories.filter(value => allowed.has(value)) };
        });
    }
    function tree(parent: number | null, ancestors: number[] = []): ReactNode {
        const children = (byParent.get(parent) ?? []).filter(row => !ancestors.includes(row.ProductCategoryID));
        if (!children.length) return null;
        return <ul className="v-filter-tree">{children.map(row => {
            const id = row.ProductCategoryID;
            const checkbox = <label><input type="checkbox" checked={draft.categories.includes(id)}
                disabled={draft.categories.length >= 100 && !draft.categories.includes(id)}
                onChange={() => toggle('categories', id)} />{row.DisplayName}</label>;
            const subtree = byParent.has(id) && tree(id, [...ancestors, id]);
            return <li key={id}>{checkbox}{subtree && (categoryTerm ? subtree
                : <details open className="v-filter-branch"><summary aria-label={'زیرگروه‌های ' + row.DisplayName}>زیرگروه‌ها</summary>
                    {subtree}</details>)}</li>;
        })}</ul>;
    }
    return <Sheet title="فیلتر کالاها" onClose={onClose} footer={<>
        <button type="button" className="v-outline" onClick={() => onApply(emptyFilters)}>پاک کردن فیلترها</button>
        <button type="button" className="v-primary" onClick={() => onApply(draft)}>اعمال فیلترها</button>
    </>}>
        {total !== undefined && <p className="v-filter-count">نتایج فعلی {digits.format(total)} کالا</p>}
        <details open className="v-filter-group"><summary>برندها</summary>
            <FilterSearch label="جست‌وجوی برند" value={brandSearch} onChange={setBrandSearch} />
            {flatCategories && <button type="button" className="v-outline v-filter-all" aria-pressed={!draft.brands.length}
                onClick={() => setDraft(previous => ({ ...previous, brands: [] }))}>همه برندها</button>}
            {visibleBrands.map(brand => <label key={brand.BrandID}>
                <input type="checkbox" checked={draft.brands.includes(brand.BrandID)}
                    disabled={draft.brands.length >= 100 && !draft.brands.includes(brand.BrandID)}
                    onChange={() => toggle('brands', brand.BrandID)} />
                {brand.LogoUrl && <img src={brand.LogoUrl} alt="" loading="lazy" />}{brand.Name}
            </label>)}
            {!visibleBrands.length && <p className="v-filter-no-results" role="status">{brandTerm ? 'برندی مطابق جست‌وجو پیدا نشد.' : 'برندی در دسترس نیست.'}</p>}
        </details>
        <details open className="v-filter-group"><summary>دسته‌بندی‌ها</summary>
            <FilterSearch label={flatCategories ? 'جست‌وجوی دسته‌بندی' : 'جست‌وجوی دسته‌بندی و زیرگروه'} value={categorySearch} onChange={setCategorySearch} />
            {flatCategories && <button type="button" className="v-outline v-filter-all" aria-pressed={!draft.categories.length}
                onClick={() => setDraft(previous => ({ ...previous, categories: [] }))}>همه دسته‌بندی‌ها</button>}
            {tree(null) ?? <p className="v-filter-no-results" role="status">{categoryTerm ? 'دسته‌بندی مطابق جست‌وجو پیدا نشد.' : 'دسته‌بندی در دسترس نیست.'}</p>}
        </details>
    </Sheet>;
}

export function BannerCarousel({ banners, onCatalog }: {
    banners: { id: string; url: string; destination: string | null }[]; onCatalog: () => void;
}) {
    const [index, setIndex] = useState(0);
    const [hovering, setHovering] = useState(false);
    const [focused, setFocused] = useState(false);
    const [interacting, setInteracting] = useState(false);
    const [visible, setVisible] = useState(!document.hidden);
    const gesture = useRef<{ id: number; x: number; y: number } | null>(null);
    const swiped = useRef(false);
    const count = banners.length;
    useEffect(() => {
        const visibility = () => setVisible(!document.hidden);
        document.addEventListener('visibilitychange', visibility);
        return () => document.removeEventListener('visibilitychange', visibility);
    }, []);
    useEffect(() => {
        if (count < 2 || hovering || focused || interacting || !visible
            || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
        const timer = window.setTimeout(() => setIndex(value => (value + 1) % count), 3000);
        return () => window.clearTimeout(timer);
    }, [count, index, hovering, focused, interacting, visible]);
    return <section className="v-promo" aria-label="بنرهای فروش"
        onPointerEnter={event => { if (event.pointerType === 'mouse') setHovering(true); }}
        onPointerLeave={() => setHovering(false)}
        onFocusCapture={event => setFocused(event.target.matches(':focus-visible'))}
        onBlurCapture={event => { if (!event.currentTarget.contains(event.relatedTarget)) setFocused(false); }}>
        <div className="v-banner-viewport" onPointerDown={event => {
            if (count < 2 || !event.isPrimary || event.button !== 0) return;
            swiped.current = false;
            gesture.current = { id: event.pointerId, x: event.clientX, y: event.clientY };
            setInteracting(true);
        }} onPointerMove={event => {
            if (gesture.current?.id === event.pointerId && Math.abs(event.clientX - gesture.current.x) > 30) {
                event.currentTarget.setPointerCapture(event.pointerId);
            }
        }} onPointerUp={event => {
            const start = gesture.current;
            gesture.current = null;
            setInteracting(false);
            if (!start || start.id !== event.pointerId) return;
            const delta = event.clientX - start.x;
            if (Math.abs(delta) < 38 || Math.abs(delta) <= Math.abs(event.clientY - start.y)) return;
            swiped.current = true;
            setIndex(value => (value + (delta > 0 ? 1 : -1) + count) % count);
        }} onPointerLeave={event => {
            if (!event.currentTarget.hasPointerCapture(event.pointerId)) { gesture.current = null; setInteracting(false); }
        }} onPointerCancel={() => { gesture.current = null; setInteracting(false); }}
            onLostPointerCapture={event => {
                if (event.target === event.currentTarget) { gesture.current = null; setInteracting(false); }
            }}
            onClickCapture={event => {
                if (!swiped.current) return;
                event.preventDefault(); event.stopPropagation(); swiped.current = false;
            }}>
            <div className="v-banner-track" style={{ transform: `translateX(${index * 100}%)` }}>
                {banners.map(({ id, url, destination }, position) => <a key={id} href={destination || '#products'}
                    tabIndex={index === position ? 0 : -1} aria-hidden={position !== index} onClick={event => {
                        if (!destination || destination === '/shop' || destination === '/shop?view=products') {
                            event.preventDefault();
                            onCatalog();
                        }
                    }}><img src={url} alt={'بنر فروش ' + digits.format(position + 1)} draggable={false}
                        loading={position === 0 ? 'eager' : 'lazy'} /></a>)}
            </div>
        </div>
        {count > 1 && <div className="v-dots">{banners.map((banner, position) => <button key={banner.id} type="button"
            aria-label={'بنر ' + digits.format(position + 1)} aria-pressed={index === position} onClick={() => setIndex(position)} />)}</div>}
    </section>;
}

export function BrandRail({ brands, onSelect, onAll }: { brands: Brand[]; onSelect: (id: number) => void; onAll: () => void }) {
    const rail = useRef<HTMLDivElement>(null);
    const [overflow, setOverflow] = useState(false);
    useEffect(() => {
        const element = rail.current;
        if (!element) return;
        const measure = () => setOverflow(element.scrollWidth > element.clientWidth + 2);
        const observer = new ResizeObserver(measure);
        observer.observe(element);
        measure();
        return () => observer.disconnect();
    }, [brands]);
    if (!brands.length) return null;
    const move = (direction: 1 | -1) => {
        const element = rail.current;
        const card = element?.firstElementChild;
        if (element && card) element.scrollBy({ left: direction * (card.getBoundingClientRect().width + 8), behavior: 'smooth' });
    };
    return <section>
        <div className="v-heading"><h2>برندها</h2><div className="v-rail-controls">
            {overflow && <><button type="button" aria-label="برند قبلی" onClick={() => move(1)}><RightOutlined /></button>
                <button type="button" aria-label="برند بعدی" onClick={() => move(-1)}><LeftOutlined /></button></>}
            <button type="button" onClick={onAll}>مشاهده همه</button>
        </div></div>
        <div className="v-brand-grid v-brand-rail" ref={rail}>{brands.map(brand =>
            <button type="button" key={brand.BrandID} onClick={() => onSelect(brand.BrandID)}>
                {brand.LogoUrl ? <img src={brand.LogoUrl} alt="" loading="lazy" /> : <span aria-hidden="true">{brand.Name.slice(0, 1)}</span>}
                {brand.Name}
            </button>)}</div>
    </section>;
}

function BrandCard({ brand, onSelect }: { brand: Brand; onSelect: (id: number) => void }) {
    const [imageFailed, setImageFailed] = useState(false);
    return <button type="button" className="v-brand-card" onClick={() => onSelect(brand.BrandID)}>
        <span className="v-brand-card-image" aria-hidden="true">
            {brand.LogoUrl && !imageFailed
                ? <img src={brand.LogoUrl} alt="" loading="lazy" decoding="async" onError={() => setImageFailed(true)} />
                : <span>{brand.Name.trim().slice(0, 1)}</span>}
        </span>
        <strong>{brand.Name}</strong>
    </button>;
}

export function BrandDirectory({ brands, onSelect }: { brands: Brand[]; onSelect: (id: number) => void }) {
    const [search, setSearch] = useState('');
    const term = filterText(search);
    const visible = brands.filter(brand => filterText(brand.Name).includes(term));

    return <section className="v-brand-directory">
        <FilterSearch label="جست‌وجوی برند" value={search} onChange={setSearch} />
        {visible.length > 0 ? <div className="v-brand-cards">{visible.map(brand =>
            <BrandCard key={brand.BrandID} brand={brand} onSelect={onSelect} />)}</div>
            : <p className="v-empty" role="status">{term ? 'برندی مطابق جست‌وجو پیدا نشد.' : 'برند قابل مشاهده‌ای وجود ندارد.'}</p>}
    </section>;
}
