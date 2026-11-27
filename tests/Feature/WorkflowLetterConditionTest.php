<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\Workflow\ConditionFieldService;
use App\Services\Workflow\Exceptions\WorkflowValidationException;
use App\Services\Workflow\Support\WorkflowStore;
use App\Services\Workflow\WorkflowDefinitionService;
use App\Services\Workflow\WorkflowEngine;
use App\Services\Workflow\WorkflowQueryService;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesWorkflowLetterStaff;
use Tests\TestCase;

/**
 * نامهٔ فرایندی وقتی مسیرِ START تا اولین Task از CONDITION عبور می‌کند — «مساعده»محور،
 * ولی کاملاً Generic (هیچ Code/DefinitionID خاصی Hard-code نشده؛ فقط از AssigneeType=USER
 * و یک ConditionFieldِ عمومیِ AMOUNT استفاده می‌شود که هر Definitionی می‌تواند داشته باشد).
 *
 * تضمین‌هایِ اصلی: وجودِ CONDITION دیگر Blockِ Submit نیست؛ دقیقاً یک Message برایِ کلِ
 * Instance؛ گیرنده فقط در سرور و فقط بعدِ ارزیابیِ واقعیِ CONDITION تعیین می‌شود؛ شکستِ هر
 * بخش (Context/Condition/Assignment/Adopt) کلِ Start را Rollback می‌کند؛ مسیرهایِ بدونِ
 * CONDITION دقیقاً همان رفتارِ قبلی را دارند.
 */
class WorkflowLetterConditionTest extends TestCase
{
    use CreatesWorkflowLetterStaff, DatabaseTransactions;


    private WorkflowDefinitionService $defs;
    private WorkflowEngine $engine;
    private WorkflowQueryService $query;
    private WorkflowStore $store;
    private ConditionFieldService $conditionFields;

    protected function setUp(): void
    {
        parent::setUp();
        $this->createWorkflowLetterStaff();
        $this->defs = $this->app->make(WorkflowDefinitionService::class);
        $this->engine = $this->app->make(WorkflowEngine::class);
        $this->query = $this->app->make(WorkflowQueryService::class);
        $this->store = $this->app->make(WorkflowStore::class);
        $this->conditionFields = $this->app->make(ConditionFieldService::class);
    }

    private function as(int $userId): self
    {
        $this->actingAs(User::find($userId));

        return $this;
    }

    private function ensureAmountField(): void
    {
        if (collect($this->conditionFields->list(includeInactive: true))->firstWhere('Code', 'AMOUNT') === null) {
            // Code خودکار ساخته می‌شود (ورودیِ code نادیده گرفته می‌شود)؛ عنوانِ فارسی → latinName لازم است.
            $this->conditionFields->save([
                'latinName' => 'AMOUNT', 'displayName' => 'مبلغ',
                'dataType' => 'DECIMAL', 'sourceType' => 'START_CONTEXT', 'sourceKey' => 'amount',
            ], $this->starterId);
        }
    }

    private function amountRule(string $operator, string $value): array
    {
        return [
            'version' => 1, 'type' => 'GROUP', 'logic' => 'AND',
            'children' => [
                ['type' => 'CONDITION', 'field' => 'AMOUNT', 'operator' => $operator, 'value' => ['kind' => 'CONSTANT', 'data' => $value]],
            ],
        ];
    }

    private function newCode(string $prefix): string
    {
        return $prefix . '_' . strtoupper(bin2hex(random_bytes(4)));
    }

    private function messagesCount(): int
    {
        return (int) DB::selectOne('SELECT COUNT(*) c FROM Messages')->c;
    }

    /* ==================== Test A — بدونِ CONDITION، رفتارِ فعلی حفظ می‌شود ==================== */

    public function test_a_no_condition_behaves_exactly_as_before(): void
    {
        $code = $this->newCode('COND_A');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'TASK', 'name' => 'تأیید', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 1],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 2],
            ],
            'actions' => [['stepCode' => 'TASK', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0]],
            'assignments' => [['stepCode' => 'TASK', 'assigneeType' => 'DIRECT_MANAGER']],
            'transitions' => [
                ['code' => 'T1', 'fromStepCode' => 'START', 'toStepCode' => 'TASK', 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $preview = $this->engine->previewAssignment($definitionId, $this->starterId);
        $this->assertTrue($preview['resolved']);
        $this->assertNull($preview['reason']);
        $this->assertSame([$this->managerId], array_column($preview['users'], 'userId'), 'گیرنده باید همان لحظهٔ Preview (بدونِ CONDITION) مشخص باشد.');

        $before = $this->messagesCount();
        $result = $this->engine->startWithNewTaskMessage($definitionId, $this->starterId, 'درخواست تست A');
        $this->assertSame(1, $this->messagesCount() - $before);
        $this->assertSame('RUNNING', $result->instanceStatus);

        $messageId = $result->createdMessageIds[0];
        $to = array_map(fn ($r) => (int) $r->ToUserID, DB::select('SELECT ToUserID FROM MessageDetails WHERE MessageID = ?', [$messageId]));
        $this->assertSame([$this->managerId], $to);
    }

    /* ==================== Test B — START → CONDITION → USER_TASK ==================== */

    public function test_b_condition_then_task_creates_one_message_and_adopts_real_task(): void
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_B');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND', 'name' => 'شرط', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                ['code' => 'TASK', 'name' => 'تأیید مدیر', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 2],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 3],
            ],
            'actions' => [['stepCode' => 'TASK', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0]],
            'assignments' => [['stepCode' => 'TASK', 'assigneeType' => 'DIRECT_MANAGER']],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND', 'isDefault' => true],
                ['code' => 'T1', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK', 'priority' => 10, 'ruleJson' => $this->amountRule('GT', '1000')],
                // «else» — هر CONDITION الزاماً یک گذارِ پیش‌فرض می‌خواهد (طبقِ Publish Validation)؛
                // اینجا صرفاً برایِ برآوردنِ همین الزام، به همان مقصد اشاره می‌کند.
                ['code' => 'T1_ELSE', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK', 'priority' => 999, 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        // Preview نباید مسدود کند؛ فقط می‌گوید بعداً مشخص می‌شود
        $preview = $this->engine->previewAssignment($definitionId, $this->starterId);
        $this->assertFalse($preview['resolved']);
        $this->assertSame('CONDITION', $preview['reason']);

        $before = $this->messagesCount();
        $result = $this->engine->startWithNewTaskMessage(
            $definitionId, $this->starterId, 'درخواست مساعده', formValues: ['amount' => '5000']
        );

        $this->assertSame(1, $this->messagesCount() - $before, 'دقیقاً یک Message — نه برایِ Adoptِ اولیه، نه برایِ Taskِ واقعی.');
        $this->assertSame('RUNNING', $result->instanceStatus);
        $this->assertCount(1, $result->createdMessageIds);

        $messageId = $result->createdMessageIds[0];
        $to = array_map(fn ($r) => (int) $r->ToUserID, DB::select('SELECT ToUserID FROM MessageDetails WHERE MessageID = ?', [$messageId]));
        $this->assertSame([$this->managerId], $to, 'گیرندهٔ واقعیِ Task (بعدِ CONDITION) باید مدیرِ مستقیم باشد.');

        $msg = DB::selectOne('SELECT SenderUserID FROM Messages WHERE MessageID = ?', [$messageId]);
        $this->assertSame($this->starterId, (int) $msg->SenderUserID);

        $si = DB::selectOne('SELECT StepInstanceID, StepCode FROM WorkflowStepInstances WHERE MessageID = ?', [$messageId]);
        $this->assertSame('TASK', $si->StepCode);
    }

    /* ==================== Test C — چند CONDITION پشتِ‌سرِهم ==================== */

    public function test_c_multiple_conditions_in_a_row_are_traversed_generically(): void
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_C');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND1', 'name' => 'شرطِ ۱', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                ['code' => 'COND2', 'name' => 'شرطِ ۲', 'stepType' => 'CONDITION', 'sortOrder' => 2],
                ['code' => 'TASK', 'name' => 'تأیید', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 3],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 4],
            ],
            'actions' => [['stepCode' => 'TASK', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0]],
            'assignments' => [['stepCode' => 'TASK', 'assigneeType' => 'DIRECT_MANAGER']],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND1', 'isDefault' => true],
                ['code' => 'T1', 'fromStepCode' => 'COND1', 'toStepCode' => 'COND2', 'priority' => 10, 'ruleJson' => $this->amountRule('GT', '100')],
                ['code' => 'T1_ELSE', 'fromStepCode' => 'COND1', 'toStepCode' => 'COND2', 'priority' => 999, 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'COND2', 'toStepCode' => 'TASK', 'priority' => 10, 'ruleJson' => $this->amountRule('LT', '999999')],
                ['code' => 'T2_ELSE', 'fromStepCode' => 'COND2', 'toStepCode' => 'TASK', 'priority' => 999, 'isDefault' => true],
                ['code' => 'T3', 'fromStepCode' => 'TASK', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $before = $this->messagesCount();
        $result = $this->engine->startWithNewTaskMessage(
            $definitionId, $this->starterId, 'درخواست تست C', formValues: ['amount' => '5000']
        );
        $this->assertSame(1, $this->messagesCount() - $before);
        $this->assertSame('RUNNING', $result->instanceStatus);

        $steps = collect($this->query->instance($result->instanceId)['steps'])->pluck('StepCode')->all();
        $this->assertContains('COND1', $steps);
        $this->assertContains('COND2', $steps);
        $this->assertContains('TASK', $steps);
    }

    /* ==================== Test D/E — دو مسیرِ متفاوتِ CONDITION، هرکدام Assignmentِ خودش ==================== */

    private function publishTwoBranchDefinition(): int
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_DE');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND', 'name' => 'شرط', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                ['code' => 'TASK_HIGH', 'name' => 'تأییدِ ارشد', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 2],
                ['code' => 'TASK_LOW', 'name' => 'تأییدِ ساده', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 3],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 4],
            ],
            'actions' => [
                ['stepCode' => 'TASK_HIGH', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0],
                ['stepCode' => 'TASK_LOW', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0],
            ],
            'assignments' => [
                ['stepCode' => 'TASK_HIGH', 'assigneeType' => 'USER', 'refId' => $this->secondaryId],
                ['stepCode' => 'TASK_LOW', 'assigneeType' => 'USER', 'refId' => $this->otherId],
            ],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND', 'isDefault' => true],
                ['code' => 'T_HIGH', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK_HIGH', 'priority' => 10, 'ruleJson' => $this->amountRule('GT', '1000')],
                ['code' => 'T_LOW', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK_LOW', 'priority' => 999, 'isDefault' => true],
                ['code' => 'T_END_HIGH', 'fromStepCode' => 'TASK_HIGH', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
                ['code' => 'T_END_LOW', 'fromStepCode' => 'TASK_LOW', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        return $definitionId;
    }

    public function test_d_condition_routes_to_branch_a_with_its_own_assignment(): void
    {
        $definitionId = $this->publishTwoBranchDefinition();
        $result = $this->engine->startWithNewTaskMessage(
            $definitionId, $this->starterId, 'مبلغِ بالا', formValues: ['amount' => '5000']
        );
        $messageId = $result->createdMessageIds[0];
        $si = DB::selectOne('SELECT StepCode FROM WorkflowStepInstances WHERE MessageID = ?', [$messageId]);
        $this->assertSame('TASK_HIGH', $si->StepCode);
        $to = array_map(fn ($r) => (int) $r->ToUserID, DB::select('SELECT ToUserID FROM MessageDetails WHERE MessageID = ?', [$messageId]));
        $this->assertSame([$this->secondaryId], $to);
    }

    public function test_e_condition_routes_to_branch_b_with_its_own_assignment(): void
    {
        $definitionId = $this->publishTwoBranchDefinition();
        $result = $this->engine->startWithNewTaskMessage(
            $definitionId, $this->starterId, 'مبلغِ پایین', formValues: ['amount' => '10']
        );
        $messageId = $result->createdMessageIds[0];
        $si = DB::selectOne('SELECT StepCode FROM WorkflowStepInstances WHERE MessageID = ?', [$messageId]);
        $this->assertSame('TASK_LOW', $si->StepCode);
        $to = array_map(fn ($r) => (int) $r->ToUserID, DB::select('SELECT ToUserID FROM MessageDetails WHERE MessageID = ?', [$messageId]));
        $this->assertSame([$this->otherId], $to);
    }

    /* ==================== Test F — Task مقصد Assignee ندارد → Fail کامل، Rollback ==================== */

    public function test_f_condition_then_unresolvable_assignment_fails_and_rolls_back_completely(): void
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_F');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND', 'name' => 'شرط', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                // Assigneeِ غیرِقابلِ‌حل: کاربرِ ۴ (محسن) هیچ DIRECT_MANAGERی ندارد (طبقِ دادهٔ
                // سازمانیِ واقعیِ همین محیط، بارها در این نشست بررسی شده).
                ['code' => 'TASK', 'name' => 'تأیید', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 2],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 3],
            ],
            'actions' => [['stepCode' => 'TASK', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0]],
            'assignments' => [['stepCode' => 'TASK', 'assigneeType' => 'DIRECT_MANAGER']],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND', 'isDefault' => true],
                ['code' => 'T1', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK', 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $beforeMessages = $this->messagesCount();
        $beforeInstances = (int) DB::selectOne('SELECT COUNT(*) c FROM WorkflowInstances')->c;

        // مهدی (STARTER) آغازگر است ولی Taskِ واقعی به‌جایِ DIRECT_MANAGERِ او با
        // DIRECT_MANAGERِ کاربرِ بدونِ مدیر (محسن) تلاش می‌کند — برایِ همین به‌عنوانِ آغازگر
        // از محسن استفاده می‌کنیم تا AssignmentResolver واقعاً چیزی پیدا نکند.
        $this->expectException(WorkflowValidationException::class);
        try {
            $this->engine->startWithNewTaskMessage(
                $definitionId, $this->managerId, 'درخواستِ بدونِ گیرنده', formValues: []
            );
        } finally {
            $this->assertSame($beforeMessages, $this->messagesCount(), 'هیچ Messageای — حتی ناقص — نباید باقی بماند.');
            $this->assertSame($beforeInstances, (int) DB::selectOne('SELECT COUNT(*) c FROM WorkflowInstances')->c, 'هیچ Instanceای نباید باقی بماند.');
        }
    }

    /* ==================== Test G — چند Assignee برایِ Stepِ مقصد، همان یک MessageID ==================== */

    public function test_g_multiple_assignees_on_destination_step_share_one_message(): void
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_G');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND', 'name' => 'شرط', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                ['code' => 'TASK', 'name' => 'کارشناسیِ مالی', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 2],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 3],
            ],
            'actions' => [['stepCode' => 'TASK', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0]],
            'assignments' => [
                ['stepCode' => 'TASK', 'assigneeType' => 'USER', 'refId' => $this->secondaryId],
                ['stepCode' => 'TASK', 'assigneeType' => 'USER', 'refId' => $this->otherId],
            ],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND', 'isDefault' => true],
                ['code' => 'T1', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK', 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $before = $this->messagesCount();
        $result = $this->engine->startWithNewTaskMessage($definitionId, $this->starterId, 'درخواستِ چندگیرنده');
        $this->assertSame(1, $this->messagesCount() - $before, 'چند Assignee = همچنان فقط یک Message.');

        $messageId = $result->createdMessageIds[0];
        $to = array_map(fn ($r) => (int) $r->ToUserID, DB::select('SELECT ToUserID FROM MessageDetails WHERE MessageID = ? ORDER BY ToUserID', [$messageId]));
        $this->assertSame([$this->secondaryId, $this->otherId], $to);
    }

    /* ==================== Test H — بدونِ CONDITION و بدونِ Assignee: Regressionِ رفتارِ قبلی ==================== */

    public function test_h_no_condition_and_no_assignee_still_fails_as_before(): void
    {
        $code = $this->newCode('COND_H');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'TASK', 'name' => 'تأیید', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 1],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 2],
            ],
            'actions' => [['stepCode' => 'TASK', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0]],
            'assignments' => [['stepCode' => 'TASK', 'assigneeType' => 'DIRECT_MANAGER']],
            'transitions' => [
                ['code' => 'T1', 'fromStepCode' => 'START', 'toStepCode' => 'TASK', 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $before = $this->messagesCount();
        $this->expectException(WorkflowValidationException::class);
        try {
            // محسن به‌عنوانِ آغازگر، بدونِ DIRECT_MANAGER
            $this->engine->startWithNewTaskMessage($definitionId, $this->managerId, 'بدونِ گیرنده');
        } finally {
            $this->assertSame($before, $this->messagesCount());
        }
    }

    /* ==================== Test I — Client نمی‌تواند گیرنده را دستکاری کند (سطحِ HTTP) ==================== */

    public function test_i_client_supplied_recipient_is_ignored_server_resolves_real_one(): void
    {
        $definitionId = $this->publishTwoBranchDefinition();

        // فرمِ نمونه نیازمندِ یک TemplateParameterِ FORM با SourceKey برابرِ amount است تا با
        // ConditionFieldِ AMOUNT (که همان SourceKey را دارد) هماهنگ باشد.
        $paramLatinName = $this->newCode('AMOUNT_FORM');
        $this->app->make(\App\Services\Workflow\TemplateParameterService::class)->save([
            'latinName' => $paramLatinName, 'caption' => 'مبلغ', 'sourceType' => 'FORM', 'sourceKey' => 'amount',
            'dataType' => 'DECIMAL', 'entityType' => 'MESSAGE',
        ], $this->starterId);

        $templateRes = $this->app->make(\App\Services\Workflow\LetterTemplateService::class)->save([
            'code' => $this->newCode('LT'), 'name' => 'قالبِ تست', 'entityType' => 'MESSAGE', 'definitionId' => $definitionId,
            'subjectTemplate' => 'درخواستِ مبلغ {{USER_FULL_NAME}}', 'bodyTemplate' => "مبلغِ درخواستی: {{{$paramLatinName}}}",
        ], $this->starterId);

        $before = $this->messagesCount();

        $res = $this->as($this->starterId)->postJson('/workflow/letters', [
            'definitionId' => $definitionId,
            'letterTemplateId' => (int) $templateRes->LetterTemplateID,
            'formValues' => ['amount' => '5000'],
            'msgPriorityID' => 1,
            // تلاشِ Clientِ فرضی برایِ دستکاریِ گیرنده — باید کاملاً نادیده گرفته شود
            'RecipientUserIDs' => [$this->otherId],
            'RecipientType' => 2,
            'SenderUserID' => $this->otherId,
        ]);

        $res->assertOk();
        $this->assertSame(1, $this->messagesCount() - $before);
        $messageId = (int) $res->json('messageId');

        $to = array_map(fn ($r) => (int) $r->ToUserID, DB::select('SELECT ToUserID FROM MessageDetails WHERE MessageID = ?', [$messageId]));
        $this->assertSame([$this->secondaryId], $to, 'گیرندهٔ واقعی باید نتیجهٔ CONDITION+AssignmentResolver باشد (علی)، نه چیزی که Client فرستاد (دمو).');
        $sender = (int) DB::selectOne('SELECT SenderUserID FROM Messages WHERE MessageID = ?', [$messageId])->SenderUserID;
        $this->assertSame($this->starterId, $sender, 'فرستنده باید همان آغازگرِ واقعی (مهدی) باشد، نه SenderUserIDِ جعلیِ ارسالی.');
    }

    /* ==================== Test J — یک Message برایِ کلِ Instance، حتی با دو Taskِ پشتِ‌سرِهم ==================== */

    public function test_j_one_message_per_instance_holds_with_condition_and_two_tasks(): void
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_J');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND', 'name' => 'شرط', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                ['code' => 'TASK1', 'name' => 'تأییدِ مدیر', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 2],
                ['code' => 'TASK2', 'name' => 'ثبتِ مالی', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 3],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 4],
            ],
            'actions' => [
                ['stepCode' => 'TASK1', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0],
                ['stepCode' => 'TASK2', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0],
            ],
            'assignments' => [
                ['stepCode' => 'TASK1', 'assigneeType' => 'DIRECT_MANAGER'],
                ['stepCode' => 'TASK2', 'assigneeType' => 'USER', 'refId' => $this->secondaryId],
            ],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND', 'isDefault' => true],
                ['code' => 'T1', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK1', 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK1', 'toStepCode' => 'TASK2', 'triggerActionCode' => 'APPROVE'],
                ['code' => 'T3', 'fromStepCode' => 'TASK2', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $before = $this->messagesCount();
        $result = $this->engine->startWithNewTaskMessage($definitionId, $this->starterId, 'درخواستِ مساعدهٔ دومرحله‌ای');
        $messageId = $result->createdMessageIds[0];

        // محسن (TASK1) تأیید می‌کند
        $this->engine->performAction(new \App\Services\Workflow\Dto\TaskActionRequest(
            messageId: $messageId, userId: $this->managerId, actionCode: 'APPROVE', comment: null,
        ));
        // علی (TASK2) تکمیل می‌کند
        $finalResult = $this->engine->performAction(new \App\Services\Workflow\Dto\TaskActionRequest(
            messageId: $messageId, userId: $this->secondaryId, actionCode: 'APPROVE', comment: null,
        ));

        $this->assertSame('COMPLETED', $finalResult->instanceStatus);
        $this->assertSame(1, $this->messagesCount() - $before, 'در کلِ عمرِ Instance (CONDITION + دو Task) فقط یک Message ساخته شده باشد.');

        $taskSteps = collect($this->query->instance($result->instanceId)['tasks']);
        $this->assertCount(2, $taskSteps);
        $this->assertTrue($taskSteps->every(fn ($t) => (int) $t->MessageID === $messageId));
    }

    /* ==================== Test K — گردشِ Sender: آغازگر → Actorِ Step۱ → Actorِ Step۲ ==================== */

    public function test_k_sender_chain_reflects_actual_actors_through_condition_path(): void
    {
        $this->ensureAmountField();
        $code = $this->newCode('COND_K');
        $def = $this->defs->save(['latinName' => $code, 'name' => 'ت', 'entityType' => 'MESSAGE'], $this->starterId);
        $definitionId = (int) $def->DefinitionID;
        $ver = $this->defs->createDraft($definitionId, $this->starterId);
        $this->defs->saveGraph((int) $ver->VersionID, [
            'steps' => [
                ['code' => 'START', 'name' => 'شروع', 'stepType' => 'START', 'sortOrder' => 0],
                ['code' => 'COND', 'name' => 'شرط', 'stepType' => 'CONDITION', 'sortOrder' => 1],
                ['code' => 'TASK1', 'name' => 'تأییدِ مدیر', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 2],
                ['code' => 'TASK2', 'name' => 'ثبتِ مالی', 'stepType' => 'APPROVAL', 'assignPolicy' => 'ANY', 'allowDelegation' => false, 'sortOrder' => 3],
                ['code' => 'END', 'name' => 'پایان', 'stepType' => 'END', 'sortOrder' => 4],
            ],
            'actions' => [
                ['stepCode' => 'TASK1', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0],
                ['stepCode' => 'TASK2', 'code' => 'APPROVE', 'kind' => 'APPROVE', 'label' => 'تأیید', 'sortOrder' => 0],
            ],
            'assignments' => [
                ['stepCode' => 'TASK1', 'assigneeType' => 'DIRECT_MANAGER'],
                ['stepCode' => 'TASK2', 'assigneeType' => 'USER', 'refId' => $this->secondaryId],
            ],
            'transitions' => [
                ['code' => 'T0', 'fromStepCode' => 'START', 'toStepCode' => 'COND', 'isDefault' => true],
                ['code' => 'T1', 'fromStepCode' => 'COND', 'toStepCode' => 'TASK1', 'isDefault' => true],
                ['code' => 'T2', 'fromStepCode' => 'TASK1', 'toStepCode' => 'TASK2', 'triggerActionCode' => 'APPROVE'],
                ['code' => 'T3', 'fromStepCode' => 'TASK2', 'toStepCode' => 'END', 'triggerActionCode' => 'APPROVE'],
            ],
        ], $this->starterId);
        $this->defs->publish((int) $ver->VersionID, $this->starterId);

        $result = $this->engine->startWithNewTaskMessage($definitionId, $this->starterId, 'درخواستِ گردش');
        $messageId = $result->createdMessageIds[0];

        $this->engine->performAction(new \App\Services\Workflow\Dto\TaskActionRequest(
            messageId: $messageId, userId: $this->managerId, actionCode: 'APPROVE', comment: null,
        ));
        $this->engine->performAction(new \App\Services\Workflow\Dto\TaskActionRequest(
            messageId: $messageId, userId: $this->secondaryId, actionCode: 'APPROVE', comment: null,
        ));

        $rows = collect(DB::select('EXEC sp_GetMessageDetailsList @MessageID = ?', [$messageId]))->sortBy('MessageDetailID')->values();
        $this->assertCount(2, $rows);
        $this->assertSame($this->starterId, (int) $rows[0]->FromUserID, 'ردیفِ اول: از آغازگر به Actorِ Step۱.');
        $this->assertSame($this->managerId, (int) $rows[0]->ToUserID);
        $this->assertSame($this->managerId, (int) $rows[1]->FromUserID, 'ردیفِ دوم: از Actorِ Step۱ به Actorِ Step۲.');
        $this->assertSame($this->secondaryId, (int) $rows[1]->ToUserID);
    }

    /* ==================== Test L — جداکنندهٔ سه‌رقمی در متنِ نامه؛ Context خام می‌ماند ==================== */

    /**
     * TemplateRenderer::castValue() از قبل مقدارِ INTEGER/DECIMALِ جایگزین‌شده در متنِ
     * نهاییِ نامه را با جداکنندهٔ سه‌رقمی برمی‌گرداند (formatThousands، کاملاً رشته‌ای —
     * بدونِ عبور از float). این تست آن رفتارِ موجود را در مسیرِ واقعیِ HTTP (/workflow/letters)
     * تأیید می‌کند و هم‌زمان تضمین می‌کند که ContextJsonِ همان Instance (که CONDITION Engine
     * از رویش می‌خواند) دقیقاً همان مقدارِ خامِ ارسالی می‌ماند — بدونِ کاما.
     */
    public function test_letter_body_formats_amount_with_thousands_separator_while_context_stays_raw(): void
    {
        $definitionId = $this->publishTwoBranchDefinition();

        $paramLatinName = $this->newCode('AMOUNT_FORM');
        $this->app->make(\App\Services\Workflow\TemplateParameterService::class)->save([
            'latinName' => $paramLatinName, 'caption' => 'مبلغ', 'sourceType' => 'FORM', 'sourceKey' => 'amount',
            'dataType' => 'DECIMAL', 'entityType' => 'MESSAGE',
        ], $this->starterId);

        $templateRes = $this->app->make(\App\Services\Workflow\LetterTemplateService::class)->save([
            'code' => $this->newCode('LT'), 'name' => 'قالبِ تست', 'entityType' => 'MESSAGE', 'definitionId' => $definitionId,
            'subjectTemplate' => 'درخواستِ مبلغ {{USER_FULL_NAME}}',
            'bodyTemplate' => "مبلغِ درخواستی: {{{$paramLatinName}}} ریال",
        ], $this->starterId);

        $rawAmount = '12500000.50';

        $res = $this->as($this->starterId)->postJson('/workflow/letters', [
            'definitionId' => $definitionId,
            'letterTemplateId' => (int) $templateRes->LetterTemplateID,
            'formValues' => ['amount' => $rawAmount],
            'msgPriorityID' => 1,
        ]);

        $res->assertOk();
        $messageId = (int) $res->json('messageId');
        $instanceId = (int) $res->json('instanceId');

        // ۱) متنِ نهاییِ نامه (در DB، نه فقط پاسخِ HTTP) باید با جداکنندهٔ سه‌رقمی باشد.
        $msg = DB::selectOne('SELECT MessageText, Subject FROM Messages WHERE MessageID = ?', [$messageId]);
        $this->assertStringContainsString('12,500,000.50', $msg->MessageText, 'مبلغ در متنِ ذخیره‌شدهٔ نامه باید با جداکنندهٔ سه‌رقمی نمایش یابد.');
        $this->assertStringNotContainsString($rawAmount, $msg->MessageText, 'متنِ خامِ بدونِ‌کاما نباید در نسخهٔ نهاییِ ذخیره‌شده باقی بماند.');

        // ۲) MessageID/InstanceID (شناسه‌هایِ همین رکورد) هرگز نباید با جداکننده ظاهر شوند.
        $this->assertStringNotContainsString(number_format($messageId), $msg->MessageText);

        // ۳) ContextJsonِ همان Instance — چیزی که ConditionContextBuilder/Engine برایِ ارزیابیِ
        // CONDITION از آن می‌خواند — باید دقیقاً همان مقدارِ خامِ ارسالی (بدونِ کاما) بماند.
        $instance = DB::selectOne('SELECT ContextJson FROM WorkflowInstances WHERE InstanceID = ?', [$instanceId]);
        $context = json_decode($instance->ContextJson, true);
        // کلیدِ ContextJson همان Codeِ ConditionField («AMOUNT») است، نه SourceKeyِ فرم («amount»).
        // مقدار از قبل (مستقل از این قابلیت) با ConditionDataTypeCaster نرمال می‌شود (صفرهایِ
        // بی‌اثرِ انتهاییِ اعشار حذف می‌شوند — رفتارِ اثبات‌شدهٔ خودِ آن کلاس)؛ اینجا فقط تضمین
        // می‌کنیم که آن مقدار هرگز جداکنندهٔ هزارگان نمی‌گیرد (آن فرمت‌دهی فقط برایِ نمایشِ
        // متنِ نامه است، نه برایِ Context).
        $this->assertArrayHasKey('AMOUNT', $context);
        $this->assertStringNotContainsString(',', (string) $context['AMOUNT'], 'مقدارِ خامِ Context نباید جداکنندهٔ هزارگان بگیرد.');
        $this->assertSame(12500000.5, (float) $context['AMOUNT'], 'مقدارِ عددیِ Context باید همان مبلغِ ارسالی بماند (فقط صفرهایِ انتهاییِ بی‌اثر ممکن است نرمال شوند).');
        $this->assertStringNotContainsString(',', $instance->ContextJson, 'ContextJson نباید هیچ جداکنندهٔ هزارگانی داشته باشد.');
    }

    /* ==================== Test M — رگرسیونِ باگِ واقعیِ کارتابل: Clientِ واقعی Subject/MessageText را خودش می‌سازد ==================== */

    /**
     * باگِ واقعی: Messages/Create.tsx (پیش از اصلاح) متنِ نهاییِ Subject/MessageText را
     * خودش در Frontend، از رویِ Segmentهایِ Template + مقدارِ خامِ wfFormValues می‌ساخت
     * و در بدنهٔ درخواست می‌فرستاد؛ WorkflowRuntimeController::startLetter() هم همیشه
     * اولویت را به همین متنِ Clientساخته می‌دهد (`$rendered['body']`ِ سمتِ سرور فقط وقتی
     * استفاده می‌شود که Client چیزی نفرستد) — پس هرچه Testِ «L» دربارهٔ formatThousandsِ
     * TemplateRenderer اثبات می‌کرد، در مسیرِ واقعیِ تولید (و در نتیجه در کارتابل) هرگز
     * دیده نمی‌شد، چون این مسیر اصلاً فراخوانی نمی‌شد.
     *
     * این تست دقیقاً همان چیزی را شبیه‌سازی می‌کند که Create.tsx (بعدِ اصلاح) واقعاً
     * می‌فرستد: Subject/MessageTextی که مقدارِ FORMِ INTEGER/DECIMAL در آن از قبل با
     * جداکنندهٔ سه‌رقمی فرمت شده (دقیقاً هم‌ارزِ columnHelpers.formatNumberInput)، در
     * کنارِ formValuesِ کاملاً خام (که Contextِ Workflow از رویِ همان ساخته می‌شود).
     */
    public function test_m_client_built_letter_text_with_formatted_amount_is_stored_and_shown_as_is_in_cartable(): void
    {
        $definitionId = $this->publishTwoBranchDefinition();

        $paramLatinName = $this->newCode('AMOUNT_FORM');
        $this->app->make(\App\Services\Workflow\TemplateParameterService::class)->save([
            'latinName' => $paramLatinName, 'caption' => 'مبلغ', 'sourceType' => 'FORM', 'sourceKey' => 'amount',
            'dataType' => 'INTEGER', 'entityType' => 'MESSAGE',
        ], $this->starterId);

        $templateRes = $this->app->make(\App\Services\Workflow\LetterTemplateService::class)->save([
            'code' => $this->newCode('LT'), 'name' => 'قالبِ تست', 'entityType' => 'MESSAGE', 'definitionId' => $definitionId,
            'subjectTemplate' => 'درخواستِ مبلغ {{USER_FULL_NAME}}',
            'bodyTemplate' => "با سلام، مبلغِ درخواستی: {{{$paramLatinName}}} ریال",
        ], $this->starterId);

        $rawAmount = '3000000'; // دقیقاً همان سناریویِ گزارش‌شده («مساعده» با مبلغِ ۳٬۰۰۰٬۰۰۰)

        // دقیقاً هم‌الگو با joinSegments/tokenSubmitValueِ (اصلاح‌شدهٔ) Create.tsx — Client
        // خودش Subject/MessageText را می‌سازد و با مقدارِ از‌قبل‌فرمت‌شده ارسال می‌کند.
        $res = $this->as($this->starterId)->postJson('/workflow/letters', [
            'definitionId' => $definitionId,
            'letterTemplateId' => (int) $templateRes->LetterTemplateID,
            'formValues' => ['amount' => $rawAmount], // دقیقاً خام — هم‌زمان جداگانه برایِ Context ارسال می‌شود
            'Subject' => 'درخواستِ مبلغ تستی',
            'MessageText' => 'با سلام، مبلغِ درخواستی: 3,000,000 ریال', // Clientِ (اصلاح‌شده) این را خودش می‌سازد
            'msgPriorityID' => 1,
        ]);

        $res->assertOk();
        $messageId = (int) $res->json('messageId');
        $instanceId = (int) $res->json('instanceId');

        // همان چیزی که sp_GetMessageHeader برمی‌گرداند و Messages/Show.tsx در کارتابل مستقیماً
        // نمایش می‌دهد — باید دقیقاً با جداکنندهٔ سه‌رقمی باشد، نه خام.
        $msg = DB::selectOne('SELECT MessageText FROM Messages WHERE MessageID = ?', [$messageId]);
        $this->assertSame('با سلام، مبلغِ درخواستی: 3,000,000 ریال', $msg->MessageText, 'متنِ ذخیره‌شده (همان چیزی که کارتابل نمایش می‌دهد) باید دقیقاً با جداکننده باشد.');
        $this->assertStringNotContainsString('3000000', $msg->MessageText);

        // IDِ خودِ همین رکورد هرگز نباید در متن با جداکننده ظاهر شود.
        $this->assertStringNotContainsString(number_format($messageId), $msg->MessageText);

        // Contextِ خامِ Workflow (برایِ CONDITION) باید کاملاً دست‌نخورده و بدونِ کاما بماند —
        // این همان formValuesِ خامی است که جداگانه (نه از رویِ متنِ فرمت‌شده) به سرور می‌رسد.
        $instance = DB::selectOne('SELECT ContextJson FROM WorkflowInstances WHERE InstanceID = ?', [$instanceId]);
        $context = json_decode($instance->ContextJson, true);
        $this->assertSame('3000000', (string) $context['AMOUNT'], 'ContextJsonِ خام باید دقیقاً همان مقدارِ ارسالی (بدونِ کاما) بماند.');
        $this->assertStringNotContainsString(',', $instance->ContextJson);
    }
}
