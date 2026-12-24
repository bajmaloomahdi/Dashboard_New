<?php

namespace App\Services;

use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Str;
use League\Flysystem\UnableToReadFile;
use Symfony\Component\HttpFoundation\ResponseHeaderBag;
use Symfony\Component\HttpFoundation\StreamedResponse;

final class AttachmentDownload
{
    private const IMAGE_TYPES = [
        'jpg' => 'image/jpeg',
        'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        'bmp' => 'image/bmp',
    ];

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

        $name = preg_replace('/[\x00-\x1F\x7F]/', '', str_replace(['/', '\\'], '_', $name ?? basename($path)));
        $name = $name === '' ? 'attachment' : $name;
        $fallback = str_replace('%', '', Str::ascii($name)) ?: 'attachment';
        $imageType = null;
        $expectedImageType = self::IMAGE_TYPES[strtolower(pathinfo($name, PATHINFO_EXTENSION))] ?? null;
        if ($disposition === 'inline' && $expectedImageType !== null && stream_is_local($stream)) {
            $uri = stream_get_meta_data($stream)['uri'] ?? null;
            $image = $uri === null ? false : @getimagesize($uri);
            if (($image['mime'] ?? null) === $expectedImageType) {
                $imageType = $expectedImageType;
            }
        }

        $headers = array_change_key_case($headers, CASE_LOWER);
        $headers['content-disposition'] = (new ResponseHeaderBag())->makeDisposition(
            $imageType === null ? 'attachment' : 'inline', $name, $fallback,
        );
        $headers['content-type'] = $imageType ?? 'application/octet-stream';
        $headers['x-content-type-options'] = 'nosniff';
        $size = fstat($stream)['size'] ?? null;
        if ($size !== null) {
            $headers['content-length'] = (string) $size;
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
