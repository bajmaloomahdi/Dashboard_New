<?php

namespace App\Http\Controllers;

use App\Models\User;
use App\Services\IdleSession;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;
use Inertia\Inertia;

class AuthController extends Controller
{
    /**
     * نمایش صفحه لاگین
     */
    public function showLogin(Request $request)
    {
        if (Auth::check()) {
            return redirect()->route('dashboard');
        }

        $company = DB::select('EXEC sp_GetCompany');
        $company = $company[0] ?? null;

        return Inertia::render('Auth/Login', [
            'company' => $company ? (array) $company : null,
            'sessionExpired' => $request->query('reason') === 'idle',
        ]);
    }

    /**
     * پردازش فرم لاگین با استفاده از Stored Procedure
     */
    public function login(Request $request)
    {
        $credentials = $request->validate([
            'UserName' => 'required|string',
            'Password' => 'required|string',
        ]);

        // ✅ اجرای SP برای گرفتن اطلاعات کاربر
        $results = DB::select(
            'EXEC sp_GetUserForLogin @UserName = ?',
            [$credentials['UserName']]
        );

        $user_data = $results[0] ?? null;

        if (!$user_data) {
            return back()->withErrors(['UserName' => 'نام کاربری یا کلمه عبور اشتباه است.']);
        }

        // تبدیل stdClass به آرایه برای استفاده راحت‌تر
        $user_data = (array) $user_data;

        // چک کردن فعال بودن
        if (!$user_data['IsActive']) {
            return back()->withErrors(['UserName' => 'حساب کاربری شما غیرفعال است.']);
        }

        // چک کردن قفل نبودن
        if ($user_data['IsLocked']) {
            return back()->withErrors(['UserName' => 'حساب کاربری شما قفل شده است.']);
        }

        // چک کردن کلمه عبور
        if (!Hash::check($credentials['Password'], $user_data['PasswordHash'])) {
            // ✅ اجرای SP برای ثبت تلاش ناموفق
            DB::statement(
                'EXEC sp_UpdateLoginStatus @UserID = ?, @Success = 0',
                [$user_data['UserID']]
            );

            // چک کنیم الان قفل شده یا نه
            $updated = DB::select(
                'EXEC sp_GetUserForLogin @UserName = ?',
                [$credentials['UserName']]
            );
            if (($updated[0]->IsLocked ?? false)) {
                return back()->withErrors(['UserName' => 'حساب شما به دلیل تلاش‌های ناموفق مکرر قفل شد.']);
            }

            return back()->withErrors(['UserName' => 'نام کاربری یا کلمه عبور اشتباه است.']);
        }

        $user = User::find($user_data['UserID']);
        if (! $user || ! $user->canLogin() || ! hash_equals($user_data['PasswordHash'], $user->PasswordHash)) {
            return back()->withErrors(['UserName' => 'دسترسی حساب تغییر کرده است. دوباره وارد شوید.']);
        }

        // ✅ اجرای SP برای ثبت لاگین موفق
        DB::statement(
            'EXEC sp_UpdateLoginStatus @UserID = ?, @Success = 1, @IPAddress = ?',
            [$user_data['UserID'], $request->ip()]
        );

        Auth::login($user);
        $request->session()->regenerate();
        $request->session()->put(User::SESSION_VERSION_KEY, $user->SessionVersion);
        app(IdleSession::class)->begin($request);

        $visitor = $request->routeIs('visitor.login.submit');
        if ($user->MustChangePassword) {
            $request->session()->forget('url.intended');
            $request->session()->put('auth.password_change_visitor', $visitor);

            return redirect()->route('profile.change-password');
        }

        if ($visitor) {
            $request->session()->forget('url.intended');
            return redirect()->route('visitor.app');
        }

        return redirect()->intended(route('dashboard'));
    }

    /**
     * خروج از حساب
     */
    public function logout(Request $request)
    {
        try {
            app(IdleSession::class)->revoke($request);
        } catch (\Throwable $error) {
            report($error);
        }
        if ($device = $request->session()->pull(PushSubscriptionController::VISITOR_DEVICE)) {
            try {
                app(\App\Services\Push\PushStore::class)->deactivateSubscription((int) Auth::id(), (int) $device, null, 'LOGOUT');
            } catch (\Throwable $error) {
                report($error);
            }
        }
        Auth::logout();
        $request->session()->invalidate();
        $request->session()->regenerateToken();
        return redirect()->route($request->routeIs('visitor.logout') ? 'visitor.login' : 'login');
    }
}
