<?php

namespace Tests\Concerns;

trait ConfirmsMessageView
{
    protected function confirmMessageView(int $messageId): void
    {
        $page = $this->get("/messages/{$messageId}")->assertOk()->viewData('page');
        $token = $page['props']['cartableSeenToken'];
        $this->assertIsString($token);
        $this->postJson("/messages/{$messageId}/seen", ['token' => $token])->assertNoContent();
    }
}
