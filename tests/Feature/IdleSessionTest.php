<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\IdleSession;
use Illuminate\Foundation\Http\Middleware\ValidateCsrfToken;
use Illuminate\Support\Facades\Route;
use Tests\TestCase;

final class IdleSessionTest extends TestCase
{
    private function authenticated(): array
    {
        Route::get('/idle-test', fn () => response()->noContent())->middleware(['web', 'auth']);
        $user = (new User)->forceFill(['UserID' => 42]);
        $this->actingAs($user)->withSession(['prior-session-data' => true]);

        return $this->getJson('/session/activity')->assertOk()->json();
    }

    private function enforceCsrf(): void
    {
        $this->app->bind(ValidateCsrfToken::class, fn ($app) => new class($app, $app['encrypter']) extends ValidateCsrfToken {
            protected function runningUnitTests()
            {
                return false;
            }
        });
    }

    public function test_background_requests_do_not_extend_the_sixty_minute_deadline(): void
    {
        $initial = $this->authenticated();
        $this->assertSame(3600, $initial['expiresAt'] - $initial['serverTime']);
        $this->assertSame(3600, $initial['timeoutSeconds']);
        $this->assertGreaterThanOrEqual(60, config('session.lifetime'));
        $this->travel(3599)->seconds();
        $this->get('/idle-test')->assertNoContent();
        $this->getJson('/visitor/session/activity')->assertOk()->assertJsonPath('expiresAt', $initial['expiresAt']);
        $this->travel(1)->seconds();
        $this->get('/idle-test')->assertRedirect(route('login', ['reason' => 'idle']))
            ->assertHeader(IdleSession::EXPIRED_HEADER, 'idle')->assertSessionMissing('prior-session-data');
        $this->assertGuest();
        $this->get('/login?reason=idle')->assertOk()->assertInertia(fn ($page) => $page->component('Auth/Login')->where('sessionExpired', true));
    }

    public function test_activity_in_one_tab_renews_both_tabs_but_stale_session_cannot_be_renewed(): void
    {
        $initial = $this->authenticated();
        $headers = [IdleSession::HEADER => $initial['token']];
        $this->travel(3540)->seconds();
        $renewed = $this->postJson('/session/activity', ['activityAge' => 5], $headers)->assertOk()->json();
        $this->assertSame(3595, $renewed['expiresAt'] - $renewed['serverTime']);
        $this->travel(65)->seconds();
        $this->getJson('/visitor/session/activity', $headers)->assertOk()->assertJsonPath('expiresAt', $renewed['expiresAt']);
        $this->travel(3530)->seconds();
        $this->postJson('/visitor/session/activity', [], $headers)->assertUnauthorized()->assertHeader(IdleSession::EXPIRED_HEADER, 'idle')
            ->assertJsonPath('redirect', '/visitor/login?reason=idle');
        $this->assertGuest();
        $this->postJson('/session/activity', [], $headers)->assertUnauthorized()->assertHeader(IdleSession::EXPIRED_HEADER, 'idle');
    }

    public function test_delayed_activity_uses_the_real_interaction_time_and_rejects_an_age_over_sixty_minutes(): void
    {
        $initial = $this->authenticated();
        $headers = [IdleSession::HEADER => $initial['token']];
        $this->travel(1800)->seconds();
        $this->postJson('/visitor/session/activity', ['activityAge' => 1790], $headers)
            ->assertOk()->assertJsonPath('expiresAt', $initial['expiresAt'] + 10);
        $this->postJson('/session/activity', ['activityAge' => 3600], $headers)
            ->assertOk()->assertJsonPath('expiresAt', $initial['expiresAt'] + 10);
        $this->postJson('/session/activity', ['activityAge' => 3601], $headers)
            ->assertUnprocessable()->assertJsonValidationErrors('activityAge');
        $this->getJson('/session/activity', $headers)->assertOk()->assertJsonPath('expiresAt', $initial['expiresAt'] + 10);
    }

    public function test_expired_session_is_detected_before_csrf_but_valid_session_still_requires_csrf(): void
    {
        $initial = $this->authenticated();
        $headers = [IdleSession::HEADER => $initial['token']];
        $this->enforceCsrf();
        $this->postJson('/session/activity', [], $headers)->assertStatus(419);
        $this->getJson('/session/activity')->assertOk()->assertJsonPath('expiresAt', $initial['expiresAt']);
        $this->travel(3600)->seconds();
        $this->post('/visitor/confirm', [], ['X-Inertia' => 'true', IdleSession::HEADER => $initial['token']])
            ->assertStatus(409)->assertHeader('X-Inertia-Location', '/visitor/login?reason=idle')->assertHeader(IdleSession::EXPIRED_HEADER, 'idle');
        $this->assertGuest();
    }

    public function test_a_stale_tab_cannot_modify_or_invalidate_a_new_login(): void
    {
        $initial = $this->authenticated();
        $request = request();
        $request->session()->migrate(true);
        app(IdleSession::class)->begin($request);
        $next = $this->getJson('/session/activity')->assertOk()->json();
        $this->assertNotSame($initial['token'], $next['token']);
        $this->postJson('/session/activity', [], [IdleSession::HEADER => $initial['token']])
            ->assertUnauthorized()->assertHeader(IdleSession::EXPIRED_HEADER, 'ended');
        $this->assertAuthenticated();
        $this->getJson('/session/activity', [IdleSession::HEADER => $next['token']])->assertOk()->assertJsonPath('expiresAt', $next['expiresAt']);
    }

    public function test_expired_visitor_navigation_redirects_to_the_visitor_login(): void
    {
        $this->authenticated();
        $this->travel(60)->minutes();
        $this->get('/visitor/app')->assertRedirect(route('visitor.login', ['reason' => 'idle']));
        $this->get('/visitor/login?reason=idle')->assertOk()->assertViewHas('boot', fn (array $boot) => $boot['sessionExpired'] === true && $boot['login'] === true);
    }
}
