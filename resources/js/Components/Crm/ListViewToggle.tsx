import { useState } from 'react';
import { Pagination, Segmented, Tooltip } from 'antd';
import { AppstoreOutlined, TableOutlined } from '@ant-design/icons';

export type ListViewMode = 'cards' | 'grid';

export function useCardPage<T>(items: readonly T[]) {
    const [requestedPage, setPage] = useState(1);
    const pageSize = 24;
    const page = Math.min(requestedPage, Math.max(1, Math.ceil(items.length / pageSize)));

    return {
        items: items.slice((page - 1) * pageSize, page * pageSize),
        pagination: <Pagination current={page} pageSize={pageSize} total={items.length}
            hideOnSinglePage showSizeChanger={false} onChange={setPage}
            style={{ marginBlockStart: 16 }} />,
    };
}

/**
 * نحوهٔ نمایشِ فهرست (کارت/جدول) — انتخابِ هر کاربر در مرورگرِ خودش (localStorage) به ازایِ هر صفحه
 * نگه داشته می‌شود؛ اگر ذخیره‌سازی در دسترس نباشد، پیش‌فرض «کارت» است.
 */
export function useListViewMode(storageKey: string, defaultMode: ListViewMode = 'cards'): [ListViewMode, (mode: ListViewMode) => void] {
    const [mode, setMode] = useState<ListViewMode>(() => {
        try {
            const stored = window.localStorage.getItem(storageKey);
            return stored === 'grid' || stored === 'cards' ? stored : defaultMode;
        } catch {
            return defaultMode;
        }
    });

    const change = (next: ListViewMode) => {
        setMode(next);
        try {
            window.localStorage.setItem(storageKey, next);
        } catch {
            /* ذخیره‌نشدنِ انتخاب مشکلی ایجاد نمی‌کند */
        }
    };

    return [mode, change];
}

export default function ListViewToggle({ value, onChange }: { value: ListViewMode; onChange: (mode: ListViewMode) => void }) {
    return (
        <Segmented
            size="large"
            value={value}
            onChange={(v) => onChange(v as ListViewMode)}
            options={[
                { value: 'cards', label: <Tooltip title="نمایشِ کارتی"><span><AppstoreOutlined /> کارت</span></Tooltip> },
                { value: 'grid', label: <Tooltip title="نمایشِ جدولی"><span><TableOutlined /> جدول</span></Tooltip> },
            ]}
        />
    );
}
