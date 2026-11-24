import { Head, Link } from '@inertiajs/react';
import { useState } from 'react';
import ShopLayout, { AddToCart, ProductPhoto, type Product as ShopProduct } from './ShopLayout';

export default function Product({ product }: { product: ShopProduct }) {
    const [image, setImage] = useState<number>();
    const current = image ?? product.ImageID;
    return <ShopLayout>
        <Head title={product.Name} />
        <div className="shop-shell shop-detail">
            <Link href="/shop" className="shop-back">بازگشت به فروشگاه</Link>
            <div className="shop-detail-grid">
                <section className="shop-gallery" aria-label="تصاویر کالا">
                    <div className="shop-detail-image"><ProductPhoto product={product} file={current} eager /></div>
                    <div className="shop-thumbnails">
                        {product.images?.map((file, index) => <button type="button" key={file} aria-pressed={Number(current) === Number(file)}
                            aria-label={'تصویر ' + (index + 1)} onClick={() => setImage(file)}>
                            <ProductPhoto product={product} file={file} />
                        </button>)}
                    </div>
                </section>
                <section className="shop-product-info">
                    <h1>{product.Name}</h1>
                    <p className="shop-muted">کد کالا <bdi>{product.ProductCode}</bdi></p>
                    {product.Barcode && <p className="shop-muted">بارکد <bdi>{product.Barcode}</bdi></p>}
                    {product.Description && <p className="shop-description">{product.Description}</p>}
                    <AddToCart product={product} />
                </section>
            </div>
        </div>
    </ShopLayout>;
}
