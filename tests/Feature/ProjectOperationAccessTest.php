<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Inertia\Testing\AssertableInertia as Assert;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class ProjectOperationAccessTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_project_grid_hides_completed_and_stopped_projects_until_requested(): void
    {
        $owner = User::findOrFail($this->createUserWithoutRoles());
        $outsider = User::findOrFail($this->createUserWithoutRoles());
        $prefix = 'Grid '.bin2hex(random_bytes(6));

        foreach ([$owner->getKey() => [2, 3, 4, 5], $outsider->getKey() => [3]] as $ownerId => $statuses) {
            $this->actingAs(User::findOrFail($ownerId));
            foreach ($statuses as $status) {
                $this->post('/projects', [
                    'ProjectTitle' => "$prefix $ownerId $status",
                    'ProjectStatusID' => $status,
                    'ResponsibleUserID' => $ownerId,
                ])->assertRedirect()->assertSessionHasNoErrors();
            }
        }

        $this->actingAs($owner);
        $grid = '/projects?'.http_build_query(['view' => 'grid', 'search' => $prefix]);
        $this->get($grid)->assertInertia(fn (Assert $page) => $page
            ->component('Projects/Index')
            ->where('filters.show_closed', false)
            ->has('projects', 2)
            ->where('projects.0.ProjectStatusID', fn ($status) => (int) $status === 5)
            ->where('projects.1.ProjectStatusID', fn ($status) => (int) $status === 2));
        $this->get($grid.'&show_closed=1')->assertInertia(fn (Assert $page) => $page
            ->where('filters.show_closed', true)
            ->has('projects', 4));
        $this->get($grid.'&project_status_id=3')->assertInertia(fn (Assert $page) => $page->has('projects', 0));
        $this->get($grid.'&project_status_id=3&show_closed=1')->assertInertia(fn (Assert $page) => $page->has('projects', 1));
        $this->get($grid.'&show_closed=0')->assertInertia(fn (Assert $page) => $page->has('projects', 2));
        $this->get('/projects?'.http_build_query(['search' => $prefix]))->assertInertia(fn (Assert $page) => $page
            ->where('filters.view', 'cards')
            ->has('projects', 4));
    }

    public function test_project_without_a_deadline_can_be_edited_and_activation_respects_project_scope(): void
    {
        $owner = User::findOrFail($this->createUserWithoutRoles());
        $outsider = User::findOrFail($this->createUserWithoutRoles());
        $title = 'پروژهٔ آزمون '.bin2hex(random_bytes(6));

        $this->actingAs($owner)->post('/projects', [
            'ProjectTitle' => $title,
            'ProjectStatusID' => 1,
            'ResponsibleUserID' => $owner->getKey(),
        ])->assertRedirect();
        $project = DB::table('Projects')->where('ProjectTitle', $title)->sole();

        $this->actingAs($outsider)->post('/projects/'.$project->ProjectID.'/toggle')->assertNotFound();
        $this->assertDatabaseHas('Projects', ['ProjectID' => $project->ProjectID, 'IsActive' => 1]);

        $this->actingAs($owner)->put('/projects/'.$project->ProjectID, [
            'ProjectTitle' => $title.' ویرایش',
            'ProjectStatusID' => 1,
        ])->assertRedirect()->assertSessionHasNoErrors();
        $this->assertDatabaseHas('Projects', ['ProjectID' => $project->ProjectID, 'ProjectTitle' => $title.' ویرایش']);

        $this->post('/projects/'.$project->ProjectID.'/toggle')->assertRedirect()->assertSessionHas('success');
        $this->assertDatabaseHas('Projects', ['ProjectID' => $project->ProjectID, 'IsActive' => 0]);
    }

    public function test_edit_keeps_project_and_existing_deadline_in_sync(): void
    {
        $owner = User::findOrFail($this->createUserWithoutRoles());
        $title = 'پروژهٔ دارای موعد '.bin2hex(random_bytes(6));
        $this->actingAs($owner)->post('/projects', [
            'ProjectTitle' => $title,
            'ProjectStatusID' => 1,
            'ResponsibleUserID' => $owner->getKey(),
            'PlannedEndDate' => '2099-06-11',
        ])->assertRedirect()->assertSessionHasNoErrors();
        $projectId = DB::table('Projects')->where('ProjectTitle', $title)->soleValue('ProjectID');
        $eventId = DB::table('ProjectDeadlineEvents')->where('ProjectID', $projectId)->soleValue('EventID');
        $this->assertDatabaseHas('CalendarEventLinks', [
            'EventID' => $eventId, 'LinkType' => 'PROJECT', 'EntityID' => $projectId, 'IsActive' => 1,
        ]);
        $this->assertDatabaseMissing('CalendarEventLinks', ['EventID' => $eventId, 'LinkType' => 'PARTY']);

        $this->put('/projects/'.$projectId, [
            'ProjectTitle' => $title, 'ProjectStatusID' => 1, 'PlannedEndDate' => '2099-06-12',
        ])->assertRedirect()->assertSessionHasNoErrors();
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $eventId, 'StartDateTime' => '2099-06-12 13:00:00']);

        $this->put('/projects/'.$projectId, [
            'ProjectTitle' => $title, 'ProjectStatusID' => 1, 'PlannedEndDate' => null,
        ])->assertRedirect()->assertSessionHasErrors('PlannedEndDate');
        $this->assertDatabaseHas('Projects', ['ProjectID' => $projectId, 'PlannedEndDate' => '2099-06-12']);
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $eventId, 'StartDateTime' => '2099-06-12 13:00:00']);
    }
}
