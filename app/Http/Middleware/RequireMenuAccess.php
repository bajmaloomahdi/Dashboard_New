<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Symfony\Component\HttpFoundation\Response;

final class RequireMenuAccess
{
    public function handle(Request $request, Closure $next, string $menuPath): Response
    {
        $userId = (int) $request->user()?->getAuthIdentifier();
        abort_unless($userId > 0, 403);

        $menus = DB::select('EXEC dbo.sp_GetUserMenus @UserID = ?', [$userId]);
        abort_unless(collect($menus)->contains(
            fn ($menu) => trim((string) ($menu->Url ?? ''), '/') === $menuPath
        ), 403, 'شما دسترسی لازم برای این بخش را ندارید.');

        return $next($request);
    }
}
