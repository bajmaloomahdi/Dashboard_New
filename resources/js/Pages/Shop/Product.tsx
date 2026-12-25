import { Head, Link } from '@inertiajs/react';
import { Image, Tag } from 'antd';
import { useState } from 'react';
import { giftPurchaseQuantityLabel } from '../../Utils/giftTierQuantity';
import ShopLayout, { AddToCart, digits, ProductPhoto, type Product as ShopProduct } from './ShopLayout';

type Offer = { RuleID: number; PaymentMethod?: 'CASH' | 'NON_CASH'; RestrictedCustomer: boolean };
type Gift = Offer & {
    Scope: 'SINGLE' | 'BASKET' | 'GROUP'; Method: 'TIERED' | 'MULTIPLE';
    PurchaseUnit: string; GiftUnit: string; GiftProduct: string;
    Tiers: { MinQuantity: number; GiftQuantity: number; MaxQuantity?: number | null }[];
};
type Discount = Offer & {
    AppliesTo: 'LINE' | 'ORDER'; Method: 'FIXED' | 'PER_UNIT' | 'TIERED' | 'MULTIPLE';
    Kind: 'RIAL' | 'PERCENT'; Basis: 'AMOUNT' | 'QUANTITY';
    MinQuantity?: string; MinAmount?: string;
    Tiers: { Threshold: string; DiscountValue: string }[];
};
const number = (value: string | number) => {
    const [whole, fraction] = String(value).split('.');
    const decimal = fraction?.replace(/0+$/, '');
    return digits.format(BigInt(whole)) + (decimal ? '٫' + decimal.replace(/[0-9]/g, (digit) => '۰۱۲۳۴۵۶۷۸۹'[Number(digit)]) : '');
};
const terms = (offer: Offer) => <>
    {offer.PaymentMethod && <Tag>{offer.PaymentMethod === 'CASH' ? 'پرداخت نقدی' : 'پرداخت غیرنقدی'}</Tag>}
    {offer.RestrictedCustomer && <Tag>ویژه مشتریان مشمول</Tag>}
</>;

export default function Product({ product, gifts = [], discounts = [] }: { product: ShopProduct; gifts?: Gift[]; discounts?: Discount[] }) {
    const [image, setImage] = useState<number>();
    const [previewOpen, setPreviewOpen] = useState(false);
    const current = image ?? product.ImageID;
    const photos = product.images?.length ? product.images : product.ImageID ? [product.ImageID] : [];
    const currentIndex = Math.max(0, photos.findIndex((file) => Number(file) === Number(current)));
    const previewItems = photos.map((file) => ({
        src: '/shop/products/' + product.ProductID + '/images/' + file,
        alt: product.Name,
    }));
    return <ShopLayout>
        <Head title={product.Name} />
        <div className="shop-shell shop-detail">
            <Link href="/shop" className="shop-back">بازگشت به فروشگاه</Link>
            <div className="shop-detail-grid">
                <section className="shop-gallery" aria-label="تصاویر کالا">
                    {photos.length > 0 ? <>
                        <button type="button" className="shop-detail-image shop-detail-preview"
                            aria-label="بزرگ‌نمایی و مشاهده گالری تصاویر کالا" onClick={() => setPreviewOpen(true)}>
                            <ProductPhoto product={product} file={current} eager />
                        </button>
                        <Image.PreviewGroup items={previewItems} preview={{
                            open: previewOpen,
                            current: currentIndex,
                            onOpenChange: setPreviewOpen,
                            onChange: (index) => setImage(photos[index]),
                        }} />
                    </> : <div className="shop-detail-image"><ProductPhoto product={product} eager /></div>}
                    <div className="shop-thumbnails">
                        {photos.map((file, index) => <button type="button" key={file} aria-pressed={Number(current) === Number(file)}
                            aria-label={'تصویر ' + (index + 1)} onClick={() => setImage(file)}>
                            <ProductPhoto product={product} file={file} />
                        </button>)}
                    </div>
                </section>
                <section className="shop-product-info">
                    <h1>{product.Name}</h1>
                    {product.BaseSaleAmount != null && <p className="shop-detail-price">
                        <strong><bdi>{number(product.BaseSaleAmount)}</bdi> ریال</strong>
                        <span className="shop-muted">قیمت پایه هر عدد</span>
                    </p>}
                    <p className="shop-muted">کد کالا <bdi>{product.ProductCode}</bdi></p>
                    {product.Barcode && <p className="shop-muted">بارکد <bdi>{product.Barcode}</bdi></p>}
                    {product.Description && <p className="shop-description">{product.Description}</p>}
                    <AddToCart product={product} />
                    {(gifts.length > 0 || discounts.length > 0) && <section className="shop-detail-offers" aria-labelledby="shop-detail-offers-title">
                        <h2 id="shop-detail-offers-title">جوایز و تخفیف‌های فعال امروز</h2>
                        <p className="shop-muted">اعمال پیشنهادها به شرایط خرید و محاسبه سفارش بستگی دارد.</p>
                        {gifts.map((gift) => <article className="shop-detail-offer" key={'gift-' + gift.RuleID}>
                            <strong>{gift.Scope === 'BASKET' ? 'جایزه خرید سبد' : 'جایزه خرید'}</strong>
                            <div>{terms(gift)}</div>
                            <ul>{gift.Tiers.map((tier) => <li key={tier.MinQuantity}>
                                {giftPurchaseQuantityLabel(tier.MinQuantity, tier.MaxQuantity, gift.Method)} {gift.PurchaseUnit}، {number(tier.GiftQuantity)} {gift.GiftUnit} {gift.GiftProduct} جایزه
                            </li>)}</ul>
                        </article>)}
                        {discounts.map((discount) => <article className="shop-detail-offer" key={'discount-' + discount.RuleID}>
                            <strong>{discount.AppliesTo === 'ORDER' ? 'تخفیف کل سفارش' : 'تخفیف خرید کالا'}</strong>
                            <div>{terms(discount)}</div>
                            {(discount.MinQuantity || discount.MinAmount) && <p className="shop-muted">
                                {discount.MinQuantity && <>حداقل تعداد {number(discount.MinQuantity)} عدد </>}
                                {discount.MinAmount && <>حداقل مبلغ {number(discount.MinAmount)} ریال</>}
                            </p>}
                            <ul>{discount.Tiers.map((tier) => <li key={tier.Threshold}>
                                {tier.Threshold !== '0' && (discount.Method === 'MULTIPLE' ? 'به‌ازای هر ' : 'از ') }
                                {tier.Threshold !== '0' && <>{number(tier.Threshold)} {discount.Basis === 'AMOUNT' ? 'ریال' : 'عدد'}، </>}
                                {number(tier.DiscountValue)} {discount.Kind === 'PERCENT' ? 'درصد' : 'ریال'} تخفیف{discount.Method === 'PER_UNIT' ? ' به‌ازای هر عدد' : ''}
                            </li>)}</ul>
                        </article>)}
                    </section>}
                </section>
            </div>
        </div>
    </ShopLayout>;
}
