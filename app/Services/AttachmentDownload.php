<?php

namespace App\Services;

use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Str;
use League\Flysystem\UnableToReadFile;
use Symfony\Component\HttpFoundation\ResponseHeaderBag;
use Symfony\Component\HttpFoundation\StreamedResponse;

final class AttachmentDownload
{
    public static function open(
        string $diskName,
        string $path,
        ?string $name,
        array $headers = [],
        string $disposition = 'inline',
    ): StreamedResponse {
        try {
            $stream = Storage::disk($diskName)->readStream($path);
        } catch (UnableToReadFile) {
            $stream = null;
        }
        abort_unless(is_resource($stream), 404, 'فایل روی سرور یافت نشد.');

        $name ??= basename($path);
        $fallback = str_replace('%', '', Str::ascii($name));
        $headers['Content-Disposition'] = (new ResponseHeaderBag())->makeDisposition(
            $disposition, $name, $fallback,
        );
        if (!isset($headers['Content-Type'])) {
            $sample = fread($stream, 8192);
            rewind($stream);
            $headers['Content-Type'] = $sample ? (new \finfo(FILEINFO_MIME_TYPE))->buffer($sample) : 'application/octet-stream';
        }
        $size = fstat($stream)['size'] ?? null;
        if ($size !== null) {
            $headers['Content-Length'] = (string) $size;
        }

        return response()->stream(static function () use ($stream) {
            try {
                fpassthru($stream);
            } finally {
                fclose($stream);
            }
        }, 200, $headers);
    }
}
