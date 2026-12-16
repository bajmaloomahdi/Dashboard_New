self.addEventListener('install', () => self.skipWaiting());

self.addEventListener('activate', (event) => {
    event.waitUntil(self.clients.claim());
});

self.addEventListener('fetch', (event) => {
    const url = new URL(event.request.url);
    if (event.request.method !== 'GET' || event.request.mode !== 'navigate'
        || url.origin !== self.location.origin || !url.pathname.startsWith('/visitor/')) return;

    event.respondWith(fetch(event.request).catch(() => new Response(
        '<!doctype html><html lang="fa" dir="rtl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>سیستم سفارش‌گیری اقیانوس آبی</title><body style="font:1rem system-ui;background:#edf5fd;color:#10294d;padding:2rem"><h1>اینترنت قطع است</h1><p>برای باز کردن سیستم سفارش‌گیری اقیانوس آبی دوباره به اینترنت وصل شوید. پیش‌نویس این دستگاه حفظ می‌شود.</p><a href="/visitor/app">تلاش مجدد</a></body></html>',
        { status: 503, headers: { 'Content-Type': 'text/html;charset=UTF-8', 'Cache-Control': 'no-store' } }
    )));
});
