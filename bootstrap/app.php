<?php

use Illuminate\Foundation\Application;
use Illuminate\Foundation\Configuration\Exceptions;
use Illuminate\Foundation\Configuration\Middleware;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

return Application::configure(basePath: dirname(__DIR__))
    ->withRouting(
        web: __DIR__.'/../routes/web.php',
        commands: __DIR__.'/../routes/console.php',
        health: '/up',
    )
    ->withCommands([
        __DIR__.'/../app/Console/Commands',
    ])
    ->withMiddleware(function (Middleware $middleware): void {
        $middleware->alias(['auth' => \App\Http\Middleware\AuthenticateActiveUser::class]);
        $middleware->redirectGuestsTo(fn (Request $request) => route(
            $request->is('visitor', 'visitor/*') ? 'visitor.login' : 'login'
        ));

        // پشت پراکسی (Cloudflare + روتر + nginx) — به هدرهای X-Forwarded-* اعتماد کن
        // تا Laravel اسکیم/هاست/IP واقعی کاربر را درست تشخیص دهد (HTTPS, redirectها, ...).
        $middleware->trustProxies(
            at: ['172.16.0.0/12'],
            headers: Request::HEADER_X_FORWARDED_FOR
                   | Request::HEADER_X_FORWARDED_HOST
                   | Request::HEADER_X_FORWARDED_PORT
                   | Request::HEADER_X_FORWARDED_PROTO,
        );

        $middleware->web(append: [
            \App\Http\Middleware\ExpireIdleSession::class,
            \App\Http\Middleware\HandleInertiaRequests::class,
        ]);
        // Check the idle deadline after the session is loaded and before CSRF validation.
        $middleware->prependToPriorityList(\Illuminate\View\Middleware\ShareErrorsFromSession::class, \App\Http\Middleware\ExpireIdleSession::class);
    })
    ->withExceptions(function (Exceptions $exceptions): void {
        $exceptions->dontFlash(['Password', 'current_password', 'new_password', 'confirm_password']);
        $exceptions->respond(function (Response $response, \Throwable $exception, Request $request): Response {
            if (! $request->isMethodSafe()
                && $request->header('X-Inertia')
                && ! $request->is('reports', 'reports/*', 'reports-manage', 'reports-manage/*', 'sales-report', 'sales-report/*')) {
                if ($response->getStatusCode() === 403) {
                    $response->headers->set('X-Raga-Form-Forbidden', '1');
                } elseif ($response->getStatusCode() === 404
                    && ! $request->is('roles/*/reports', 'settings', 'test')) {
                    $response->headers->set('X-Raga-Form-Not-Found', '1');
                }
            }

            return $response;
        });
        $exceptions->shouldRenderJsonWhen(
            fn (Request $request) => $request->is('api/*')
                || $request->is('workflow/*')   // لایهٔ API موتورِ فرایند — همیشه JSON
                || $request->expectsJson(),
        );
    })->create();
