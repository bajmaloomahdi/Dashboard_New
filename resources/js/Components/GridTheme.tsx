import { MoonOutlined, SunOutlined } from '@ant-design/icons';
import { Button, ConfigProvider, theme } from 'antd';
import { createContext, useCallback, useContext, useSyncExternalStore, type ReactNode } from 'react';
import './grid-theme.css';

const GridAccount = createContext<number | undefined>(undefined);
const gridThemeChanged = 'raga:grid-theme-changed';
const sessionPreferences = new Map<string, boolean>();

function subscribe(onChange: () => void) {
    window.addEventListener(gridThemeChanged, onChange);
    window.addEventListener('storage', onChange);
    return () => {
        window.removeEventListener(gridThemeChanged, onChange);
        window.removeEventListener('storage', onChange);
    };
}

export function GridThemeScope({ userId, children }: { userId?: number; children: ReactNode }) {
    return <GridAccount.Provider value={userId}>{children}</GridAccount.Provider>;
}

export function useGridTheme() {
    const userId = useContext(GridAccount);
    const key = `raga:grid-theme:${userId ?? 'local'}`;
    const read = useCallback(() => {
        const temporary = sessionPreferences.get(key);
        if (temporary !== undefined) return temporary;
        try {
            return window.localStorage.getItem(key) === 'dark';
        } catch {
            return false;
        }
    }, [key]);
    const dark = useSyncExternalStore(subscribe, read, () => false);
    const toggle = () => {
        const next = !read();
        try {
            window.localStorage.setItem(key, next ? 'dark' : 'light');
            sessionPreferences.delete(key);
        } catch {
            sessionPreferences.set(key, next);
        }
        window.dispatchEvent(new Event(gridThemeChanged));
    };

    return { dark, toggle };
}

export function GridThemeBoundary({ children }: { children: ReactNode }) {
    const { dark } = useGridTheme();
    return (
        <ConfigProvider theme={{ algorithm: dark ? theme.darkAlgorithm : theme.defaultAlgorithm }}>
            <div data-grid-theme={dark ? 'dark' : 'light'} style={{ minWidth: 0 }}>{children}</div>
        </ConfigProvider>
    );
}

export function GridThemeButton() {
    const { dark, toggle } = useGridTheme();
    const label = dark ? 'تم روشن گرید' : 'تم تاریک گرید';
    return <Button icon={dark ? <SunOutlined /> : <MoonOutlined />} title={label} aria-label={label}
        aria-pressed={dark} onClick={toggle} />;
}
