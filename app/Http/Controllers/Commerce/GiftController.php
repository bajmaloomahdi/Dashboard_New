<?php

namespace App\Http\Controllers\Commerce;

use App\Services\RequestPermissions;

use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Validator;
use Inertia\Inertia;

class GiftController
{
    public function page(Request $request)
    {
        $permissions = array_column(RequestPermissions::rows($request->user()->getAuthIdentifier()), 'PermissionCode');
        abort_unless(in_array('COMMERCE_GIFT_VIEW', $permissions, true), 403);

        return Inertia::render('Commerce/Gifts', [
            'canSimulate' => array_diff(OrderSimulatorController::REQUIRED_PERMISSIONS, $permissions) === [],
            'canSearchParties' => in_array('CRM_VIEW', $permissions, true),
            'provinces' => array_map(static fn ($row) => [
                'ProvinceID' => (int) $row->ProvinceID, 'DisplayName' => $row->DisplayName,
            ], DB::select('EXEC dbo.sp_Crm_GetProvinces')),
            'permissions' => array_values(array_filter($permissions, fn ($code) => str_starts_with($code, 'COMMERCE_GIFT_'))),
        ]);
    }

    public function models(Request $request)
    {
        $this->authorize($request, 'COMMERCE_GIFT_VIEW');
        return $this->call($request, 'GetCommerceGiftModels', [], fn ($sets) => [
            'items' => $this->decode($sets[0], ['Tiers']),
        ]);
    }

    public function version(Request $request)
    {
        $this->authorize($request, 'COMMERCE_GIFT_EDIT');
        $validator = validator($request->all(), [
            'model' => 'nullable|integer|min:1',
            'title' => 'required_without:model|nullable|string|max:200',
            'method' => 'required|in:TIERED,MULTIPLE',
            'tiers' => 'required|list|max:100',
            'tiers.*' => 'required|array:min,max,gift',
            'tiers.*.min' => 'required|integer|between:1,2147483647|distinct',
            'tiers.*.max' => 'required_if:method,TIERED|prohibited_unless:method,TIERED|integer|between:1,2147483647|gte:tiers.*.min',
            'tiers.*.gift' => 'required|integer|between:1,2147483647',
        ], [
            'tiers.*.max.required_if' => 'تا تعداد برای هر پله الزامی است.',
            'tiers.*.max.gte' => 'تا تعداد نباید از تعداد کمتر باشد.',
        ]);
        $validator->after(function (Validator $validator) use ($request): void {
            if ($validator->errors()->isNotEmpty() || $request->input('method') !== 'TIERED') {
                return;
            }

            $tiers = collect($request->input('tiers'))->sortBy(fn ($tier) => (int) $tier['min']);
            $previousMax = 0;
            foreach ($tiers as $index => $tier) {
                if ((int) $tier['min'] <= $previousMax) {
                    $validator->errors()->add("tiers.{$index}.min", 'بازه‌های تعداد خرید نباید هم‌پوشانی داشته باشند.');
                    return;
                }
                $previousMax = (int) $tier['max'];
            }
        });
        $data = $validator->validate();

        return $this->call($request, 'SaveCommerceGiftModelVersion', [
            $data['model'] ?? null, $data['title'] ?? null, $data['method'], $this->json($data['tiers']),
        ]);
    }

    public function modelStatus(Request $request, int $model)
    {
        $this->authorize($request, 'COMMERCE_GIFT_EDIT');
        $data = $request->validate(['active' => 'required|boolean']);

        return $this->call($request, 'SetCommerceGiftModelActive', [$model, (int) $data['active']]);
    }

    public function documents(Request $request)
    {
        $this->authorize($request, 'COMMERCE_GIFT_VIEW');
        $data = $request->validate([
            'page' => 'sometimes|integer|between:1,1000000', 'size' => 'sometimes|integer|between:10,100',
            'search' => 'nullable|string|max:200', 'statuses' => 'sometimes|list|max:3',
            'statuses.*' => 'in:DRAFT,APPROVED,CANCELLED',
            'priorities' => 'sometimes|list|max:500', 'priorities.*' => 'integer|between:1,2147483647|distinct',
            'startDates' => 'sometimes|list|max:500', 'startDates.*' => 'date_format:Y-m-d|distinct',
            'endDates' => 'sometimes|list|max:500',
            'endDates.*' => ['required', 'distinct', function ($attribute, $value, $fail) {
                if ($value !== 'NONE' && validator(['date' => $value], ['date' => 'required|date_format:Y-m-d'])->fails()) {
                    $fail('تاریخ پایان نامعتبر است.');
                }
            }],
            'createdFrom' => 'nullable|date_format:Y-m-d',
            'createdThrough' => 'nullable|date_format:Y-m-d'.($request->filled('createdFrom') ? '|after_or_equal:createdFrom' : ''),
            'createdTime' => 'nullable|date_format:H:i:s',
            'createdBySearch' => 'nullable|string|max:200',
            'approvedFrom' => 'nullable|date_format:Y-m-d',
            'approvedThrough' => 'nullable|date_format:Y-m-d'.($request->filled('approvedFrom') ? '|after_or_equal:approvedFrom' : ''),
            'approvedTime' => 'nullable|date_format:H:i:s',
            'approvedBySearch' => 'nullable|string|max:200',
            'sort' => 'sometimes|in:id,description,date,created,createdTime,createdBy,approved,approvedTime,approvedBy',
            'direction' => 'sometimes|in:ascend,descend',
        ]);

        $auditFilters = [];
        foreach (['createdFrom', 'createdThrough', 'createdTime', 'createdBySearch',
            'approvedFrom', 'approvedThrough', 'approvedTime', 'approvedBySearch'] as $index => $key) {
            if (isset($data[$key])) {
                $auditFilters = array_pad($auditFilters, $index, null);
                $auditFilters[] = $data[$key];
            }
        }

        return $this->call($request, 'GetCommerceGiftDocuments', [
            $data['page'] ?? 1, $data['size'] ?? 20, $data['search'] ?? null, $this->json($data['statuses'] ?? []),
            $data['sort'] ?? 'id', (int) (($data['direction'] ?? 'descend') === 'descend'),
            $this->json($data['priorities'] ?? []), $this->json($data['endDates'] ?? []), $this->json($data['startDates'] ?? []),
            ...$auditFilters,
        ], fn ($sets) => [
            'items' => $sets[0], 'total' => (int) $sets[1][0]->Total,
            'priorities' => array_column($sets[2], 'Priority'),
            'endDates' => array_column($sets[3], 'EndDate'),
            'startDates' => array_column($sets[4], 'StartDate'),
        ]);
    }

    public function show(Request $request, int $document)
    {
        $this->authorize($request, 'COMMERCE_GIFT_VIEW');
        return $this->call($request, 'GetCommerceGiftDocument', [$document], function ($sets) {
            abort_unless(isset($sets[0][0]), 404);

            return ['document' => $sets[0][0], 'rules' => $this->decode($sets[1], ['Products', 'Types', 'Activities', 'RuleBrands', 'RuleCategories', 'RuleSuppliers', 'RuleProvinces'])];
        });
    }

    public function save(Request $request, ?int $document = null)
    {
        $this->authorize($request, 'COMMERCE_GIFT_EDIT');
        $data = $request->validate([
            'description' => 'required|string|max:200', 'notes' => 'nullable|string|max:2000',
            'startsOn' => 'required|date_format:Y-m-d', 'endsOn' => 'nullable|date_format:Y-m-d|after_or_equal:startsOn',
        ]);

        return $this->call($request, 'SaveCommerceGiftDocument', [
            $document, $data['description'], $data['startsOn'], $data['endsOn'] ?? null, $data['notes'] ?? null,
        ]);
    }

    public function rule(Request $request, int $document, ?int $rule = null)
    {
        $this->authorize($request, 'COMMERCE_GIFT_EDIT');
        $data = $request->validate([
            'payment' => 'nullable|in:CASH,NON_CASH',
            'brands' => 'sometimes|list|max:100', 'brands.*' => 'integer|min:1|distinct',
            'categories' => 'sometimes|list|max:100', 'categories.*' => 'integer|min:1|distinct',
            'suppliers' => 'sometimes|list|max:100', 'suppliers.*' => 'integer|min:1|distinct',
            'provinces' => 'sometimes|nullable|list|max:100', 'provinces.*' => 'integer|min:1|distinct',
            'version' => 'required|integer|min:1', 'scope' => 'required|in:SINGLE,BASKET,GROUP',
            'brand' => 'nullable|integer|min:1', 'purchaseUnit' => 'required_unless:scope,GROUP|nullable|integer|min:1',
            'category' => 'nullable|integer|min:1',
            'giftProduct' => 'required_unless:scope,GROUP|nullable|integer|min:1',
            'giftUnit' => 'required_with:giftProduct|nullable|integer|min:1',
            'priority' => 'required|integer|between:1,2147483647', 'active' => 'required|boolean',
            'products' => 'present|list|max:500', 'products.*' => 'integer|min:1|distinct',
            'types' => 'present|list|max:100', 'types.*' => 'integer|min:1|distinct',
            'activities' => 'present|list|max:100', 'activities.*' => 'integer|min:1|distinct',
        ]);

        $arguments = [
            $document, $rule, $data['version'], $data['scope'], $data['brand'] ?? null, $data['purchaseUnit'] ?? null,
            $data['giftProduct'] ?? null, $data['giftUnit'] ?? null, $data['priority'], (int) $data['active'],
            $this->json(array_map('intval', $data['products'])), $this->json(array_map('intval', $data['types'])),
            $this->json(array_map('intval', $data['activities'])),
        ];
        if (isset($data['brands']) || isset($data['categories']) || isset($data['suppliers']) || isset($data['provinces'])) {
            $arguments[] = $data['category'] ?? null;
            $arguments[] = $data['payment'] ?? null;
            $hasBrandOrCategory = isset($data['brands']) || isset($data['categories']);
            $arguments[] = $hasBrandOrCategory ? $this->json(array_map('intval', $data['brands'] ?? [])) : null;
            $arguments[] = $hasBrandOrCategory ? $this->json(array_map('intval', $data['categories'] ?? [])) : null;
            if (isset($data['suppliers']) || isset($data['provinces'])) {
                $arguments[] = isset($data['suppliers']) ? $this->json(array_map('intval', $data['suppliers'])) : null;
            }
            if (isset($data['provinces'])) {
                $arguments[] = $this->json(array_map('intval', $data['provinces']));
            }
        } elseif ($data['scope'] === 'GROUP' || isset($data['payment'])) {
            $arguments[] = $data['category'] ?? null;
            if (isset($data['payment'])) {
                $arguments[] = $data['payment'];
            }
        }

        return $this->call($request, 'SaveCommerceGiftRule', $arguments);
    }

    public function remove(Request $request, int $document, int $rule)
    {
        $this->authorize($request, 'COMMERCE_GIFT_EDIT');
        return $this->call($request, 'RemoveCommerceGiftRule', [$document, $rule]);
    }

    public function status(Request $request, int $document)
    {
        $permissions = match ($request->input('status')) {
            'APPROVED' => ['COMMERCE_GIFT_APPROVE'],
            'CANCELLED' => ['COMMERCE_GIFT_CANCEL'],
            default => ['COMMERCE_GIFT_APPROVE', 'COMMERCE_GIFT_CANCEL'],
        };
        $this->authorize($request, ...$permissions);

        $data = $request->validate(['status' => 'required|in:APPROVED,CANCELLED']);

        return $this->call($request, 'SetCommerceGiftDocumentStatus', [$document, $data['status']]);
    }

    public function lookups(Request $request)
    {
        $this->authorize($request, 'COMMERCE_GIFT_VIEW');
        $data = $request->validate([
            'search' => 'nullable|string|max:150', 'category' => 'nullable|integer|min:1',
            'brand' => 'nullable|integer|min:1', 'includeSelected' => 'sometimes|boolean',
            'includeSuppliers' => 'sometimes|boolean',
            'suppliersOnly' => 'sometimes|boolean',
            'brands' => 'sometimes|list|max:100', 'brands.*' => 'integer|min:1|distinct',
            'categories' => 'sometimes|list|max:100', 'categories.*' => 'integer|min:1|distinct',
            'suppliers' => 'sometimes|list|max:100', 'suppliers.*' => 'integer|min:1|distinct',
            'selected' => 'sometimes|list|max:500', 'selected.*' => 'integer|min:1',
        ]);

        if (!empty($data['suppliersOnly'])) {
            $search = trim($data['search'] ?? '');
            return $this->call($request, 'GetCommerceGiftLookups',
                [$search !== '' ? $search : null, null, '[]', null, 0, null, null, null, 0, 1, $search === '' ? 5 : 50],
                fn ($sets) => ['suppliers' => $sets[0] ?? []]);
        }

        $arguments = [
            $data['search'] ?? null, $data['category'] ?? null, $this->json($data['selected'] ?? []),
        ];
        if (isset($data['brands']) || isset($data['categories']) || isset($data['suppliers']) || !empty($data['includeSuppliers'])) {
            $arguments[] = $data['brand'] ?? null;
            $arguments[] = (int) ($data['includeSelected'] ?? false);
            $arguments[] = $this->json(array_map('intval', $data['brands'] ?? []));
            $arguments[] = $this->json(array_map('intval', $data['categories'] ?? []));
            if (isset($data['suppliers']) || !empty($data['includeSuppliers'])) {
                $arguments[] = isset($data['suppliers']) ? $this->json(array_map('intval', $data['suppliers'])) : null;
                $arguments[] = (int) ($data['includeSuppliers'] ?? false);
            }
        } elseif (isset($data['brand']) || !empty($data['includeSelected'])) {
            $arguments[] = $data['brand'] ?? null;
            $arguments[] = (int) ($data['includeSelected'] ?? false);
        }

        return $this->call($request, 'GetCommerceGiftLookups', $arguments, function ($sets) use ($data) {
            $keys = ['products', 'categories', 'brands', 'types', 'activities', 'units'];
            if (!empty($data['includeSuppliers'])) {
                $keys[] = 'suppliers';
            }
            return array_combine($keys, $sets);
        });
    }

    public function preview(Request $request)
    {
        $this->authorize($request, 'COMMERCE_GIFT_VIEW');
        $data = $request->validate([
            'payment' => 'nullable|in:CASH,NON_CASH',
            'party' => 'required|integer|min:1', 'brand' => 'nullable|integer|min:1', 'date' => 'required|date_format:Y-m-d',
            'items' => 'required|list|max:500', 'items.*' => 'required|array:productId,unitId,quantity',
            'items.*.productId' => 'required|integer|min:1', 'items.*.unitId' => 'required|integer|min:1',
            'items.*.quantity' => 'required|integer|between:1,2147483647',
        ]);
        $party = DB::selectOne('EXEC dbo.sp_Crm_GetParty @PartyID = ?', [$data['party']]);
        if (!$party || (int) $party->IsActive !== 1 || !empty($party->CooperationEndedAt)) {
            throw \Illuminate\Validation\ValidationException::withMessages([
                'party' => 'طرف‌حساب انتخاب‌شده یافت نشد یا امکان استفاده در پیش‌نمایش را ندارد.',
            ]);
        }

        $arguments = [
            $data['party'], $data['brand'] ?? null, $data['date'], $this->json($data['items']),
        ];
        if (isset($data['payment'])) {
            $arguments[] = $data['payment'];
        }

        return $this->call($request, 'ResolveCommerceGifts', $arguments,
            fn ($sets) => array_combine(['awards', 'participation', 'delivery'], $sets));
    }

    private function authorize(Request $request, string ...$required): void
    {
        $user = $request->user();
        abort_unless((bool) $user->IsActive, 403);
        $permissions = array_column(RequestPermissions::rows($user->getAuthIdentifier()), 'PermissionCode');
        abort_if(array_intersect($required, $permissions) === [], 403);
    }

    private function call(Request $request, string $operation, array $arguments, ?callable $result = null)
    {
        $bindings = [$request->user()->getAuthIdentifier(), ...$arguments];
        $command = 'EXEC dbo.sp_'.$operation.' '.implode(',', array_fill(0, count($bindings), '?'));

        try {
            // PDO's ordinary select only exposes the first result set.
            if ($result !== null) {
                return $result(DB::selectResultSets($command, $bindings));
            }
            if (in_array($operation, ['SaveCommerceGiftDocument', 'SaveCommerceGiftModelVersion'], true)) {
                return DB::selectOne($command, $bindings);
            }
            DB::statement($command, $bindings);

            return ['success' => true];
        } catch (QueryException $error) {
            return match ((int) ($error->errorInfo[1] ?? 0)) {
                51270 => abort(403),
                51271, 245, 8114, 8115 => response()->json(['message' => 'مقادیر، کالاها، واحدها یا شرایط انتخاب‌شده معتبر نیستند.'], 422),
                51272 => response()->json(['message' => 'وضعیت فعلی بخشنامه اجازهٔ این عملیات را نمی‌دهد.'], 409),
                2601, 2627 => response()->json(['message' => 'رکوردی با این مشخصات از قبل ثبت شده است.'], 422),
                default => throw $error,
            };
        }
    }

    private function decode(array $rows, array $fields): array
    {
        foreach ($rows as $row) {
            foreach ($fields as $field) {
                $row->$field = json_decode($row->$field ?? '[]', true, flags: JSON_THROW_ON_ERROR);
            }
        }

        return $rows;
    }

    private function json(array $value): string
    {
        return json_encode($value, JSON_THROW_ON_ERROR);
    }
}
