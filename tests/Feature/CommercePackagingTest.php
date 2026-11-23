<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Inertia\Testing\AssertableInertia as Assert;
use Tests\TestCase;

class CommercePackagingTest extends TestCase
{
    public function test_guest_is_redirected_to_login(): void
    {
        $this->get('/commerce/packaging')->assertRedirect(route('login'));
    }

    public function test_user_without_submenu_access_cannot_open_the_page(): void
    {
        $this->signInWithMenus([(object) ['MenuTitle' => 'بازرگانی و فروش', 'Url' => null]]);

        $this->get('/commerce/packaging')->assertForbidden();
    }

    public function test_authorized_user_receives_the_page_and_both_menu_items(): void
    {
        $this->signInWithMenus([
            (object) ['MenuID' => 101, 'ParentID' => null, 'MenuTitle' => 'بازرگانی و فروش', 'Url' => null],
            (object) ['MenuID' => 102, 'ParentID' => 101, 'MenuTitle' => 'تعریف بسته‌بندی', 'Url' => '/commerce/packaging'],
        ]);
        DB::shouldReceive('select')->with('EXEC sp_GetCompany')->andReturn([]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetPackagingTypes')->andReturn([]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetPackagingTemplates')->andReturn([]);
        DB::shouldReceive('select')->with('EXEC dbo.sp_GetUserNotifications @UserID = ?', [41])->andReturn([]);

        $this->get('/commerce/packaging')->assertOk()->assertInertia(fn (Assert $page) => $page
            ->component('Commerce/Packaging')
            ->has('packagingTypes', 0)
            ->where('menus.0.MenuTitle', 'بازرگانی و فروش')
            ->where('menus.1.MenuTitle', 'تعریف بسته‌بندی')
            ->where('menus.1.ParentID', 101));
    }

    public function test_save_requires_submenu_access(): void
    {
        $this->signInWithMenus([]);
        $this->postJson('/commerce/packaging', ['name' => 'کارتن', 'isActive' => true])->assertForbidden();
        $this->putJson('/commerce/packaging/1', ['name' => 'کارتن', 'isActive' => false])->assertForbidden();
        $this->postJson('/commerce/packaging/templates', [])->assertForbidden();
        $this->patchJson('/commerce/packaging/templates/1', ['isActive' => false])->assertForbidden();
    }

    public function test_template_save_binds_levels_and_rejects_invalid_factors(): void
    {
        $this->signInWithMenus([(object) ['Url' => '/commerce/packaging']]);
        $payload = ['name' => 'کارتن', 'isActive' => true, 'levels' => [['packagingTypeId' => 2, 'factor' => 0]]];
        $this->postJson('/commerce/packaging/templates', $payload)->assertUnprocessable();
        $payload['levels'][0]['factor'] = 24;
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SavePackagingTemplate ?, ?, ?, ?, ?',
            [null, 'کارتن', 1, '[{"packagingTypeId":2,"factor":24}]', 41])->andReturnTrue();
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetPackagingTemplates')->andReturn([]);
        $this->postJson('/commerce/packaging/templates', $payload)->assertOk();
    }

    private function signInWithMenus(array $menus): void
    {
        $user = new User;
        $user->UserID = 41;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserMenus @UserID = ?', [41])->andReturn($menus);
    }
}
