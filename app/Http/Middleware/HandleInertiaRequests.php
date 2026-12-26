<?php

namespace App\Http\Middleware;

use App\Models\User;
use App\Services\AttachmentBatch;
use App\Services\Commerce\ProductAccess;
use App\Services\Message\UnreadMessages;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Inertia\Middleware;

class HandleInertiaRequests extends Middleware
{
    protected $rootView = 'app';

    public function share(Request $request): array
    {
        $user = $request->user();
        $userId = $user->id ?? $user->UserID ?? 0;
        $hasSession = $request->hasSession();

        if ($user?->MustChangePassword && $request->routeIs('profile.change-password')) {
            return array_merge(parent::share($request), [
                'auth' => ['user' => null],
                'idleSession' => ($request->attributes->get(\App\Services\IdleSession::ATTRIBUTE) ?? []) + [
                    'visitor' => (bool) $request->session()->get('auth.password_change_visitor'),
                ],
                'menus' => [],
                'unreadNotificationsCount' => 0,
                'unreadCount' => 0,
                'unreadMessageSummary' => UnreadMessages::EMPTY,
                'flash' => [
                    'error' => fn () => $request->session()->get('error'),
                ],
            ]);
        }

        return array_merge(parent::share($request), [
            // شماره نسخه برای نمایش در هدر
            'appVersion' => config('app.version'),

            // قابلیت‌هایِ دارایِ Feature Flag — UI فقط وقتی true است آن‌ها را نشان می‌دهد
            'features' => [
                'globalSearch' => (bool) config('global_search.enabled'),
            ],

            // اطلاعات شرکت (لوگو و نام)
            'company' => fn () => $this->getCompany(),

            // تعداد پیام‌های خوانده‌نشده کاربر
            'unreadNotificationsCount' => fn () => $this->getUnreadSummary($request)['total'],
            'unreadCount'              => fn () => $this->getUnreadSummary($request)['total'],
            'unreadMessageSummary'     => fn () => $this->getUnreadSummary($request),

            // اطلاعات کاربر جاری
            'auth' => [
                'user' => $user,
            ],
            'canDeleteAttachments' => fn () => AttachmentBatch::canDelete($user),
            'idleSession' => $request->attributes->get(\App\Services\IdleSession::ATTRIBUTE),

            // منوهای کاربر بر اساس دسترسی
            'menus' => fn () => $user ? $this->getUserMenus($userId, $user) : [],

            // پیام‌های فلش
            'flash' => [
                'success' => fn () => $hasSession ? $request->session()->get('success') : null,
                'error'   => fn () => $hasSession ? $request->session()->get('error') : null,
            ],
        ]);
    }

    private function getCompany(): ?array
    {
        try {
            $company = DB::select('EXEC sp_GetCompany');
            return !empty($company) ? (array) $company[0] : null;
        } catch (\Throwable $e) {
            return null;
        }
    }

    private function getUnreadSummary(Request $request): array
    {
        try {
            return app(UnreadMessages::class)->summary($request);
        } catch (\Throwable) {
            return UnreadMessages::EMPTY;
        }
    }

    private function getUserMenus(int $userId, User $user): array
    {
        if ($userId <= 0) {
            return [];
        }

        try {
            $menus = DB::select('EXEC sp_GetUserMenus @UserID = ?', [$userId]);

            $menus = array_filter($menus, function ($menu) use ($user) {
                if (trim((string) ($menu->Url ?? ''), '/') !== ProductAccess::MENU) {
                    return true;
                }

                try {
                    return ProductAccess::hasGrant($user, ProductAccess::VIEW);
                } catch (\Throwable) {
                    return false;
                }
            });
            return array_values(array_map(fn($menu) => (array) $menu, $menus));
        } catch (\Throwable $e) {
            return [];
        }
    }
}
