<?php

namespace App\Services\Push;

use App\Services\Calendar\ReminderContent;
use Illuminate\Support\Facades\DB;

/**
 * محتوایِ اعلان. عمداً عمومی و بدونِ اطلاعاتِ حساس است (بدونِ موضوع، فرستنده یا عنوانِ یادآوری)
 * چون رویِ صفحهٔ قفل و حتی پس از خروجِ کاربر نمایش داده می‌شود؛ جزئیات فقط پس از ورود و بررسیِ دسترسی در سرور.
 * استثنا: اعلانِ عمومی (BROADCAST) عنوان/متنی است که مدیر برایِ همه نوشته و همان نمایش داده می‌شود.
 * استثنا: یادآوری موضوع و متنِ کوتاه‌شدهٔ خودِ یادآوری را (فقط برایِ صاحبش) نشان می‌دهد — با PUSH_REMINDER_DETAILS=false
 * دوباره عمومی می‌شود؛ رویدادِ خصوصی همیشه عمومی می‌ماند.
 *
 * عنوانِ همهٔ اعلان‌ها «راگا ۳۶۰ — نامِ شرکت» است (نامِ نرم‌افزار، بعد شرکتِ استفاده‌کننده از sp_GetCompany)؛
 * عنوانِ خاصِ هر اعلان (مثلِ «وظیفهٔ TSK-…» یا «یادآوری: …») خطِ اولِ متن می‌شود.
 */
class PushPayloadFactory
{
    private const TITLE = 'راگا ۳۶۰';

    /** نامِ شرکت در همین فرایند یک‌بار خوانده می‌شود (هر اجرایِ زمان‌بند چند اعلان می‌سازد) */
    private ?string $brandTitle = null;

    private const BODIES = [
        'MESSAGE' => 'پیام یا تغییرِ تازه‌ای در کارتابلِ شما هست.',
        'TASK' => 'وظیفه یا ارجاعِ تازه‌ای در کارتابلِ شما هست.',
        'REMINDER' => 'یک یادآوریِ سررسیدشده دارید.',
        'REMINDER_PRIVATE' => 'یادآوریِ یک رویدادِ خصوصی دارید.',
        'INVITE' => 'دعوت به جلسهٔ تازه‌ای دارید.',
        // دعوتِ دوباره به‌خاطرِ تغییرِ زمان/تکرار یا برگرداندن از لغو (Tagِ «invu-» از sp_Push_Enqueue) — بدونِ عنوانِ جلسه
        'INVITE_UPDATE' => 'یکی از جلسه‌هایتان تغییر کرد؛ لطفاً دوباره پاسخ دهید.',
        'CANCEL' => 'یکی از جلسه‌هایتان لغو شد.', // لغو یا حذفِ جلسه (پچِ ۱۱۳) — بدونِ عنوان
        // توضیح، ضمیمه، تغییرِ وضعیت یا پاسخ به دعوت رویِ رویداد (پچِ ۱۳۰) — بدونِ عنوانِ رویداد
        'CALEVENT' => 'در یکی از رویدادهایِ تقویمتان توضیح یا تغییرِ تازه‌ای ثبت شد.',
        'TEST' => 'اعلانِ آزمایشی: اعلان‌هایِ این دستگاه کار می‌کند.',
    ];

    /** انواعی که رویِ اعلانِ گوشی دکمهٔ تعویق دارند (یادآوری جدا با rid) — پچِ ۱۳۲ */
    private const SNOOZABLE = ['MESSAGE', 'TASK', 'INVITE', 'CANCEL', 'CALEVENT', 'BROADCAST'];

    /** حداکثر اندازهٔ متنِ JSON (بایت) — با ۶۰+۲۴۰ نویسهٔ فارسی هم بسیار کمتر از سقفِ ~۴ کیلوبایتِ Web Push */
    public const MAX_BYTES = 2048;

    /**
     * @param  object|null  $broadcast  برایِ BROADCAST: {Title, Body}
     * @param  array|null  $reminder  برایِ REMINDER: خروجیِ ReminderContent::for (null = متنِ عمومی)
     * @param  string|null  $messageNumber  برایِ MESSAGE/TASK: شمارهٔ نامه (مثلِ TSK-1405-000050) — در عنوان؛ موضوع همچنان نمی‌آید
     */
    public function make(object $outbox, ?object $broadcast = null, ?array $reminder = null, ?string $messageNumber = null, ?string $eventTitle = null): string
    {
        $kind = (string) $outbox->Kind;
        $headline = null; // عنوانِ خاصِ این اعلان — خطِ اولِ متن
        if (in_array($kind, ['MESSAGE', 'TASK'], true) && $messageNumber !== null && trim($messageNumber) !== '') {
            $headline = ($kind === 'TASK' ? 'وظیفهٔ ' : 'پیامِ ') . mb_substr(trim($messageNumber), 0, 40);
        }
        // دعوت، لغو یا فعالیت رویِ رویداد: موضوعِ رویداد (رویدادِ خصوصی را فراخوان null می‌دهد)
        if (in_array($kind, ['INVITE', 'CANCEL', 'CALEVENT'], true) && $eventTitle !== null && trim($eventTitle) !== '') {
            $headline = 'رویداد: ' . ReminderContent::truncate(trim($eventTitle), ReminderContent::TITLE_MAX);
        }
        $body = self::BODIES[$kind] ?? self::BODIES['MESSAGE'];
        if ($kind === 'INVITE' && str_starts_with((string) $outbox->Tag, 'invu-')) {
            $body = self::BODIES['INVITE_UPDATE'];
        }
        $snoozed = (string) ($outbox->SourceType ?? '') === 'SNOOZE';
        if ($snoozed) {
            // پچِ ۱۳۲: «بعداً یادآوری کن» — همان متنِ عمومیِ نوع (برایِ اعلانِ عمومی هم بدونِ متنِ مدیر)
            $body = 'یادآوریِ دوباره: ' . ($kind === 'BROADCAST' ? 'یک اعلانِ عمومی دارید.' : $body);
        } elseif ($kind === 'BROADCAST') {
            if (! $broadcast) {
                throw new \RuntimeException('محتوایِ اعلانِ عمومی پیدا نشد.');
            }
            $headline = PushBroadcastText::title($broadcast->Title) ?: null;
            $body = PushBroadcastText::body($broadcast->Body);
        }
        if ($kind === 'REMINDER' && $reminder !== null) {
            if ($reminder['isPrivate']) {
                $body = self::BODIES['REMINDER_PRIVATE']; // رویدادِ خصوصی: عنوان/متن رویِ صفحهٔ قفل نمی‌آید
            } elseif ($reminder['title'] !== '') {
                $headline = 'یادآوری: ' . ReminderContent::truncate($reminder['title'], ReminderContent::TITLE_MAX);
                $body = $reminder['description'] !== null
                    ? ReminderContent::truncate($reminder['description'], ReminderContent::BODY_MAX)
                    : ($reminder['startsAt'] !== null ? 'شروع: ' . ReminderContent::jalaliDateTime($reminder['startsAt']) : self::BODIES['REMINDER']);
            }
        }
        $url = (string) $outbox->TargetUrl;
        if ($url === '' || $url[0] !== '/' || str_starts_with($url, '//')) {
            $url = '/dashboard'; // فقط مسیرِ نسبیِ همین برنامه
        }

        $payload = json_encode([
            'v' => 1,
            'id' => (string) $outbox->PushOutboxID,
            'tag' => (string) $outbox->Tag,
            'kind' => $kind,
            ...(isset($outbox->UserID) ? ['recipient' => (int) $outbox->UserID] : []),
            'title' => $this->brandTitle(),
            // دستگاه‌هایِ اپل (وب‌اپِ نصب‌شده) خودشان «from نامِ برنامه» (= نامِ شرکت) را زیرِ عنوان می‌گذارند؛
            // Service Worker آن‌جا فقط همین نامِ نرم‌افزار را عنوان می‌کند تا نامِ شرکت دو بار نیاید
            'app' => self::TITLE,
            'body' => $headline !== null ? $headline . "\n" . $body : $body,
            'url' => $url,
            // پچِ ۱۳۱: شناسهٔ یادآوری برایِ دکمه‌هایِ «… دقیقه بعد» (Service Worker صفحهٔ تقویم را با ?snooze= باز می‌کند)
            ...($kind === 'REMINDER' ? ['rid' => (string) $outbox->SourceID] : []),
            // پچِ ۱۳۲: بقیهٔ انواع هم «… دقیقه بعد» دارند (Service Worker با شناسهٔ همین ردیفِ Push ثبت می‌کند)
            ...(in_array($kind, self::SNOOZABLE, true) ? ['snz' => 1] : []),
        ], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);

        if ($payload === false || strlen($payload) > self::MAX_BYTES) {
            throw new \RuntimeException('محتوایِ اعلان از سقفِ مجاز بزرگ‌تر است.');
        }

        return $payload;
    }

    /** «راگا ۳۶۰ — نامِ شرکت»؛ بدونِ نامِ شرکت (یا خطایِ پایگاه‌داده) فقط «راگا ۳۶۰» */
    public function brandTitle(): string
    {
        if ($this->brandTitle !== null) {
            return $this->brandTitle;
        }
        $name = '';
        try {
            $company = DB::select('EXEC sp_GetCompany')[0] ?? null;
            $name = trim((string) ($company->Name ?? '')) ?: trim((string) ($company->SiteTitle ?? ''));
        } catch (\Throwable) {
            $name = '';
        }

        return $this->brandTitle = $name !== '' ? self::TITLE . ' — ' . mb_substr($name, 0, 60) : self::TITLE;
    }

    /** گزینه‌هایِ پروتکل: TTL، اولویت و Topic (یک اعلانِ تحویل‌نشده با Topicِ یکسان جایگزین می‌شود) */
    public function options(object $outbox, ?int $expiresInSeconds = null): array
    {
        $kind = (string) $outbox->Kind;
        $ttl = (array) config('push.ttl_seconds', []);
        $seconds = (int) ($ttl[$kind] ?? 86400);
        if ($expiresInSeconds !== null) {
            // پچِ ۱۱۳: اعلان پس از پایانِ جلسه به دستگاه نرسد (حداقل ۶۰ ثانیه برایِ تحویل)
            $seconds = min($seconds, max(60, $expiresInSeconds));
        }

        return [
            'TTL' => $seconds,
            'urgency' => $kind === 'REMINDER' ? 'high' : 'normal',
            'topic' => self::topic((string) $outbox->Tag),
        ];
    }

    /**
     * Topic: همیشه MD5ِ Tag (دقیقاً ۳۲ نویسهٔ hex). RFC 8030 تا ۳۲ نویسهٔ base64url (با «-» و «_») را مجاز می‌داند، اما سرویسِ
     * Pushِ اپل (iPhone/iPad/Safari) سخت‌گیرتر است و با 400 BadWebPushTopic رد کرد: هر Topicِ دارایِ «-» (مثلِ msg-1)
     * و Topicِ کوتاه (bcx61، ۵ نویسه)؛ ۶ نویسه به بالا و MD5ِ ۳۲نویسه‌ای پذیرفته شد (پاسخِ واقعیِ web.push.apple.com، ۲۰۲۶-۱۰-۱۸).
     * طولِ ثابت و فقط حروف/ارقام هر دو قاعده را پوشش می‌دهد؛ Tagِ یکسان → Topicِ یکسان (جایگزینیِ اعلانِ تحویل‌نشده حفظ می‌شود).
     */
    public static function topic(string $tag): string
    {
        return md5($tag);
    }
}
