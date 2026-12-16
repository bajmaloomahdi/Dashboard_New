<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\Route;
use Tests\TestCase;

final class AccountSessionSecurityTest extends TestCase
{
    public function test_inactive_session_is_invalidated_before_opening_a_protected_page(): void
    {
        $user = (new User)->forceFill(['UserID' => 42, 'IsActive' => false]);
        $this->actingAs($user)->withSession(['prior-session-data' => true]);
        $previousId = session()->getId();

        $this->get('/projects')->assertRedirect(route('login'))->assertSessionMissing('prior-session-data');

        $this->assertGuest();
        $this->assertNotSame($previousId, session()->getId());
    }

    public function test_locked_session_cannot_access_a_protected_visitor_api(): void
    {
        $user = (new User)->forceFill(['UserID' => 42, 'IsLocked' => true]);
        $this->actingAs($user)->withSession(['prior-session-data' => true]);

        $this->postJson('/visitor/confirm', [])->assertUnauthorized()->assertSessionMissing('prior-session-data');

        $this->assertGuest();
    }

    public function test_locked_visitor_page_redirects_to_the_visitor_login(): void
    {
        $user = (new User)->forceFill(['UserID' => 42, 'IsLocked' => true]);

        $this->actingAs($user)->get('/visitor/app')->assertRedirect(route('visitor.login'));
    }

    public function test_active_account_keeps_access_to_the_protected_route(): void
    {
        Route::get('/account-session-check', fn () => response()->noContent())->middleware(['web', 'auth']);
        $user = (new User)->forceFill(['UserID' => 42]);

        $this->actingAs($user)->get('/account-session-check')->assertNoContent();

        $this->assertAuthenticatedAs($user);
    }
}
