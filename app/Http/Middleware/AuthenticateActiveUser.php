<?php

namespace App\Http\Middleware;

use App\Models\User;
use Closure;
use Illuminate\Auth\Middleware\Authenticate;
use Illuminate\Auth\SessionGuard;

final class AuthenticateActiveUser extends Authenticate
{
    public function handle($request, Closure $next, ...$guards)
    {
        $this->authenticate($request, $guards);

        $user = $request->user();
        $sessionVersion = $request->hasSession() ? (int) $request->session()->get(User::SESSION_VERSION_KEY, 0) : 0;
        if (! $user->canLogin() || $sessionVersion !== $user->SessionVersion) {
            $guard = $this->auth->guard();
            if ($guard instanceof SessionGuard) {
                $guard->logoutCurrentDevice();
            }

            if ($request->hasSession()) {
                $request->session()->invalidate();
                $request->session()->regenerateToken();
            }

            $this->unauthenticated($request, $guards);
        }

        if ($user->MustChangePassword && ! $request->routeIs(
            'profile.change-password', 'profile.change-password.update', 'logout', 'visitor.logout', 'session.activity', 'visitor.session.activity',
        )) {
            if ($request->expectsJson()) {
                return response()->json([
                    'message' => 'پیش از ادامه، کلمه عبور خود را تغییر دهید.',
                    'code' => 'PASSWORD_CHANGE_REQUIRED',
                    'redirect' => route('profile.change-password', absolute: false),
                ], 403);
            }

            return redirect()->route('profile.change-password', [], 303);
        }

        return $next($request);
    }
}
