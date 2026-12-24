<?php

namespace Tests\Unit;

use App\Services\AttachmentDownload;
use Illuminate\Support\Facades\Storage;
use Symfony\Component\HttpKernel\Exception\NotFoundHttpException;
use Tests\TestCase;

final class AttachmentDownloadTest extends TestCase
{
    private const PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jf2sAAAAASUVORK5CYII=';

    public function test_html_export_downloads_as_the_original_xls_without_execution(): void
    {
        $disk = Storage::fake('attachment-policy');
        $export = '<html><body><table><tr><td>Report</td></tr></table></body></html>';
        $disk->put('messages/export.html', $export);
        $originalName = 'گزارش فروش 100%.xls';

        $response = AttachmentDownload::open('attachment-policy', 'messages/export.html', $originalName, [
            'Content-Type' => 'text/html', 'Content-Disposition' => 'inline', 'Cache-Control' => 'private, no-store',
        ]);

        $this->assertSame('application/octet-stream', $response->headers->get('Content-Type'));
        $this->assertSame('nosniff', $response->headers->get('X-Content-Type-Options'));
        $this->assertStringStartsWith('attachment;', $response->headers->get('Content-Disposition'));
        $this->assertStringContainsString($originalName, rawurldecode($response->headers->get('Content-Disposition')));
        $this->assertSame('no-store, private', $response->headers->get('Cache-Control'));
        $this->assertSame((string) strlen($export), $response->headers->get('Content-Length'));
        $this->assertSame($export, $this->capture($response));
    }

    public function test_only_verified_raster_images_are_previewed_and_an_explicit_download_is_preserved(): void
    {
        $disk = Storage::fake('attachment-policy');
        $image = base64_decode(self::PNG, true);
        $disk->put('real.png', $image);
        $disk->put('false.png', '<html><body>Not an image</body></html>');
        $disk->put('vector.svg', '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>');

        $preview = AttachmentDownload::open('attachment-policy', 'real.png', 'تصویر.png');
        $this->assertSame('image/png', $preview->headers->get('Content-Type'));
        $this->assertSame('nosniff', $preview->headers->get('X-Content-Type-Options'));
        $this->assertStringStartsWith('inline;', $preview->headers->get('Content-Disposition'));
        $this->assertSame($image, $this->capture($preview));

        foreach (['real.png' => 'attachment', 'false.png' => 'inline', 'vector.svg' => 'inline'] as $name => $disposition) {
            $response = AttachmentDownload::open('attachment-policy', $name, $name, ['Content-Type' => 'image/png'], $disposition);
            $this->assertSame('application/octet-stream', $response->headers->get('Content-Type'));
            $this->assertStringStartsWith('attachment;', $response->headers->get('Content-Disposition'));
            $this->assertSame($disk->get($name), $this->capture($response));
        }
    }

    public function test_missing_file_still_returns_not_found(): void
    {
        Storage::fake('attachment-policy');

        $this->expectException(NotFoundHttpException::class);
        $this->expectExceptionMessage('فایل روی سرور یافت نشد.');
        AttachmentDownload::open('attachment-policy', 'missing.xls', 'missing.xls');
    }

    private function capture(\Symfony\Component\HttpFoundation\StreamedResponse $response): string
    {
        ob_start();
        try {
            $response->sendContent();
            return (string) ob_get_contents();
        } finally {
            ob_end_clean();
        }
    }
}
