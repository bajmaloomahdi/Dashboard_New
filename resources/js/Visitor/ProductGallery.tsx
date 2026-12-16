import { CloseOutlined, LeftOutlined, MinusOutlined, PlusOutlined, RightOutlined } from '@ant-design/icons';
import { useEffect, useRef, useState } from 'react';

const digits = new Intl.NumberFormat('fa-IR');

export function ProductGallery({ images, loading, error, retry, name, source, onClose }: {
    images: number[]; loading: boolean; error?: string; retry: () => void;
    name: string; source: (file: number) => string; onClose: () => void;
}) {
    const dialog = useRef<HTMLDialogElement>(null);
    const stage = useRef<HTMLDivElement>(null);
    const start = useRef<{ x: number; y: number } | null>(null);
    const [index, setIndex] = useState(0);
    const [zoom, setZoom] = useState(1);
    const current = Math.min(index, Math.max(images.length - 1, 0));
    useEffect(() => {
        const element = dialog.current!;
        const previous = document.body.style.overflow;
        const x = window.scrollX;
        const y = window.scrollY;
        document.body.style.overflow = 'hidden';
        element.showModal();
        return () => {
            element.close();
            document.body.style.overflow = previous;
            window.scrollTo({ left: x, top: y, behavior: 'instant' });
        };
    }, []);

    function move(step: number) {
        setIndex(Math.max(0, Math.min(images.length - 1, current + step)));
        setZoom(1);
        stage.current?.scrollTo(0, 0);
    }

    return <dialog className="v-gallery" ref={dialog} aria-label={'گالری تصاویر ' + name} onCancel={event => {
        event.preventDefault();
        onClose();
    }} onKeyDown={event => {
        if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
            event.preventDefault();
            move(event.key === 'ArrowLeft' ? 1 : -1);
        }
    }}>
        <div className="v-gallery-layout">
            <header><h2>{name}</h2><button type="button" className="v-icon" aria-label="بستن گالری" onClick={onClose}><CloseOutlined /></button></header>
            <div className="v-gallery-stage" ref={stage} data-zoomed={zoom > 1}
                onTouchStart={event => {
                    if (zoom === 1 && event.touches.length === 1) {
                        start.current = { x: event.touches[0].clientX, y: event.touches[0].clientY };
                    } else start.current = null;
                }}
                onTouchCancel={() => { start.current = null; }}
                onTouchEnd={event => {
                    const origin = start.current;
                    start.current = null;
                    const touch = event.changedTouches[0];
                    if (!origin || !touch) return;
                    const dx = touch.clientX - origin.x;
                    if (Math.abs(dx) >= 42 && Math.abs(dx) > Math.abs(touch.clientY - origin.y)) move(dx > 0 ? 1 : -1);
                }}>
                {images[current] != null && <img src={source(images[current])} alt={name} draggable={false}
                    style={{ width: zoom * 100 + '%', height: zoom * 100 + '%' }} />}
                {!images.length && !loading && !error && <p>تصویری برای این کالا موجود نیست.</p>}
            </div>
            <footer>
                {loading && <p role="status">در حال دریافت تصاویر…</p>}
                {error && <p role="alert">{error} <button type="button" className="v-outline" onClick={retry}>تلاش دوباره</button></p>}
                {images.length > 0 && <div className="v-gallery-controls">
                    <button className="v-icon" type="button" aria-label="تصویر قبلی" disabled={current === 0} onClick={() => move(-1)}><RightOutlined /></button>
                    <button className="v-icon" type="button" aria-label="کوچک‌نمایی" disabled={zoom === 1}
                        onClick={() => setZoom(value => Math.max(1, value - .5))}><MinusOutlined /></button>
                    <span aria-live="polite">{digits.format(current + 1)} از {digits.format(images.length)}</span>
                    <button className="v-icon" type="button" aria-label="بزرگ‌نمایی" disabled={zoom === 3}
                        onClick={() => setZoom(value => Math.min(3, value + .5))}><PlusOutlined /></button>
                    <button className="v-icon" type="button" aria-label="تصویر بعدی" disabled={current === images.length - 1} onClick={() => move(1)}><LeftOutlined /></button>
                </div>}
            </footer>
        </div>
    </dialog>;
}
