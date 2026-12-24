<?php

namespace App\Services\Crm;

final class CrmPersonLabel
{
    public static function format(?string $name, ?string $title): string
    {
        $name = self::clean($name);
        $title = self::clean($title);
        if ($title === '') {
            return $name;
        }

        $words = explode(' ', $name);
        $prefix = array_map(self::comparable(...), explode(' ', $title));
        $length = count($prefix);
        while (array_map(self::comparable(...), array_slice($words, 0, $length)) === $prefix) {
            $words = array_slice($words, $length);
        }

        return trim($title.' '.implode(' ', $words));
    }

    private static function clean(?string $value): string
    {
        return trim((string) preg_replace('/\s+/u', ' ', $value ?? ''));
    }

    private static function comparable(string $value): string
    {
        return strtr($value, ['ي' => 'ی', 'ى' => 'ی', 'ك' => 'ک']);
    }
}
