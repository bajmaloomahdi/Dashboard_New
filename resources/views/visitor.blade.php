<!doctype html>
<html lang="fa" dir="rtl">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="theme-color" content="#064994">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-title" content="اقیانوس آبی">
    <meta name="csrf-token" content="{{ csrf_token() }}">
    <title>سیستم سفارش‌گیری اقیانوس آبی</title>
    <link rel="manifest" href="{{ route('visitor.manifest', absolute: false) }}">
    <link rel="icon" href="/visitor-assets/raga-192.png">
    <link rel="apple-touch-icon" href="/visitor-assets/raga-192.png">
    @viteReactRefresh
    @vite('resources/js/visitor.tsx')
</head>
<body>
    <div id="visitor"></div>
    <script>
        window.visitorBoot = {{ Illuminate\Support\Js::from($boot + ['loginError' => $errors->first(), 'username' => old('UserName')]) }};
    </script>
    <noscript>برای استفاده از سیستم سفارش‌گیری اقیانوس آبی جاوااسکریپت مرورگر را فعال کنید.</noscript>
</body>
</html>
