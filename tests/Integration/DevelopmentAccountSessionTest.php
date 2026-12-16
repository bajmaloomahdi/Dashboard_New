<?php

namespace Tests\Integration;

use App\Models\User;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Route;
use Illuminate\Support\Str;
use Illuminate\Testing\TestResponse;
use Inertia\Testing\AssertableInertia;
use Tests\TestCase;

final class DevelopmentAccountSessionTest extends TestCase
{
    public function test_existing_login_is_rejected_after_account_is_disabled(): void
    {
        $this->withTemporaryAccount(function (int $id, string $username, string $password): void {
            $this->signIn($username, $password);
            $this->get('/account-session-check')->assertNoContent();

            $status = DB::selectOne('EXEC dbo.sp_ToggleUserActive @UserID=?, @ModifyUser=NULL', [$id]);
            $this->assertSame(1, (int) $status->Success);
            $this->assertSame(0, (int) $status->NewStatus);
            Auth::forgetGuards();

            $this->get('/projects')->assertRedirect(route('login'));
            $this->assertGuest();
        });
    }

    public function test_existing_login_cannot_post_when_account_becomes_locked(): void
    {
        $this->withTemporaryAccount(function (int $id, string $username, string $password): void {
            $this->signIn($username, $password);
            for ($attempt = 0; $attempt < 5; $attempt++) {
                DB::statement('EXEC dbo.sp_UpdateLoginStatus @UserID=?, @Success=0', [$id]);
            }
            $this->assertTrue(User::findOrFail($id)->IsLocked);
            Auth::forgetGuards();

            $this->postJson('/visitor/confirm', [])->assertUnauthorized();
            $this->assertGuest();
        });
    }

    public function test_reset_issues_a_unique_temporary_password_and_revokes_old_sessions(): void
    {
        $this->withTemporaryAccount(function (int $id, string $username, string $password): void {
            $firstSession = $this->signIn($username, $password);
            $secondSession = $this->signIn($username, $password);
            $this->assertNotSame($firstSession, $secondSession);
            $path = "/users/{$id}/reset-password";
            $this->postJson($path)->assertForbidden();
            $this->assertSame(0, User::findOrFail($id)->SessionVersion);

            $adminName = 'AUDIT_RESET_'.bin2hex(random_bytes(6));
            $adminPassword = bin2hex(random_bytes(16));
            $adminId = $this->createAccount($adminName, $adminPassword);
            $role = DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@Description=NULL,@CreateUser=?',
                [$adminName, $adminId]);
            $this->assertSame(1, (int) $role->Success);
            $menu = DB::table('Menu')->whereRaw("TRIM('/' FROM Url) = ?", ['users'])
                ->where('IsActive', 1)->where('IsVisible', 1)->value('MenuID');
            $this->assertNotNull($menu);
            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=?',
                [$role->RoleID, (string) $menu, $adminId])->Success);
            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRoleUsers @RoleID=?,@UserIDs=?,@ModifyUser=?',
                [$role->RoleID, (string) $adminId, $adminId])->Success);
            $this->assertContains('/users', array_column(DB::select('EXEC dbo.sp_GetUserMenus @UserID=?', [$adminId]), 'Url'));

            $adminSession = $this->signIn($adminName, $adminPassword);
            $this->useSession($adminSession);
            $this->post($path)->assertStatus(406);
            $this->assertSame(0, User::findOrFail($id)->SessionVersion);
            $this->useSession($adminSession);
            $oldTemporary = $this->postJson($path)->assertOk()->json('temporaryPassword');
            $oldHash = User::findOrFail($id)->PasswordHash;
            $this->useSession($adminSession);
            $reset = $this->postJson($path)->assertOk()->assertSessionMissing('temporaryPassword');
            $this->assertStringContainsString('no-store', $reset->headers->get('Cache-Control'));
            $temporary = $reset->json('temporaryPassword');
            $this->assertTrue(is_string($temporary) && strlen($temporary) === 32);
            $this->assertTrue($temporary !== $oldTemporary);
            $target = User::findOrFail($id);
            $this->assertTrue($target->MustChangePassword);
            $this->assertSame(2, $target->SessionVersion);
            $this->assertTrue(Hash::check($temporary, $target->PasswordHash));
            $this->assertFalse(Hash::check($oldTemporary, $target->PasswordHash));

            $this->useSession($firstSession);
            $this->get('/projects')->assertRedirect(route('login'));
            $this->useSession($secondSession);
            $this->postJson('/visitor/confirm', [])->assertUnauthorized();

            $staleChange = DB::selectOne('EXEC dbo.sp_ChangeUserPassword @UserID=?, @NewPasswordHash=?,
                @ModifyUser=?, @ExpectedPasswordHash=?', [$id, Hash::make($password), $id, $oldHash]);
            $this->assertSame(0, (int) $staleChange->Success);

            $firstRestrictedSession = $this->signIn($username, $temporary, mustChange: true);
            $secondRestrictedSession = $this->signIn($username, $temporary, mustChange: true, visitor: true);
            $this->useSession($secondRestrictedSession);
            $this->get('/projects')->assertRedirect(route('profile.change-password'), 303);
            $this->postJson('/visitor/confirm', [])->assertForbidden()
                ->assertJsonPath('code', 'PASSWORD_CHANGE_REQUIRED');
            $this->get('/change-password')->assertOk()->assertInertia(fn (AssertableInertia $page) => $page
                ->component('Profile/ChangePassword')->where('required', true)->where('menus', [])->where('auth.user', null));

            $permanent = bin2hex(random_bytes(16));
            $this->useSession($secondRestrictedSession);
            $changed = $this->post('/change-password', [
                'current_password' => $temporary, 'new_password' => $permanent, 'confirm_password' => $permanent,
            ])->assertRedirect(route('visitor.app'));
            $updatedSession = $this->sessionCookie($changed);
            $this->assertNotSame($secondRestrictedSession, $updatedSession);
            $this->assertFalse(User::findOrFail($id)->MustChangePassword);
            $this->assertSame(3, User::findOrFail($id)->SessionVersion);

            $this->useSession($firstRestrictedSession);
            $this->getJson('/account-session-check')->assertUnauthorized();
            $this->useSession($updatedSession);
            $this->get('/account-session-check')->assertNoContent();

            $this->useSession(Str::random(40));
            $this->post('/login', ['UserName' => $username, 'Password' => $temporary])->assertSessionHasErrors('UserName');
            $this->signIn($username, $permanent);
            $this->get('/account-session-check')->assertNoContent();
        });
    }

    private function withTemporaryAccount(callable $test): void
    {
        $this->assertSame('192.168.100.11', DB::connection()->getConfig('host'));
        $this->assertSame('Dashboard_DB', DB::connection()->getDatabaseName());
        config(['session.driver' => 'array']);
        Route::get('/account-session-check', fn () => response()->noContent())->middleware(['web', 'auth']);
        $username = 'AUDIT_SESSION_'.bin2hex(random_bytes(6));
        $password = bin2hex(random_bytes(16));

        DB::beginTransaction();
        try {
            $test($this->createAccount($username, $password), $username, $password);
        } finally {
            DB::rollBack();
        }

        $this->assertFalse(User::where('UserName', $username)->exists());
    }

    private function createAccount(string $username, string $password): int
    {
        $row = DB::selectOne('EXEC dbo.sp_InsertUser @UserName=?, @PasswordHash=?, @FirstName=NULL,
            @LastName=NULL, @Email=NULL, @Mobile=NULL, @Description=NULL, @CreateUser=NULL',
            [$username, Hash::make($password)]);
        $this->assertSame(1, (int) $row->Success);

        return (int) $row->UserID;
    }

    private function signIn(string $username, string $password, bool $mustChange = false, bool $visitor = false): string
    {
        $this->useSession(Str::random(40));
        $destination = $mustChange ? 'profile.change-password' : ($visitor ? 'visitor.app' : 'dashboard');
        $response = $this->post($visitor ? '/visitor/login' : '/login', ['UserName' => $username, 'Password' => $password])
            ->assertRedirect(route($destination));
        $session = $this->sessionCookie($response);
        $this->useSession($session);

        return $session;
    }

    private function sessionCookie(TestResponse $response): string
    {
        $cookie = $response->getCookie(config('session.cookie'));
        $this->assertNotNull($cookie);

        return $cookie->getValue();
    }

    private function useSession(string $sessionId): void
    {
        app('session')->driver()->flush();
        $this->withCredentials()->withCookie(config('session.cookie'), $sessionId);
        Auth::forgetGuards();
    }
}
