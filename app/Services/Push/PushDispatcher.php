<?php

namespace App\Services\Push;

use App\Services\Calendar\CalendarReminderRoller;
use App\Services\Calendar\ReminderContent;
use App\Services\Push\Contracts\PushTransport;
use Illuminate\Support\Facades\Log;

/**
 * پردازشگرِ دقیقه‌ایِ Outbox: صف‌بندی → Claimِ اتمیک → ارسال به هر دستگاه → ثبتِ نتیجه.
 *
 * تحویل «حداقل یک‌بار» است: اگر پردازش بعد از پذیرشِ اعلان توسطِ سرویسِ Push و قبل از ثبتِ نتیجه متوقف شود،
 * ردیفِ ارسال در وضعیتِ SENDING می‌ماند و پس از انقضایِ Lease دوباره ارسال می‌شود. Tagِ ثابت و کنترلِ تکرار در
 * Service Worker اعلانِ تکراری را در دستگاه جایگزین/حذف می‌کند؛ Exactly-once تضمین نمی‌شود.
 */
class PushDispatcher
{
    public function __construct(
        private PushStore $store,
        private PushTransport $transport,
        private PushPayloadFactory $payloads,
    ) {
    }

    public static function workerName(): string
    {
        return mb_substr((gethostname() ?: 'host') . ':' . getmypid() . ':' . bin2hex(random_bytes(3)), 0, 100);
    }

    /** @return array<string, int|string> آمارِ همین اجرا */
    public function run(?string $worker = null): array
    {
        $worker ??= self::workerName();
        $stats = ['queuedNotifications' => 0, 'queuedReminders' => 0, 'queuedInvites' => 0, 'queuedCancels' => 0, 'queuedEventNotices' => 0, 'queuedSnoozes' => 0, 'rolledReminders' => 0, 'processed' => 0, 'sent' => 0, 'retry' => 0, 'failed' => 0, 'expired' => 0, 'skipped' => 0];

        $state = $this->store->heartbeat($worker);
        if (! config('push.enabled')) {
            return ['status' => 'disabled-config'] + $stats;
        }
        if ((int) ($state->IsEnabled ?? 0) !== 1 || empty($state->ActivatedAt)) {
            return ['status' => 'not-activated'] + $stats;
        }

        // پچِ ۱۱۳: یادآوریِ تکرارشونده‌ای که وقوعش گذشته (کاربر «دیدم» نزده) پیش از صف‌بندی به وقوعِ بعدی می‌رود
        $stats['rolledReminders'] = app(CalendarReminderRoller::class)->roll();
        $q = $this->store->enqueue(config('push.max_age_minutes'));
        $stats['queuedNotifications'] = (int) ($q->NotificationsQueued ?? 0);
        $stats['queuedReminders'] = (int) ($q->RemindersQueued ?? 0);
        $stats['queuedInvites'] = (int) ($q->InvitesQueued ?? 0);
        $stats['queuedCancels'] = (int) ($q->CancelsQueued ?? 0);
        $stats['queuedEventNotices'] = (int) ($q->EventNoticesQueued ?? 0); // پچِ ۱۳۰
        $stats['queuedSnoozes'] = (int) ($q->SnoozesQueued ?? 0); // پچِ ۱۳۲

        $deadline = microtime(true) + (int) config('push.run_budget_seconds', 50);
        while (microtime(true) < $deadline) {
            $batch = $this->store->claimBatch($worker, (int) config('push.batch_size', 50), (int) config('push.lease_seconds', 300));
            if (! $batch) {
                break;
            }
            foreach ($batch as $row) {
                $this->processOne($row, $worker, $stats);
                $stats['processed']++;
            }
        }

        return ['status' => 'ok'] + $stats;
    }

    private function processOne(object $row, string $worker, array &$stats): void
    {
        $id = (int) $row->PushOutboxID;
        $check = $this->store->checkOutbox($id, $worker);
        $validity = $check->Validity;
        if ($validity === 'LEASE_LOST') {
            Log::channel('push')->warning('push: lease lost before send', ['outbox' => $id]);

            return;
        }
        if ($validity !== 'OK') {
            $this->store->completeOutbox($id, $worker, $validity);
            $stats['skipped']++;

            return;
        }

        $targets = $this->store->targets($id, $worker);
        if (! $targets) {
            // اولین تلاش بدونِ دستگاه = کاربر اشتراک ندارد؛ تلاش‌هایِ بعدی = همهٔ دستگاه‌ها قبلاً تعیین‌تکلیف شده‌اند
            $this->store->completeOutbox($id, $worker, (int) $row->Attempts <= 1 ? 'SKIPPED_NO_SUBSCRIPTION' : 'DONE');
            $stats['skipped']++;

            return;
        }

        $broadcast = null;
        if ((string) $row->SourceType === 'BROADCAST') {
            $broadcast = $this->store->broadcastContent((int) $row->SourceID);
            if (! $broadcast) {
                $this->store->completeOutbox($id, $worker, 'SKIPPED_INVALID');
                $stats['skipped']++;

                return;
            }
        }

        $validator = PushEndpointValidator::fromConfig();
        // یادآوری: موضوع و متن (فقط برایِ صاحبِ یادآوری و با همان دسترسیِ جزئیاتِ رویداد) — قابلِ خاموش کردن با PUSH_REMINDER_DETAILS
        $reminder = null;
        $isCrmFollowUp = false;
        if ((string) $row->SourceType === 'REMINDER') {
            $recipient = (int) $row->UserID;
            $r = $this->store->reminder((int) $row->SourceID, $recipient);
            if (!$r) {
                $this->store->completeOutbox($id, $worker, 'SKIPPED_ACKNOWLEDGED');
                $stats['skipped']++;

                return;
            }
            $isCrmFollowUp = $r->EntityType === 'CALENDAR_EVENT' && $this->store->isCrmFollowUpEvent((int) $r->EntityID);
            if (config('push.reminder_details', true)) {
                $reminder = ReminderContent::for($r, $recipient);
            }
        }
        // نامه/وظیفه (اعلانِ عادی یا تعویق‌شده): شمارهٔ نامه در عنوان — مسیرِ /messages/{id} را خودِ sp_Push_Enqueue ساخته است
        $messageNumber = null;
        if (in_array((string) $row->Kind, ['MESSAGE', 'TASK'], true) && preg_match('#^/messages/(\d+)$#', (string) $row->TargetUrl, $m)) {
            $messageNumber = $this->store->messageNumber((int) $m[1], (int) $row->UserID);
        }
        // دعوت/لغو/فعالیتِ رویداد (و تعویقِ آن‌ها): موضوعِ رویداد در خطِ اول — همان کلیدِ PUSH_REMINDER_DETAILS؛ خصوصی عمومی می‌ماند
        $eventTitle = config('push.reminder_details', true) ? $this->store->eventTitle($row) : null;
        $payload = $this->payloads->make($row, $broadcast, $reminder, $messageNumber, $eventTitle);
        $options = $this->payloads->options($row, $check->ExpiresInSeconds);
        $retry = false;
        $retryAfter = null;
        $lastError = null;
        $recheckReminder = in_array((string) $row->SourceType, ['REMINDER', 'SNOOZE'], true);

        foreach ($targets as $t) {
            if ($recheckReminder) {
                $validity = $this->store->checkOutbox($id, $worker)->Validity;
                if ($validity === 'OK' && $isCrmFollowUp && !$this->store->canViewCrmFollowUp((int) $row->UserID)) {
                    $validity = 'SKIPPED_INVALID';
                }
                if ($validity !== 'OK') {
                    if ($validity !== 'LEASE_LOST') {
                        $this->store->completeOutbox($id, $worker, $validity);
                    }
                    $stats['skipped']++;

                    return;
                }
            }
            $subId = (int) $t->PushSubscriptionID;
            if (! $this->store->beginDelivery($id, $subId, $worker)) {
                continue; // Lease از دست رفته یا این دستگاه قبلاً تعیین‌تکلیف شده
            }
            if (! $validator->isAllowed($t->Endpoint)) {
                $this->store->recordDelivery($id, $subId, $worker, PushResult::FAILED, null, 'endpoint host not allowed');
                $this->store->disableSubscription($subId, 'INVALID_ENDPOINT');
                $stats['failed']++;
                continue;
            }

            $result = $this->transport->send([
                'endpoint' => (string) $t->Endpoint,
                'p256dh' => (string) $t->P256dh,
                'auth' => (string) $t->AuthSecret,
                'contentEncoding' => (string) $t->ContentEncoding,
            ], $payload, $options);

            $this->store->recordDelivery($id, $subId, $worker, $result->status, $result->httpStatus, $result->error);
            $stats[strtolower($result->status)]++;

            if ($result->status === PushResult::RETRY) {
                $retry = true;
                $lastError = $result->error;
                if ($result->retryAfterSeconds !== null) {
                    $retryAfter = max($retryAfter ?? 0, $result->retryAfterSeconds);
                }
            } elseif ($result->status !== PushResult::SENT) {
                Log::channel('push')->info('push: delivery not accepted', ['outbox' => $id, 'subscription' => $subId, 'status' => $result->status, 'http' => $result->httpStatus]);
            }
        }

        if ($retry) {
            $attempts = (int) $row->Attempts;
            if ($attempts >= (int) config('push.max_attempts', 5)) {
                $this->store->completeOutbox($id, $worker, 'DONE', null, 'max attempts reached: ' . $lastError);

                return;
            }
            $this->store->completeOutbox($id, $worker, 'RETRY', $this->retryDelay($attempts, $retryAfter), $lastError);

            return;
        }

        $this->store->completeOutbox($id, $worker, 'DONE');
    }

    /** فاصلهٔ افزایشی (۱، ۲، ۴، … دقیقه، حداکثر یک ساعت)؛ Retry-Afterِ سرویس اگر بیشتر باشد رعایت می‌شود */
    public function retryDelay(int $attempts, ?int $retryAfter): int
    {
        $base = (int) config('push.backoff_base_seconds', 60);
        $max = (int) config('push.backoff_max_seconds', 3600);
        $delay = min($max, $base * (2 ** max(0, $attempts - 1)));

        return max($delay, min($retryAfter ?? 0, 86400));
    }
}
