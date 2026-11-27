<?php

namespace Tests\Concerns;

use Illuminate\Support\Facades\DB;

trait AssertsWorkflowCartable
{
    private function assertInactiveWorkflowCartable(int $userId, int $messageId): void
    {
        $unread = DB::table('UserNotifications')->where('UserID', $userId)
            ->where('MessageID', $messageId)->where('IsRead', 0)->exists();
        $this->assertSame($unread, $this->hasWorkflowCartableRow($userId, $messageId, false));
        $this->assertSame(! $unread, $this->hasWorkflowCartableRow($userId, $messageId, true));

        if ($unread) {
            DB::statement('EXEC dbo.sp_MarkNotificationRead @UserID = ?, @MessageID = ?', [$userId, $messageId]);
            $this->assertFalse($this->hasWorkflowCartableRow($userId, $messageId, false));
            $this->assertTrue($this->hasWorkflowCartableRow($userId, $messageId, true));
        }
    }

    private function hasWorkflowCartableRow(int $userId, int $messageId, bool $archive): bool
    {
        return collect(DB::select('EXEC dbo.sp_GetMessages @UserID = ?, @Mode = 1, @IsArchive = ?', [$userId, (int) $archive]))
            ->contains(fn ($row) => (int) $row->MessageID === $messageId);
    }
}
