<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class ManagementMenuAccessTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_management_pages_and_actions_require_their_menu_grant(): void
    {
        $user = User::findOrFail($this->createUserWithoutRoles());
        $this->actingAs($user);

        foreach ([
            '/users', '/roles', '/menus', '/master-parameters', '/organizational-units',
            '/positions', '/message-types', '/message-statuses', '/msg-priorities', '/company',
        ] as $route) {
            $this->get($route)->assertForbidden();
            $this->postJson($route, [])->assertForbidden();
        }

        $this->getJson('/users/crm-options')->assertForbidden();
        $this->getJson('/menus/parent-options')->assertForbidden();
        $inertia = ['X-Inertia' => 'true'];
        $this->post('/users', [], $inertia)->assertForbidden()->assertHeader('X-Raga-Form-Forbidden', '1');
        $this->get('/users')->assertForbidden()->assertHeaderMissing('X-Raga-Form-Forbidden');

        $id = $user->getKey();
        foreach (["/users/{$id}/roles", "/users/{$id}/positions", "/roles/{$id}/permissions"] as $route) {
            $this->get($route)->assertForbidden();
        }
        $this->postJson("/users/{$id}/reset-password", [])->assertForbidden();
        $this->postJson("/roles/{$id}/permissions", [])->assertForbidden();
    }
}
