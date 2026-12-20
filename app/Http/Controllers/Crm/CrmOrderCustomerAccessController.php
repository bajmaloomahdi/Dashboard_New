<?php

namespace App\Http\Controllers\Crm;

use App\Services\Commerce\CommerceMenuAccess;
use Illuminate\Http\Request;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Validator;

class CrmOrderCustomerAccessController extends CrmApiController
{
    public const VIEW = 'VISITOR_ACCOUNT_VIEW';
    public const CREATE = 'VISITOR_ACCOUNT_CREATE';
    public const EDIT = 'VISITOR_ACCOUNT_EDIT_ACCESS';
    public const TOGGLE = 'VISITOR_ACCOUNT_TOGGLE_ACCESS';
    public const RESET = 'VISITOR_ACCOUNT_RESET_PASSWORD';

    public function commercialAccount(int $relationId)
    {
        $this->authorizeCrm(self::VIEW);

        return $this->operation(fn () => $this->readCommercialAccount($relationId));
    }

    public function commercialAccountContext(int $relationId)
    {
        abort_unless($this->userCan(self::VIEW) || $this->userCan(self::CREATE) || $this->userCan(self::EDIT)
            || $this->userCan(self::TOGGLE) || $this->userCan(self::RESET), 403);

        return $this->operation(fn () => $this->readCommercialAccount($relationId, true));
    }

    public function saveCommercialAccount(Request $request, int $relationId)
    {
        abort_unless($this->userCan(self::CREATE) || $this->userCan(self::EDIT) || $this->userCan(self::TOGGLE), 403);
        $input = $request->validate([
            'userId' => 'nullable|integer|min:1',
            'username' => 'required_without:userId|nullable|string|max:100',
            'password' => 'required_without:userId|prohibits:userId|nullable|string|min:8|max:72',
            'active' => 'required|boolean',
            'allBrands' => 'required|boolean',
            'roleIds' => 'present|list|max:4',
            'roleIds.*' => 'integer|min:1|max:2147483647|distinct',
            'partyBrandIds' => 'present|list|max:500',
            'partyBrandIds.*' => 'integer|min:1|max:2147483647|distinct',
            'categoryIds' => 'sometimes|array|list|max:500',
            'categoryIds.*' => 'integer|min:1|max:2147483647|distinct',
            'version' => ['nullable', 'regex:/^0x[0-9a-f]{16}$/iD'],
            'editSettings' => 'sometimes|boolean',
            'customerRule' => 'sometimes|array',
        ]);
        $creating = empty($input['userId']);
        if ($creating) {
            $this->authorizeCrm(self::CREATE);
            if (! $this->userCan(self::TOGGLE)) {
                abort_if(isset($input['categoryIds']), 403);
                $input['active'] = false;
                $input['editSettings'] = false;
                unset($input['customerRule']);
            }
        } else {
            abort_unless($this->userCan(self::EDIT) || $this->userCan(self::TOGGLE), 403);
            if (isset($input['customerRule']) || isset($input['categoryIds'])) $this->authorizeCrm(self::EDIT);
        }
        $rule = isset($input['customerRule'])
            ? Validator::make([...$input['customerRule'], 'action' => 'SAVE', 'active' => true], $this->customerRuleValidation())->validate()
            : null;
        if ($rule) {
            foreach (['brands', 'types', 'activities', 'customers'] as $key) {
                if (isset($rule[$key])) $rule[$key] = array_map('intval', $rule[$key]);
            }
        }
        $hash = $creating ? Hash::make($input['password']) : null;

        return $this->operation(fn () => DB::transaction(function () use ($input, $rule, $hash, $relationId) {
            DB::selectResultSets('EXEC dbo.sp_Crm_SaveCommercialUserAccount ?,?,?,?,?,?,?,?,?,?,?,?'.(isset($input['categoryIds']) ? ',?' : ''), [
                $this->actorId(), $relationId, $input['userId'] ?? null, $input['username'] ?? null, $hash,
                (int) $input['active'], (int) $input['allBrands'], json_encode(array_map('intval', $input['roleIds']), JSON_THROW_ON_ERROR),
                json_encode(array_map('intval', $input['partyBrandIds']), JSON_THROW_ON_ERROR), $input['version'] ?? null,
                isset($input['editSettings']) ? (int) $input['editSettings'] : null,
                $rule ? json_encode($rule, JSON_THROW_ON_ERROR) : null,
                ...(isset($input['categoryIds']) ? [json_encode(array_map('intval', $input['categoryIds']), JSON_THROW_ON_ERROR)] : []),
            ]);

            return $this->readCommercialAccount($relationId, ! $this->userCan(self::VIEW));
        }));
    }

    public function resetCommercialAccountPassword(Request $request, int $relationId)
    {
        $this->authorizeCrm(self::RESET);
        $user = $request->validate(['userId' => 'required|integer|min:1'])['userId'];
        $temporaryPassword = bin2hex(random_bytes(16));

        return $this->operation(function () use ($user, $temporaryPassword, $relationId) {
            DB::selectOne('EXEC dbo.sp_Crm_ResetCommercialUserPassword ?,?,?,?', [
                $this->actorId(), $relationId, $user, Hash::make($temporaryPassword),
            ]);

            return ['temporaryPassword' => $temporaryPassword];
        })->header('Cache-Control', 'private, no-store');
    }

    private function readCommercialAccount(int $relationId, bool $operationContext = false): array
    {
        [$accounts, $settings, $roles, $brands] = DB::selectResultSets(
            'EXEC dbo.sp_Crm_GetCommercialUserAccount ?,?,?', [$this->actorId(), $relationId, (int) $operationContext]
        );
        abort_if($accounts === [] || $settings === [], 404);

        return ['account' => $accounts[0], 'settings' => $settings[0], 'roles' => $roles, 'brands' => $brands];
    }

    public function operatorAccess(int $relationId)
    {
        $this->authorizeCrm(self::VIEW);

        return $this->operation(function () use ($relationId) {
            [$settings, $roles, $brands] = DB::selectResultSets(
                'EXEC dbo.sp_Crm_GetCommercialOperatorAccess @Actor=?, @RelationID=?',
                [Auth::id(), $relationId]
            );
            abort_if($settings === [], 404);

            return ['settings' => $settings[0], 'roles' => $roles, 'brands' => $brands];
        });
    }

    public function saveOperatorAccess(Request $request, int $relationId)
    {
        abort_unless($this->userCan(self::EDIT) || $this->userCan(self::TOGGLE), 403);
        $input = $request->validate([
            'active' => 'required|boolean',
            'allBrands' => 'required|boolean',
            'roleIds' => 'present|list|max:4',
            'roleIds.*' => 'required|integer|min:1|max:2147483647|distinct',
            'partyBrandIds' => 'present|list|max:500',
            'partyBrandIds.*' => 'required|integer|min:1|max:2147483647|distinct',
            'categoryIds' => 'sometimes|array|list|max:500',
            'categoryIds.*' => 'integer|min:1|max:2147483647|distinct',
            'version' => ['nullable', 'regex:/^0x[0-9a-f]{16}$/iD'],
            'editSettings' => 'sometimes|boolean',
        ]);

        if (isset($input['categoryIds'])) $this->authorizeCrm(self::EDIT);

        return $this->operation(function () use ($relationId, $input) {
            $saved = DB::selectOne(
                'EXEC dbo.sp_Crm_SaveCommercialOperatorAccess @Actor=?, @RelationID=?, @Active=?, @AllBrands=?, @RoleIDs=?, @PartyBrandIDs=?, @ExpectedVersion=?, @EditSettings=?'.(isset($input['categoryIds']) ? ', @CategoryIDs=?' : ''),
                [Auth::id(), $relationId, (int) $input['active'], (int) $input['allBrands'],
                    json_encode(array_map('intval', $input['roleIds']), JSON_THROW_ON_ERROR),
                    json_encode(array_map('intval', $input['partyBrandIds']), JSON_THROW_ON_ERROR),
                    $input['version'] ?? null, isset($input['editSettings']) ? (int) $input['editSettings'] : null,
                    ...(isset($input['categoryIds']) ? [json_encode(array_map('intval', $input['categoryIds']), JSON_THROW_ON_ERROR)] : [])]
            );

            return ['version' => $saved->AccessVersion];
        });
    }

    public function customers(Request $request)
    {
        $actor = (int) Auth::id();
        abort_unless(in_array('commerce/checkout', CommerceMenuAccess::paths($actor), true), 403);
        $data = $request->validate(['brand' => 'required|integer|min:1', 'party' => 'nullable|integer|min:1', 'search' => 'nullable|string|max:150']);
        return ['items' => DB::select('EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers ?,?,?,?', [
            $actor, $data['brand'], $data['party'] ?? null, $data['search'] ?? null,
        ])];
    }

    public function show(int $party, int $person, Request $request)
    {
        $context = $request->boolean('operation');
        abort_unless($this->userCan(self::VIEW) || ($context && ($this->userCan(self::EDIT) || ($this->userCan(self::CREATE) && $this->userCan(self::TOGGLE)))), 403);
        return $this->operation(function () use ($party, $person, $context) {
            [$rules, $brands, $types, $activities] = DB::selectResultSets('EXEC dbo.sp_Crm_GetOrderCustomerRules ?,?,?,?', [Auth::id(), $person, $party, (int) $context]);
            foreach ($rules as $rule) {
                $rule->Types = json_decode($rule->Types ?? '[]', true, flags: JSON_THROW_ON_ERROR);
                $rule->Activities = json_decode($rule->Activities ?? '[]', true, flags: JSON_THROW_ON_ERROR);
                $rule->Customers = json_decode($rule->Customers ?? '[]', true, flags: JSON_THROW_ON_ERROR);
            }
            return compact('rules', 'brands', 'types', 'activities');
        });
    }

    public function candidates(Request $request, int $party, int $person)
    {
        $context = $request->boolean('operation');
        abort_unless($this->userCan(self::VIEW) || ($context && ($this->userCan(self::EDIT) || ($this->userCan(self::CREATE) && $this->userCan(self::TOGGLE)))), 403);
        $data = $request->validate(['brand' => 'nullable|integer|min:1', 'search' => 'nullable|string|max:150']);
        return $this->operation(fn () => ['items' => DB::select('EXEC dbo.sp_Crm_ListOrderRuleCandidates ?,?,?,?,?,?', [
            Auth::id(), $party, $person, $data['brand'] ?? null, $data['search'] ?? null, (int) $context,
        ])]);
    }

    public function rule(Request $request, int $party, int $person)
    {
        $this->authorizeCrm(self::EDIT);
        $data = $request->validate($this->customerRuleValidation());

        return $this->operation(fn () => $this->writeCustomerRule($data, $party, $person));
    }

    private function customerRuleValidation(): array
    {
        return [
            'action' => 'required|in:SAVE,TOGGLE,DELETE,SETITEM,REMOVE,ASSIGN',
            'rule' => 'required_unless:action,SAVE|nullable|integer|min:1',
            'brand' => 'nullable|integer|min:1|max:2147483647|prohibits:brands',
            'brands' => 'sometimes|list|max:100|prohibits:brand',
            'brands.*' => 'integer|min:1|max:2147483647|distinct',
            'mode' => 'required_if:action,SAVE|nullable|in:SELECTED,CLASSIFIED,ALL',
            'customers' => 'required_if:mode,SELECTED|list|max:500',
            'customers.*' => 'integer|min:1|distinct',
            'active' => 'required_if:action,SAVE,TOGGLE,SETITEM|boolean',
            'criterionKind' => 'required_if:action,SETITEM,REMOVE|in:CUSTOMER,TYPE,ACTIVITY',
            'criterionId' => 'required_if:action,SETITEM,REMOVE|integer|min:1',
            'types' => 'sometimes|list|max:100', 'types.*' => 'integer|min:1|distinct',
            'activities' => 'sometimes|list|max:100', 'activities.*' => 'integer|min:1|distinct',
        ];
    }

    private function writeCustomerRule(array $data, int $party, int $person): array
    {
        $bindings = [
            Auth::id(), $person, $party, $data['rule'] ?? null, $data['brand'] ?? null, $data['mode'] ?? null,
            json_encode(array_map('intval', $data['types'] ?? []), JSON_THROW_ON_ERROR),
            json_encode(array_map('intval', $data['activities'] ?? []), JSON_THROW_ON_ERROR),
            (int) ($data['active'] ?? false), $data['action'],
            json_encode(array_map('intval', $data['customers'] ?? []), JSON_THROW_ON_ERROR),
        ];
        if (in_array($data['action'], ['SETITEM', 'REMOVE'], true)) {
            DB::statement('EXEC dbo.sp_Crm_SaveOrderCustomerRule ?,?,?,?,?,?,?,?,?,?,?,?,?', [
                ...$bindings, $data['criterionKind'], $data['criterionId'],
            ]);
        } elseif ($data['action'] === 'SAVE' && !empty($data['brands'])) {
            $brands = array_map('intval', $data['brands']);
            sort($brands, SORT_NUMERIC);
            DB::transaction(function () use ($bindings, $brands) {
                foreach ($brands as $brand) {
                    $bindings[4] = $brand;
                    DB::statement('EXEC dbo.sp_Crm_SaveOrderCustomerRule ?,?,?,?,?,?,?,?,?,?,?', $bindings);
                }
            });
        } else {
            DB::statement('EXEC dbo.sp_Crm_SaveOrderCustomerRule ?,?,?,?,?,?,?,?,?,?,?', $bindings);
        }
        return ['success' => true];
    }

    public function assignment(Request $request, int $party, int $person)
    {
        $this->authorizeCrm('CRM_MANAGE_PARTIES');
        $data = $request->validate([
            'brand' => 'required|integer|min:1', 'assigned' => 'required|boolean',
            'expected' => 'nullable|integer|min:1',
        ]);
        return $this->operation(function () use ($data, $party, $person) {
            DB::statement('EXEC dbo.sp_Crm_SaveCustomerMarketer ?,?,?,?,?', [
                Auth::id(), $party, $data['brand'], $data['assigned'] ? $person : null, $data['expected'] ?? null,
            ]);
            return ['success' => true];
        });
    }

    private function operation(callable $callback)
    {
        try {
            return $this->runCrm($callback);
        } catch (QueryException $error) {
            $code = (int) ($error->errorInfo[1] ?? 0);
            abort_if(in_array($code, [51240, 51300, 51701], true), 403);
            return match ($code) {
                2601, 2627 => response()->json(['message' => 'این قانون برای همین فرد و برند از قبل ثبت شده است.'], 422),
                51241 => response()->json(['message' => 'رابطه، برند، بازاریاب یا معیارهای انتخاب‌شده معتبر نیستند.'], 422),
                51242 => response()->json(['message' => 'تخصیص تغییر کرده است. پنجره را دوباره باز کنید.'], 409),
                51301 => response()->json(['message' => 'فرد و ارتباط فعال با طرف‌حساب تجاری معتبر الزامی است.'], 422),
                51302 => response()->json(['message' => 'دسترسی هم‌زمان تغییر کرده است. پنجره را دوباره باز کنید.'], 409),
                51303 => response()->json(['message' => 'ابتدا دسترسی عملیاتی این فرد را در طرف‌حساب قبلی غیرفعال کنید.'], 409),
                51304 => response()->json(['message' => 'نقش عملیاتی با نقش تجاری طرف‌حساب سازگار نیست.'], 422),
                51306 => response()->json(['message' => 'گروه انتخاب‌شده نامعتبر، غیرفعال یا خارج از محدوده نماینده است.'], 422),
                51305 => response()->json(['message' => 'برندهای منتخب باید از برندهای معتبر همین طرف‌حساب باشند.'], 422),
                51702 => response()->json(['message' => $error->errorInfo[2] ?? 'تنظیمات حساب تجاری نامعتبر است.'], 422),
                51703 => response()->json(['message' => 'حساب تغییر کرده است. پنجره را دوباره باز کنید.'], 409),
                default => throw $error,
            };
        }
    }
}
