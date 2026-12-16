import * as maplibregl from 'maplibre-gl';
import type { GeoJSONSource } from 'maplibre-gl';
import workerUrl from 'maplibre-gl/dist/maplibre-gl-worker.mjs?url';
import 'maplibre-gl/dist/maplibre-gl.css';
import { useEffect, useRef, useState } from 'react';
import type { Feature, FeatureCollection, MultiPolygon, Polygon } from 'geojson';

export type Region = Feature<Polygon | MultiPolygon, {
    name: string; parent: string; color: string;
    bounds: [number, number, number, number]; label: [number, number];
}> & { id: string };
export type RegionCollection = Omit<FeatureCollection<Region['geometry'], Region['properties']>, 'features'> & {
    features: Region[];
};
export type MapPin = { id: number; name: string; lng: number; lat: number; details?: string[] };
const iran: [number, number, number, number] = [44, 24.6, 63.5, 40.2];
const empty: RegionCollection = { type: 'FeatureCollection', features: [] };
const noIndicators: Record<string, string[]> = {};
declare const __MAP_WORKER_BUILD__: string;
// A new build also invalidates cached response headers when the worker bytes stay the same.
maplibregl.setWorkerUrl(workerUrl + '?module=1&v=' + __MAP_WORKER_BUILD__);
maplibregl.setWorkerCount(1);

function BoundaryFallback({ regions, focused, onSelect, dark, indicators, pins, onPin, onPick }: {
    regions: RegionCollection; focused?: Region; onSelect: (region: Region) => void; dark: boolean;
    indicators: Record<string, string[]>;
    pins: MapPin[]; onPin?: (id: number) => void; onPick?: (lng: number, lat: number) => void;
}) {
    const [west, south, east, north] = focused?.properties.bounds ?? iran;
    const scale = Math.cos((north + south) * Math.PI / 360);
    const width = (east - west) * scale;
    const height = north - south;
    const padding = Math.max(width, height) * 0.06;
    const path = (region: Region) => {
        const polygons = region.geometry.type === 'Polygon' ? [region.geometry.coordinates] : region.geometry.coordinates;
        return polygons.flatMap(polygon => polygon.map(ring => ring.map(([x, y], i) =>
            (i ? 'L' : 'M') + ((x - west) * scale) + ' ' + (north - y)).join(' ') + 'Z')).join(' ');
    };
    return <svg width="100%" height="100%" viewBox={[-padding, -padding, width + 2 * padding, height + 2 * padding].join(' ')}
        aria-label="نمای مرزها بدون WebGL" style={{ backgroundColor: dark ? '#182739' : '#eef4fa' }}
        onClick={onPick ? event => {
            const matrix = event.currentTarget.getScreenCTM();
            if (!matrix) return;
            const p = new DOMPoint(event.clientX, event.clientY).matrixTransform(matrix.inverse());
            onPick(west + p.x / scale, north - p.y);
        } : undefined}>
        {regions.features.map(region => <path key={region.id} d={path(region)} fill={region.properties.color}
            role="button" tabIndex={0} aria-label={region.properties.name} data-region-id={region.id} data-hover-name={region.properties.name}
            fillRule="evenodd" stroke={dark ? '#17263a' : '#fff'} strokeWidth={0.9} vectorEffect="non-scaling-stroke"
            style={{ cursor: 'pointer' }} onClick={() => { if (!onPick) onSelect(region); }} onKeyDown={event => {
                if (event.key === 'Enter' || event.key === ' ') {
                    event.preventDefault();
                    onSelect(region);
                }
            }}><title>{[region.properties.name, ...(indicators[region.id] ?? [])].join('\n')}</title></path>)}
        {pins.map(pin => <circle key={pin.id} cx={(pin.lng - west) * scale} cy={north - pin.lat}
            r={Math.max(width, height) * 0.012} fill="#45229b" stroke="#fff" strokeWidth={1.5} vectorEffect="non-scaling-stroke"
            role="button" tabIndex={0} aria-label={pin.name} data-city-id={pin.id}
            onClick={event => { event.stopPropagation(); onPin?.(pin.id); }}
            onKeyDown={event => { if (event.key === 'Enter') onPin?.(pin.id); }}>
            <title>{[pin.name, ...(pin.details ?? [])].join('\n')}</title>
        </circle>)}
    </svg>;
}

const noPins: MapPin[] = [];

export default function RegionMap({ regions, focused, onSelect, dark, reset = 0, indicators = noIndicators, pins = noPins, onPin, onPick }: {
    regions: RegionCollection; focused?: Region; onSelect: (region: Region) => void; dark: boolean; reset?: number;
    indicators?: Record<string, string[]>;
    pins?: MapPin[];
    onPin?: (id: number) => void;
    onPick?: (lng: number, lat: number) => void;
}) {
    const container = useRef<HTMLDivElement>(null);
    const map = useRef<maplibregl.Map>(null);
    const select = useRef(onSelect);
    const pick = useRef(onPick);
    const active = useRef(regions);
    const displayed = useRef(indicators);
    const [hover, setHover] = useState<{ name: string; details: string[]; x: number; y: number; alignRight: boolean; above: boolean }>();
    const refreshLabels = useRef<() => void>(() => {});
    const [ready, setReady] = useState(false);
    const [failed, setFailed] = useState(false);
    select.current = onSelect;
    pick.current = onPick;
    active.current = regions;
    displayed.current = indicators;

    useEffect(() => {
        if (!container.current) return;
        let instance: maplibregl.Map;
        try {
            instance = new maplibregl.Map({
                container: container.current, bounds: iran, fitBoundsOptions: { padding: 30 },
                style: { version: 8, sources: {}, layers: [{ id: 'background', type: 'background', paint: { 'background-color': '#eef4fa' } }] },
                attributionControl: false, maxZoom: 12,
                locale: {
                    'NavigationControl.ZoomIn': 'بزرگ‌نمایی',
                    'NavigationControl.ZoomOut': 'کوچک‌نمایی',
                    'FullscreenControl.Enter': 'نمایش تمام‌صفحه',
                    'FullscreenControl.Exit': 'خروج از تمام‌صفحه',
                },
            });
        } catch {
            setFailed(true);
            return;
        }
        map.current = instance;
        instance.addControl(new maplibregl.NavigationControl({ showCompass: false }), 'top-left');
        const fullscreen = new maplibregl.FullscreenControl();
        instance.addControl(fullscreen, 'top-left');
        const observer = new ResizeObserver(() => instance.resize());
        observer.observe(container.current);
        let loaded = false;
        instance.on('error', () => { if (!loaded) setFailed(true); });
        instance.on('click', (event) => pick.current?.(event.lngLat.lng, event.lngLat.lat));
        instance.on('load', () => {
            loaded = true;
            instance.addSource('regions', { type: 'geojson', data: empty });
            instance.addLayer({ id: 'region-fill', type: 'fill', source: 'regions', paint: {
                'fill-color': ['get', 'color'], 'fill-opacity': ['case', ['boolean', ['feature-state', 'hover'], false], 1, 0.86],
            } });
            instance.addLayer({ id: 'region-border', type: 'line', source: 'regions', paint: {
                'line-color': '#fff', 'line-width': ['interpolate', ['linear'], ['zoom'], 4, 1, 8, 1.6],
            } });
            let hovered: string | number | undefined;
            const clearHover = () => {
                if (hovered !== undefined) instance.setFeatureState({ source: 'regions', id: hovered }, { hover: false });
                hovered = undefined;
                instance.getCanvas().style.cursor = '';
            };
            instance.on('mousemove', 'region-fill', (event) => {
                const feature = event.features?.[0];
                if (!feature) return;
                if (hovered !== feature.id) {
                    clearHover();
                    hovered = feature.id;
                    if (hovered !== undefined) instance.setFeatureState({ source: 'regions', id: hovered }, { hover: true });
                }
                instance.getCanvas().style.cursor = 'pointer';
            });
            instance.on('mouseleave', 'region-fill', clearHover);
            instance.on('click', 'region-fill', (event) => {
                if (pick.current) return;
                const region = active.current.features.find((item) => item.id === event.features?.[0]?.id);
                if (region) select.current(region);
            });
            setReady(true);
        });
        return () => { observer.disconnect(); instance.remove(); map.current = null; };
    }, []);

    useEffect(() => {
        const instance = map.current;
        if (!ready || !instance) return;
        (instance.getSource('regions') as GeoJSONSource).setData(regions);
        if (pick.current) return;
        const ordered = [...regions.features].sort((a, b) => {
            const area = ([west, south, east, north]: Region['properties']['bounds']) => (east - west) * (north - south);
            return area(b.properties.bounds) - area(a.properties.bounds);
        });
        const markers = ordered.map((region) => {
            const element = document.createElement('button');
            element.type = 'button';
            element.className = 'geo-map-label';
            element.dataset.regionId = region.id;
            element.dataset.hoverName = region.properties.name;
            element.dataset.regionName = region.properties.name.replace(/^شهرستان\s*/, '');
            element.addEventListener('click', (event) => { event.stopPropagation(); select.current(region); });
            const marker = new maplibregl.Marker({ element }).setLngLat(region.properties.label).addTo(instance);
            return marker;
        });
        const layoutLabels = () => {
            const visible: DOMRect[] = [];
            const viewport = instance.getContainer().getBoundingClientRect();
            for (const marker of markers) {
                const element = marker.getElement();
                const rect = element.getBoundingClientRect();
                const fits = rect.left >= viewport.left && rect.right <= viewport.right && rect.top >= viewport.top && rect.bottom <= viewport.bottom;
                const overlaps = visible.some((other) => rect.left < other.right + 3 && rect.right > other.left - 3
                    && rect.top < other.bottom + 3 && rect.bottom > other.top - 3);
                element.style.visibility = fits && !overlaps ? 'visible' : 'hidden';
                if (fits && !overlaps) visible.push(rect);
            }
        };
        const updateLabels = () => {
            for (const marker of markers) {
                const element = marker.getElement();
                element.textContent = element.dataset.regionName ?? '';
                for (const line of displayed.current[element.dataset.regionId ?? ''] ?? []) {
                    const row = document.createElement('span');
                    row.textContent = line;
                    element.append(row);
                }
            }
            layoutLabels();
        };
        refreshLabels.current = updateLabels;
        updateLabels();
        const frame = requestAnimationFrame(layoutLabels);
        instance.on('moveend', layoutLabels);
        instance.on('resize', layoutLabels);
        return () => {
            cancelAnimationFrame(frame);
            instance.off('moveend', layoutLabels);
            instance.off('resize', layoutLabels);
            markers.forEach((marker) => marker.remove());
            refreshLabels.current = () => {};
        };
    }, [ready, regions]);

    useEffect(() => {
        const instance = map.current;
        if (!ready || !instance || !pins.length) return;
        const markers = pins.map(pin => {
            const button = document.createElement('button');
            button.type = 'button';
            button.className = 'geo-map-city-pin';
            button.textContent = pin.name;
            button.dataset.cityId = String(pin.id);
            button.addEventListener('click', event => { event.stopPropagation(); onPin?.(pin.id); });
            const marker = new maplibregl.Marker({ element: button }).setLngLat([pin.lng, pin.lat]).addTo(instance);
            return marker;
        });
        const layout = () => {
            const accepted: DOMRect[] = [];
            for (const marker of markers) {
                const item = marker.getElement();
                const box = item.getBoundingClientRect();
                const overlaps = accepted.some(other => box.left < other.right + 4 && box.right > other.left - 4
                    && box.top < other.bottom + 4 && box.bottom > other.top - 4);
                item.style.visibility = overlaps ? 'hidden' : 'visible';
                if (!overlaps) accepted.push(box);
            }
        };
        const frame = requestAnimationFrame(layout);
        instance.on('moveend', layout);
        instance.on('resize', layout);
        return () => {
            cancelAnimationFrame(frame);
            instance.off('moveend', layout);
            instance.off('resize', layout);
            markers.forEach(marker => marker.remove());
        };
    }, [ready, pins, onPin]);

    useEffect(() => { refreshLabels.current(); }, [indicators]);

    useEffect(() => {
        if (!ready || !map.current) return;
        map.current.fitBounds(focused?.properties.bounds ?? iran, { padding: 34, maxZoom: 9, duration: 0 });
    }, [ready, focused, reset]);

    useEffect(() => {
        if (!ready || !map.current) return;
        map.current.setPaintProperty('background', 'background-color', dark ? '#182739' : '#eef4fa');
        map.current.setPaintProperty('region-border', 'line-color', dark ? '#17263a' : '#fff');
    }, [ready, dark]);

    useEffect(() => { setHover(undefined); }, [regions, focused]);

    return <div className="geo-map-canvas" dir="ltr" aria-label="نقشه مرزهای ایران"
        onPointerMoveCapture={event => {
            if (event.pointerType === 'touch') return;
            const target = event.target instanceof Element ? event.target : null;
            const bounds = event.currentTarget.getBoundingClientRect();
            const x = event.clientX - bounds.left;
            const y = event.clientY - bounds.top;
            const cityId = target?.closest('[data-city-id]')?.getAttribute('data-city-id');
            const regionId = target?.closest('[data-region-id]')?.getAttribute('data-region-id');
            const pin = cityId ? pins.find(item => String(item.id) === cityId) : undefined;
            const instance = map.current;
            const feature = !pin && !regionId && ready && !failed && instance && target === instance.getCanvas()
                ? instance.queryRenderedFeatures([x, y], { layers: ['region-fill'] })[0] : undefined;
            const id = regionId ?? feature?.id;
            const name = pin?.name ?? (regionId ? target?.closest('[data-region-id]')?.getAttribute('data-hover-name') : feature?.properties.name);
            setHover(name ? {
                name, details: pin?.details ?? (id === undefined ? [] : indicators[String(id)] ?? []),
                x, y, alignRight: x > bounds.width / 2, above: y > bounds.height / 2,
            } : undefined);
        }}
        onPointerLeave={() => setHover(undefined)}>
        <div ref={container} style={{ width: '100%', height: '100%', display: failed ? 'none' : undefined }} />
        {failed && <BoundaryFallback regions={regions} focused={focused} onSelect={onSelect} dark={dark}
            indicators={indicators} pins={pins} onPin={onPin} onPick={onPick} />}
        {hover && <div className="geo-map-hover-name" role="tooltip" dir="rtl"
            style={{ left: hover.x + (hover.alignRight ? -12 : 12), top: hover.y + (hover.above ? -12 : 12),
                transform: `translate(${hover.alignRight ? '-100%' : '0'}, ${hover.above ? '-100%' : '0'})` }}>
            <strong>{hover.name}</strong>
            {hover.details.map((line, index) => <div key={index}>{line}</div>)}
        </div>}
    </div>;
}
