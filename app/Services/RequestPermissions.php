<?php

namespace App\Services;

use Illuminate\Support\Facades\DB;

final class RequestPermissions
{
    public static function rows(int $userId, bool $refresh = false): array
    {
        $attributes = request()->attributes;
        $key = self::class . ':' . $userId;
        if ($refresh || !$attributes->has($key)) {
            $attributes->set($key, DB::select('EXEC sp_GetUserPermissions @UserID = ?', [$userId]));
        }

        return $attributes->get($key);
    }
}
