<?php

namespace App\Services\Commerce;

use App\Models\User;
use App\Services\RequestPermissions;

final class ProductAccess
{
    public const MENU = 'commerce/products';
    public const VIEW = 'COMMERCE_PRODUCT_VIEW';
    public const CREATE = 'COMMERCE_PRODUCT_CREATE';
    public const EDIT = 'COMMERCE_PRODUCT_EDIT';
    public const DELETE_FILE = 'COMMERCE_PRODUCT_FILE_DELETE';
    public const MANAGE_SHOP = 'COMMERCE_PRODUCT_MANAGE_SHOP';

    public static function hasGrant(User $user, string $permission): bool
    {
        return (bool) $user->IsActive && ! $user->IsLocked && in_array(
            $permission,
            array_column(RequestPermissions::rows((int) $user->getAuthIdentifier()), 'PermissionCode'),
            true,
        );
    }

    public static function authorize(User $user, string $permission): int
    {
        $actor = (int) $user->getAuthIdentifier();
        abort_unless(in_array(self::MENU, CommerceMenuAccess::paths($actor), true)
            && self::hasGrant($user, $permission), 403);

        return $actor;
    }
}
