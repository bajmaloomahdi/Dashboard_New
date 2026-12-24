<?php

namespace Tests\Concerns;

use Illuminate\Support\Str;

trait CreatesCrmRelatedPerson
{
    use CreatesCrmTitle;

    protected function createCrmRelatedPerson(int $partyId): int
    {
        $personId = (int) $this->postJson('/crm/persons', [
            'titleId' => $this->crmTitleId(),
            'lastName' => 'فرد آزمون ' . Str::uuid(),
        ])->assertOk()->json('personId');
        $this->postJson('/crm/relations', ['partyId' => $partyId, 'personId' => $personId])->assertOk();

        return $personId;
    }
}
