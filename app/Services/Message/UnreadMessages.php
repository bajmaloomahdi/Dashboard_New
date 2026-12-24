<?php

namespace App\Services\Message;

use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;

final class UnreadMessages
{
    private const ATTRIBUTE = 'message.inboxUnread';

    public const EMPTY = ['total' => 0, 'byCategory' => ['task' => 0, 'workflow' => 0, 'info' => 0]];

    public function summary(Request $request): array
    {
        $userId = (int) $request->user()?->getAuthIdentifier();
        if ($userId <= 0) {
            return self::EMPTY;
        }
        if (!$request->attributes->has(self::ATTRIBUTE)) {
            $row = DB::selectOne(
                'EXEC dbo.sp_GetPersonalCartablePage @UserID=?, @Mode=?, @PageSize=10',
                [$userId, 'inbox'],
            );
            $this->rememberCartableCounts($request, json_decode($row->Counts ?? '[]', true, flags: JSON_THROW_ON_ERROR));
        }

        return $request->attributes->get(self::ATTRIBUTE);
    }

    public function rememberCartableCounts(Request $request, array $rows): void
    {
        $counts = self::EMPTY['byCategory'];
        foreach ($rows as $row) {
            if (isset($counts[$row['Category']])) {
                $counts[$row['Category']] = (int) $row['Total'];
            }
        }
        $request->attributes->set(self::ATTRIBUTE, ['total' => array_sum($counts), 'byCategory' => $counts]);
    }
}
