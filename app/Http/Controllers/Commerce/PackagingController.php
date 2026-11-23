<?php

namespace App\Http\Controllers\Commerce;

use Illuminate\Http\Request;
use Illuminate\Http\JsonResponse;
use Illuminate\Validation\ValidationException;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;
use Inertia\Response;

class PackagingController
{
    public function __invoke(Request $request): Response
    {
        $this->authorizeMenu($request);

        return Inertia::render('Commerce/Packaging', [
            'packagingTypes' => DB::select('EXEC dbo.sp_GetPackagingTypes'),
            'templates' => $this->templates(),
        ]);
    }

    public function save(Request $request, ?int $id = null): JsonResponse
    {
        $this->authorizeMenu($request);
        $input = $request->validate([
            'name' => 'required|string|max:120',
            'description' => 'nullable|string|max:500',
            'isActive' => 'required|boolean',
        ]);
        $result = DB::selectOne('EXEC dbo.sp_SavePackagingType ?, ?, ?, ?, ?', [
            $id, trim($input['name']), $input['description'] ?? null,
            (int) $input['isActive'], $request->user()->getAuthIdentifier(),
        ]);
        if ((int) ($result->Success ?? 0) !== 1) {
            throw ValidationException::withMessages(['name' => $result->Message ?? 'ذخیره انجام نشد.']);
        }

        return response()->json(['message' => $result->Message, 'packagingTypes' => DB::select('EXEC dbo.sp_GetPackagingTypes')]);
    }

    public function saveTemplate(Request $request, ?int $id = null): JsonResponse
    {
        $this->authorizeMenu($request);
        $statusOnly = $request->isMethod('PATCH');
        $input = $request->validate(['isActive' => 'required|boolean'] + ($statusOnly ? [] : [
            'name' => 'required|string|max:120',
            'levels' => 'required|list|min:1|max:7',
            'levels.*' => 'required|array:packagingTypeId,factor',
            'levels.*.packagingTypeId' => 'required|integer|min:1|distinct',
            'levels.*.factor' => 'required|integer|between:1,1000000',
        ]));
        try {
            DB::statement('EXEC dbo.sp_SavePackagingTemplate ?, ?, ?, ?, ?', [
                $id, $input['name'] ?? null, (int) $input['isActive'],
                $statusOnly ? null : json_encode($input['levels'], JSON_THROW_ON_ERROR),
                $request->user()->getAuthIdentifier(),
            ]);
        } catch (\Illuminate\Database\QueryException $e) {
            $message = match ((int) ($e->errorInfo[1] ?? 0)) {
                51100 => 'نام، نوع بسته‌بندی یا ضرایب سطح‌ها معتبر نیستند.',
                51101, 2601, 2627 => 'این نام قبلاً ثبت شده است.',
                51102 => 'الگو پیدا نشد.',
                51103 => 'نام و ساختار الگوی استفاده‌شده قفل است.',
                default => throw $e,
            };
            throw ValidationException::withMessages(['template' => $message]);
        }

        return response()->json(['templates' => $this->templates()]);
    }

    private function templates(): array
    {
        return array_map(static function ($row) {
            $row->Levels = json_decode($row->Levels, true, flags: JSON_THROW_ON_ERROR);
            return $row;
        }, DB::select('EXEC dbo.sp_GetPackagingTemplates'));
    }

    private function authorizeMenu(Request $request): void
    {
        $menus = DB::select('EXEC sp_GetUserMenus @UserID = ?', [$request->user()->getAuthIdentifier()]);
        abort_unless(collect($menus)->contains(
            fn ($menu) => trim((string) ($menu->Url ?? ''), '/') === 'commerce/packaging'
        ), 403);
    }
}
