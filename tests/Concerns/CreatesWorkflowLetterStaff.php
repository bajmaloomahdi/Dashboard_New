<?php

namespace Tests\Concerns;

use Illuminate\Support\Facades\DB;

trait CreatesWorkflowLetterStaff
{
    private int $starterId;
    private int $managerId;
    private int $secondaryId;
    private int $otherId;

    private function createWorkflowLetterStaff(): void
    {
        $this->starterId = $this->createLetterTestUser('Starter');
        $this->managerId = $this->createLetterTestUser('Manager');
        $this->secondaryId = $this->createLetterTestUser('Reviewer');
        $this->otherId = $this->createLetterTestUser('Recipient');

        $key = 'WF' . bin2hex(random_bytes(5));
        $unitId = (int) DB::selectOne(
            'INSERT dbo.OrganizationalUnits(UnitCode,UnitName,IsActive) OUTPUT inserted.UnitID VALUES(?,?,1)',
            [$key, $key],
        )->UnitID;
        $managerPositionId = (int) DB::selectOne(
            'INSERT dbo.Positions(PositionCode,PositionName,UnitID,IsActive,IsUnitManager)
             OUTPUT inserted.PositionID VALUES(?,?,?,1,1)',
            [$key . 'M', 'Test manager', $unitId],
        )->PositionID;
        $starterPositionId = (int) DB::selectOne(
            'INSERT dbo.Positions(PositionCode,PositionName,UnitID,ParentPositionID,IsActive,IsUnitManager)
             OUTPUT inserted.PositionID VALUES(?,?,?,?,1,0)',
            [$key . 'S', 'Test starter', $unitId, $managerPositionId],
        )->PositionID;
        DB::insert(
            'INSERT dbo.UserPositions(UserID,UnitID,PositionID,IsActive) VALUES(?,?,?,1),(?,?,?,1)',
            [$this->starterId, $unitId, $starterPositionId, $this->managerId, $unitId, $managerPositionId],
        );
    }

    private function createLetterTestUser(string $name): int
    {
        $key = 'WF' . bin2hex(random_bytes(5));
        $id = (int) DB::selectOne(
            'INSERT dbo.Users(UserCode,UserName,PasswordHash,FirstName,LastName,IsActive)
             OUTPUT inserted.UserID VALUES(?,?,?,?,?,1)',
            [$key, $key, 'disabled-fixture-login', $name, 'Workflow test'],
        )->UserID;
        DB::insert(
            'INSERT dbo.UserRoles(UserID,RoleID)
             SELECT ?,RoleID FROM dbo.UserRoles WHERE UserID=2 AND IsActive=1',
            [$id],
        );

        return $id;
    }
}
