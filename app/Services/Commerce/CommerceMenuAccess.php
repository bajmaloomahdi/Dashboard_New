<?php

namespace App\Services\Commerce;

use Illuminate\Support\Facades\DB;

final class CommerceMenuAccess
{
    public static function paths(int $actor): array
    {
        return array_map(
            fn ($menu) => trim((string) ($menu->Url ?? ''), '/'),
            DB::select('EXEC dbo.sp_GetUserMenus @UserID=?', [$actor]),
        );
    }
}
