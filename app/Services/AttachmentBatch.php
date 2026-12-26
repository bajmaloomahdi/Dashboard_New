<?php

namespace App\Services;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Storage;
use Illuminate\Http\UploadedFile;
use Illuminate\Database\QueryException;
use Illuminate\Support\Str;
use Illuminate\Validation\ValidationException;

final class AttachmentBatch
{
    public const DELETE_PERMISSION = 'COMMERCE_PRODUCT_FILE_DELETE';

    public static function canDelete(?User $user): bool
    {
        return $user && $user->IsActive && ! $user->IsLocked
            && in_array(self::DELETE_PERMISSION, array_column(RequestPermissions::rows((int) $user->getAuthIdentifier()), 'PermissionCode'), true);
    }

    public static function authorizeDeletion(?User $user): void
    {
        abort_unless(self::canDelete($user), 403, 'مجوز حذف پیوست وجود ندارد.');
    }

    public static function afterDeletion(string $scope, int $actor, int $parent, array $attachmentIds, ?string $disk = null, ?string $path = null): void
    {
        $retired = $disk !== null ? self::retire($disk, $path) : null;
        if ($retired !== null) {
            self::requestCleanup($retired);
        }
        DB::afterCommit(function () use ($scope, $actor, $parent, $attachmentIds, $retired) {
            Log::info('Attachment deleted', ['scope' => $scope, 'actor' => $actor, 'parent' => $parent, 'attachments' => $attachmentIds]);
            if ($retired !== null) {
                self::cleanup($retired, alreadyScheduled: true);
            }
        });
    }

    public static function deletePublic(string $scope, int $actor, int $parent, int $attachmentId, callable $delete): void
    {
        try {
            DB::transaction(function () use ($scope, $actor, $parent, $attachmentId, $delete) {
                $result = $delete();
                abort_unless((int) ($result->Success ?? 0) === 1, 404, 'پیوست یافت نشد.');
                self::afterDeletion($scope, $actor, $parent, [$attachmentId], 'public', $result->FilePath ?? null);
            });
        } catch (QueryException $error) {
            if ((int) ($error->errorInfo[1] ?? 0) === 51031) {
                abort(403, 'مجوز حذف این پیوست وجود ندارد.');
            }
            throw $error;
        }
    }

    public static function store(array $files, string $directory, callable $write, array $descriptions = []): mixed
    {
        $prepared = [];
        $descriptions = self::descriptionsFor($files, $descriptions);
        try {
            foreach ($files as $key => $file) {
                $extension = $file->guessExtension();
                $name = Str::random(40) . ($extension ? '.' . $extension : '');
                $prepared[] = self::prepare($file, $directory, $name, 'public') + [
                    'name' => $file->getClientOriginalName(),
                    'extension' => $file->getClientOriginalExtension(),
                    'size' => $file->getSize(),
                    'description' => $descriptions[$key] ?? null,
                ];
            }

            return DB::transaction(fn () => $write($prepared));
        } catch (\Throwable $error) {
            foreach ($prepared as $file) {
                self::cleanup($file['uploadId']);
            }
            throw $error;
        }
    }

    public static function descriptionsFor(array $files, array $descriptions, string $field = 'descriptions'): array
    {
        if (array_diff_key($descriptions, $files) !== []) {
            throw ValidationException::withMessages([$field => 'توضیح باید به یکی از فایل‌های انتخاب‌شده تعلق داشته باشد.']);
        }

        return array_map(static function (?string $value): ?string {
            $value = trim($value ?? '');

            return $value === '' ? null : $value;
        }, $descriptions);
    }

    /** @return array{uploadId:string,path:string} */
    public static function prepare(UploadedFile $file, string $directory, string $name, string $disk): array
    {
        $path = $directory . '/' . $name;
        $uploadId = self::track($disk, $path);
        try {
            if (!$file->storeAs($directory, $name, $disk)) {
                throw ValidationException::withMessages(['attachments' => 'ذخیرهٔ فایل روی سرور انجام نشد.']);
            }
        } catch (\Throwable $error) {
            self::cleanup($uploadId);
            throw $error;
        }

        return ['uploadId' => $uploadId, 'path' => $path];
    }

    public static function discard(array $files, bool $alreadyScheduled = false): void
    {
        foreach ($files as $file) {
            self::cleanup($file['uploadId'], $alreadyScheduled);
        }
    }

    public static function scheduleDiscard(array $files): void
    {
        foreach ($files as $file) {
            self::requestCleanup($file['uploadId']);
        }
    }

    public static function commit(string $uploadId): void
    {
        DB::statement('EXEC dbo.sp_CommitAttachmentUpload @UploadID = ?', [$uploadId]);
    }

    public static function retire(string $disk, ?string $path): ?string
    {
        return $path !== null && self::managedPath($disk, $path) ? self::track($disk, $path) : null;
    }

    private static function track(string $disk, string $path): string
    {
        $uploadId = (string) Str::uuid();
        DB::statement('EXEC dbo.sp_TrackAttachmentUpload @UploadID = ?, @FilePath = ?, @DiskName = ?', [$uploadId, $path, $disk]);

        return $uploadId;
    }

    private static function managedPath(string $disk, string $path): bool
    {
        $prefix = match ($disk) {
            'public' => '(?:messages/(?:uploads|[0-9]+)|projects/[0-9]+)',
            'local' => '(?:commerce/products|calendar/event-attachments/[0-9]+|crm/(?:brands|(?:party-images|party-attachments)/[0-9]+|interactions/(?:uploads|[0-9]+)))',
            default => null,
        };

        return $prefix !== null && preg_match('~\A'.$prefix.'/[A-Za-z0-9]{40}(?:\.[A-Za-z0-9]+)?\z~', $path) === 1;
    }

    public static function cleanup(?string $uploadId = null, bool $alreadyScheduled = false): void
    {
        $owner = (string) Str::uuid();
        try {
            if ($uploadId !== null && !$alreadyScheduled) {
                self::requestCleanup($uploadId);
            }
            $rows = $uploadId === null
                ? DB::select('EXEC dbo.sp_ClaimAttachmentCleanup @Owner = ?', [$owner])
                : self::claimOne($owner, $uploadId);
            foreach ($rows as $row) {
                if (!self::managedPath($row->DiskName, $row->FilePath)) {
                    report(new \RuntimeException('Unexpected pending attachment path.'));
                    continue;
                }
                $disk = Storage::disk($row->DiskName);
                if ($disk->delete($row->FilePath) || !$disk->exists($row->FilePath)) {
                    DB::statement('EXEC dbo.sp_CompleteAttachmentCleanup @Owner = ?, @UploadID = ?', [$owner, $row->UploadID]);
                } else {
                    Log::warning('Attachment cleanup failed and will be retried', ['upload' => $row->UploadID]);
                }
            }
        } catch (\Throwable $error) {
            report($error);
        }
    }

    private static function requestCleanup(string $uploadId): void
    {
        DB::statement('EXEC dbo.sp_RequestAttachmentCleanup @UploadID = ?', [$uploadId]);
    }

    private static function claimOne(string $owner, string $uploadId): array
    {
        for ($attempt = 1; ; $attempt++) {
            try {
                return DB::select('EXEC dbo.sp_ClaimAttachmentCleanupOne @Owner = ?, @UploadID = ?', [$owner, $uploadId]);
            } catch (QueryException $error) {
                if ($attempt === 3 || (int) ($error->errorInfo[1] ?? 0) !== 1222) {
                    throw $error;
                }
                usleep(random_int(15_000, 40_000));
            }
        }
    }

    public static function requireSuccess(?object $result, string $field = 'attachments'): void
    {
        if (empty($result->Success)) {
            throw ValidationException::withMessages([$field => $result->Message ?? 'ثبت ضمیمه انجام نشد.']);
        }
    }
}
