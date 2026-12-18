import '../css/app.css';

import { createInertiaApp, http, router } from '@inertiajs/react';
import { createRoot } from 'react-dom/client';
import { ConfigProvider, message, notification } from 'antd';
import faIR from 'antd/locale/fa_IR';
import { THEME } from './theme';
import { NOTIFY_DURATION_SECONDS } from './Utils/notify';
import { FORM_FORBIDDEN_MESSAGE, FORM_NOT_FOUND_MESSAGE } from './Utils/formRequest';
import { handleIdleHttpError, idleRequestHeaders, observeIdleSession, type IdleSessionState } from './Utils/idleSession';

// مدتِ نمایشِ پیش‌فرضِ همهٔ Toastها و اعلان‌هایِ Ant Design (تنظیمِ مرکزی: Utils/notify.ts)
message.config({ duration: NOTIFY_DURATION_SECONDS });
notification.config({ duration: NOTIFY_DURATION_SECONDS });

router.on('httpException', (event) => {
    const { response } = event.detail;
    if (response.status === 403 && response.headers['x-raga-form-forbidden'] === '1') {
        event.preventDefault();
        void message.error(FORM_FORBIDDEN_MESSAGE);
    } else if (response.status === 404 && response.headers['x-raga-form-not-found'] === '1') {
        event.preventDefault();
        void message.error(FORM_NOT_FOUND_MESSAGE);
    }
});
router.on('navigate', (event) => {
    observeIdleSession(event.detail.page.props.idleSession as IdleSessionState | null | undefined);
});
http.onRequest(config => ({ ...config, headers: { ...config.headers, ...idleRequestHeaders(config.url) } }));
http.onError(error => 'response' in error
    ? handleIdleHttpError(error.response.status, error.response.headers, error.url ?? window.location.href)
    : undefined);

// عنوان پایه رو از همون <title> که بلید (از دیتابیس، تنظیمات شرکت) رندر کرده می‌خونیم؛
// این‌طوری با VITE_APP_NAME (که ممکنه هنوز "Laravel" پیش‌فرض باشه) قاطی نمی‌شه.
const appName = document.title || 'داشبورد مدیریت';

const appTheme = {
    token: {
        colorPrimary: THEME?.primary || '#667eea',
        fontFamily: 'Vazirmatn, system-ui, -apple-system, Segoe UI, Roboto, sans-serif',
        borderRadius: 8,
    },
};

ConfigProvider.config({
    holderRender: (children) => (
        <ConfigProvider locale={faIR} direction="rtl" theme={appTheme}>{children}</ConfigProvider>
    ),
});

createInertiaApp({
    title: (title) => (title ? `${title} - ${appName}` : appName),
    resolve: (name) => {
        const pages = import.meta.glob('./Pages/**/*.tsx', { eager: true });
        const page = (pages as Record<string, any>)[`./Pages/${name}.tsx`];
        if (!page) {
            throw new Error(`Page ${name} not found`);
        }
        return page.default;
    },
    setup({ el, App, props }) {
        observeIdleSession(props.initialPage.props.idleSession as IdleSessionState | null | undefined);
        const root = createRoot(el);
        root.render(
            <ConfigProvider
                locale={faIR}
                direction="rtl"
                theme={{
                    token: {
                        colorPrimary: THEME?.primary || '#667eea',
                        fontFamily: 'Vazirmatn, system-ui, -apple-system, Segoe UI, Roboto, sans-serif',
                        borderRadius: 8,
                    },
                }}
            >
                <App {...props} />
            </ConfigProvider>
        );
    },
    progress: {
        color: THEME?.primary || '#667eea',
        showSpinner: true,
    },
});
