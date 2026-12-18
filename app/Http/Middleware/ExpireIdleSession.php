<?php

namespace App\Http\Middleware;

use App\Services\IdleSession;
use Closure;
use Illuminate\Auth\SessionGuard;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use Symfony\Component\HttpFoundation\Response;

final class ExpireIdleSession
{
    public function __construct(private IdleSession $idle) {}

    public function handle(Request $request, Closure $next): Response
    {
        $clientToken = $request->header(IdleSession::HEADER);
        if (! $request->user()) {
            // A stale browser page may outlive the underlying session cookie.
            if (is_string($clientToken)) {
                $deadline = $this->idle->deadline($clientToken);
                if ($deadline !== null && $deadline <= now()->timestamp) {
                    return $this->expiredResponse($request, $deadline !== -1, false);
                }
            }

            return $next($request);
        }

        $state = $this->idle->inspect($request);
        if (is_string($clientToken) && ! hash_equals($state['token'], $clientToken)) {
            // A stale tab from another login must never renew or act on the current account.
            return $this->expiredResponse($request, false, false);
        }
        if ($state['expiresAt'] <= $state['serverTime']) {
            return $this->expiredResponse($request, $state['expiresAt'] !== -1);
        }

        $request->attributes->set(IdleSession::ATTRIBUTE, $state);

        return $next($request);
    }

    public function expiredResponse(Request $request, bool $inactive = true, bool $invalidate = true): Response
    {
        $visitor = $request->is('visitor', 'visitor/*') || (bool) $request->session()->get('auth.password_change_visitor');
        $login = route($visitor ? 'visitor.login' : 'login', $inactive ? ['reason' => 'idle'] : [], absolute: false);
        if ($invalidate) {
            $guard = Auth::guard();
            if ($guard instanceof SessionGuard) {
                $guard->logoutCurrentDevice();
            }
            $request->session()->invalidate();
            $request->session()->regenerateToken();
        }

        $headers = [IdleSession::EXPIRED_HEADER => $inactive ? 'idle' : 'ended', 'Cache-Control' => 'private, no-store'];
        if ($request->header('X-Inertia')) {
            return response('', 409, $headers + ['X-Inertia-Location' => $login]);
        }
        if ($request->expectsJson() || $request->ajax() || $request->hasHeader(IdleSession::HEADER)) {
            return response()->json(['message' => $inactive ? IdleSession::MESSAGE : 'لطفاً مجدداً وارد شوید.', 'redirect' => $login], 401, $headers);
        }

        return redirect()->to($login, 303, $headers);
    }
}
