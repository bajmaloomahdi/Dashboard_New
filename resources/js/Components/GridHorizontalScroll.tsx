import { theme } from 'antd';
import { useLayoutEffect, useRef, type CSSProperties, type ReactNode } from 'react';
import './grid-horizontal-scroll.css';

const nativeOverflowClass = 'raga-grid-native-overflow';

export default function GridHorizontalScroll({ children, viewportSelector }: {
    children: ReactNode;
    viewportSelector: string;
}) {
    const rootRef = useRef<HTMLDivElement>(null);
    const topRef = useRef<HTMLDivElement>(null);
    const trackRef = useRef<HTMLDivElement>(null);
    const { token } = theme.useToken();

    useLayoutEffect(() => {
        const root = rootRef.current;
        const top = topRef.current;
        const track = trackRef.current;
        if (!root || !top || !track) return;

        let viewport: HTMLElement | null = null;
        let content: Element | null = null;
        let frame = 0;

        // Both elements use native scrollLeft in the same direction, including RTL's negative offsets.
        const copyPosition = (from: HTMLElement, to: HTMLElement) => {
            if (Math.abs(to.scrollLeft - from.scrollLeft) > 0.5) to.scrollLeft = from.scrollLeft;
        };
        const scrollGrid = () => {
            if (viewport && !top.hidden) copyPosition(top, viewport);
        };
        const scrollTopBar = () => {
            if (viewport && !top.hidden) copyPosition(viewport, top);
        };
        const measure = () => {
            const nextViewport = Array.from(root.querySelectorAll<HTMLElement>(viewportSelector))
                .find((element) => element.closest('[data-grid-scroll-root]') === root) ?? null;
            if (nextViewport !== viewport) {
                if (viewport) {
                    viewport.removeEventListener('scroll', scrollTopBar);
                    viewport.classList.remove(nativeOverflowClass);
                    sizes.unobserve(viewport);
                }
                viewport = nextViewport;
                if (viewport) {
                    viewport.addEventListener('scroll', scrollTopBar, { passive: true });
                    sizes.observe(viewport);
                }
            }

            const nextContent = viewport?.firstElementChild ?? null;
            if (nextContent !== content) {
                if (content) sizes.unobserve(content);
                content = nextContent;
                if (content) sizes.observe(content);
            }

            if (!viewport || !viewport.clientWidth || viewport.scrollWidth <= viewport.clientWidth) {
                top.hidden = true;
                viewport?.classList.remove(nativeOverflowClass);
                return;
            }

            const viewportStyle = getComputedStyle(viewport);
            if (viewportStyle.overflowX === 'visible') viewport.classList.add(nativeOverflowClass);
            const left = viewport.getBoundingClientRect().left - root.getBoundingClientRect().left + viewport.clientLeft;
            top.style.direction = viewportStyle.direction;
            top.style.marginLeft = `${left}px`;
            top.style.width = `${viewport.clientWidth}px`;
            track.style.width = `${viewport.scrollWidth}px`;
            top.hidden = false;
            scrollTopBar();
        };
        const scheduleMeasure = () => {
            if (frame) return;
            frame = requestAnimationFrame(() => {
                frame = 0;
                measure();
            });
        };

        const sizes = new ResizeObserver(scheduleMeasure);
        sizes.observe(root);
        const structure = new MutationObserver(scheduleMeasure);
        structure.observe(root, { childList: true, subtree: true });
        top.addEventListener('scroll', scrollGrid, { passive: true });
        measure();

        return () => {
            cancelAnimationFrame(frame);
            sizes.disconnect();
            structure.disconnect();
            top.removeEventListener('scroll', scrollGrid);
            viewport?.removeEventListener('scroll', scrollTopBar);
            viewport?.classList.remove(nativeOverflowClass);
        };
    }, [viewportSelector]);

    return (
        <div data-grid-scroll-root className="raga-grid-scroll-root" ref={rootRef}>
            <div
                ref={topRef}
                className="raga-grid-top-scroll"
                style={{
                    '--grid-scroll-thumb': token.colorTextTertiary,
                    '--grid-scroll-track': token.colorFillTertiary,
                } as CSSProperties}
                role="region"
                aria-label="پیمایش افقی جدول"
                tabIndex={0}
                hidden
            >
                <div ref={trackRef} className="raga-grid-top-scroll-track" aria-hidden="true" />
            </div>
            {children}
        </div>
    );
}
