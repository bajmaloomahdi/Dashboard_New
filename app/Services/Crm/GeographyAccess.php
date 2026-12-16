<?php

namespace App\Services\Crm;

use App\Services\RequestPermissions;
use Illuminate\Support\Facades\DB;

final class GeographyAccess
{
    public const MANAGE = 'CRM_MANAGE_MASTER_DATA';

    public static function canViewGeography(int $userId): bool
    {
        return self::hasPermission($userId, self::MANAGE) || self::hasMenu($userId, 'crm/geography');
    }

    public static function canViewMap(int $userId): bool
    {
        return self::hasMenu($userId, 'geo-map') || self::hasMenu($userId, 'crm/geography');
    }

    public static function canViewBusinessMetrics(int $userId): bool
    {
        return self::hasMenu($userId, 'geo-map') && self::hasPermission($userId, 'CRM_VIEW');
    }

    public static function hasMapMenu(int $userId): bool
    {
        return self::hasMenu($userId, 'geo-map');
    }

    public static function mapEnabled(): bool
    {
        return app()->environment(['local', 'development', 'testing']);
    }

    private static function hasPermission(int $userId, string $code): bool
    {
        return in_array($code, array_column(RequestPermissions::rows($userId), 'PermissionCode'), true);
    }

    private static function hasMenu(int $userId, string $path): bool
    {
        $attributes = request()->attributes;
        $key = self::class.':menus:'.$userId;
        if (! $attributes->has($key)) {
            $menus = DB::select('EXEC dbo.sp_GetUserMenus @UserID = ?', [$userId]);
            $paths = array_map(fn ($menu) => trim((string) ($menu->Url ?? ''), '/'), $menus);
            $attributes->set($key, $paths);
        }

        return in_array($path, $attributes->get($key), true);
    }
}
