<?php

namespace App\Http\Controllers;

use App\Services\RequestPermissions;

use App\Services\AttachmentDownload;

use App\Services\Message\MessageAccessChecker;
use App\Services\Message\MessageComposer;
use App\Services\Message\UnreadMessages;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Crypt;
use Illuminate\Contracts\Encryption\DecryptException;
use Illuminate\Support\Facades\Log;
use App\Services\AttachmentBatch;
use Inertia\Inertia;

class MessageController extends Controller
{
    public function __construct(
        private MessageAccessChecker $access,
        private MessageComposer $composer,
    ) {
    }

    /**
     * لیست اولویت‌های فعال پیام (برای فیلترها و فرم ارسال)
     */
    private function activePriorities(): array
    {
        return DB::select(
            'EXEC sp_GetMsgPriorities @SearchText = ?, @IsActive = ?',
            [null, 1]
        );
    }

    /**
     * اعلان‌هایِ خوانده‌نشدهٔ کاربرِ جاری (یک ردیف به‌ازایِ هر نامه، تازه‌ترین تغییر) برایِ اعلانِ زندهٔ داخلِ برنامه.
     * شمارنده همان قاعدهٔ زنگولهٔ سربرگ است (تعدادِ نامه‌هایِ دارایِ تغییرِ خوانده‌نشده).
     */
    public function recentNotifications(Request $request, UnreadMessages $unread)
    {
        $rows = array_values(array_filter(
            DB::select('EXEC sp_GetUserNotifications @UserID = ?', [(int) Auth::id()]),
            fn ($r) => ! (int) $r->IsRead,
        ));

        $summary = $unread->summary($request);
        return response()->json([
            'unreadCount' => $summary['total'],
            'unreadMessageSummary' => $summary,
            'notifications' => array_map(fn ($r) => [
                'UserNotificationID' => (int) $r->UserNotificationID,
                'MessageID' => (int) $r->MessageID,
                'MessageNumber' => $r->MessageNumber,
                'Subject' => $r->Subject,
                'MessageTypeName' => $r->MessageTypeName,
            ], array_slice($rows, 0, 10)),
        ])->header('Cache-Control', 'private, no-store');
    }

    public function index(Request $request, string $mode = 'inbox')
    {
        return $this->cartable($request, $mode === 'sent' ? 'sent' : 'inbox');
    }

    public function archive(Request $request)
    {
        return $this->cartable($request, 'archive');
    }

    private function cartable(Request $request, string $mode)
    {
        $filter = $request->validate([
            'category' => 'sometimes|in:task,workflow,info',
            'search' => 'nullable|string|max:200',
            'templates' => 'sometimes|array|max:100',
            'templates.*' => 'integer|min:1',
            'statuses' => 'sometimes|array|max:100',
            'statuses.*' => 'integer|min:1',
            'priorities' => 'sometimes|array|max:100',
            'priorities.*' => 'integer|min:1',
            'open' => 'sometimes|boolean',
            'page' => 'sometimes|integer|between:1,100000',
            'size' => 'sometimes|integer|in:10,20,50,100',
            'sort' => 'sometimes|in:date,template,subject,priority',
            'ascending' => 'sometimes|boolean',
        ]);
        $category = $filter['category'] ?? 'task';
        $page = (int) ($filter['page'] ?? 1);
        $size = (int) ($filter['size'] ?? 20);
        $filter['ascending'] = $request->boolean('ascending');
        $filter['open'] = $mode === 'archive' && $request->boolean('open');
        $row = DB::selectOne(
            'EXEC dbo.sp_GetPersonalCartablePage @UserID=?, @Mode=?, @Category=?, @Search=?,
                @TemplateIDs=?, @StatusIDs=?, @PriorityIDs=?, @OpenOnly=?, @Page=?, @PageSize=?, @Sort=?, @Ascending=?',
            [
                Auth::id(), $mode, $category, $filter['search'] ?? null,
                json_encode($filter['templates'] ?? [], JSON_THROW_ON_ERROR),
                json_encode($filter['statuses'] ?? [], JSON_THROW_ON_ERROR),
                json_encode($filter['priorities'] ?? [], JSON_THROW_ON_ERROR),
                (int) $filter['open'], $page, $size, $filter['sort'] ?? 'date', (int) $filter['ascending'],
            ],
        );
        $decode = fn (string $key): array => json_decode($row->$key ?? '[]', true, flags: JSON_THROW_ON_ERROR);
        $messages = $decode('Items');
        $counts = $decode('Counts');
        if ($mode === 'inbox') {
            app(UnreadMessages::class)->rememberCartableCounts($request, $counts);
        }
        if ($mode === 'sent') {
            foreach ($messages as &$message) {
                $recipients = $message['Recipients'] ?? [];
                $message['Recipients'] = is_string($recipients)
                    ? json_decode($recipients, true, flags: JSON_THROW_ON_ERROR) ?? []
                    : $recipients;
            }
            unset($message);
        }

        return Inertia::render('Messages/PersonalCartable', [
            'mode' => $mode,
            'category' => $category,
            'messages' => $messages,
            'counts' => $counts,
            'templates' => $decode('Templates'),
            'statuses' => $decode('Statuses'),
            'priorities' => $decode('Priorities'),
            'total' => (int) $row->Total,
            'page' => $page,
            'size' => $size,
            'filters' => $filter,
        ]);
    }

    public function markSeen(Request $request, int $id)
    {
        $validated = $request->validate(['token' => 'required|string|max:2048']);
        try {
            [$messageId, $userId, $version, $notificationId] = explode(':', Crypt::decryptString($validated['token']));
        } catch (DecryptException) {
            abort(403);
        }
        abort_unless((int) $messageId === $id && (int) $userId === (int) Auth::id(), 403);

        $result = DB::selectOne('EXEC dbo.sp_MarkPersonalCartableMessageSeen ?, ?, ?, ?', [
            $userId, $id, $version, $notificationId,
        ]);
        abort_unless((bool) ($result->Accepted ?? false), 403);

        return response()->noContent();
    }

    public function create()
    {
        $userId = Auth::id();

        $messageTypes = DB::select('EXEC sp_GetMessageTypes @SearchText = NULL, @IsActive = 1');
        $targets = DB::select('EXEC sp_GetSendTargets @UserID = ?, @IsTask = 0', [$userId]);
        $taskUnits = DB::select('EXEC sp_GetSendTargets @UserID = ?, @IsTask = 1', [$userId]);
        $priorities = $this->activePriorities();

        return Inertia::render('Messages/Create', [
            'messageTypes' => $messageTypes,
            'priorities' => $priorities,
            'targets' => $targets,
            'taskUnits' => $taskUnits,
        ]);
    }

    public function store(Request $request)
    {
        $validated = $request->validate([
            'MessageTypeID' => 'required|integer',
            'msgPriorityID' => 'required|integer',
            'Subject' => 'required|string|max:500',
            'MessageText' => 'nullable|string',
            'RecipientType' => 'required|in:1,2,3',
            'RecipientUserIDs' => 'nullable|array',
            'RecipientUserIDs.*' => 'integer',
            'CopyUserIDs' => 'nullable|array',
            'CopyUserIDs.*' => 'integer',
            'CopyDescription' => 'nullable|string|max:1000',
            'DueDate' => 'nullable|date',
            'attachments' => 'nullable|array',
            'attachments.*' => 'file|max:10240',
            'attachment_descriptions' => 'sometimes|array',
            'attachment_descriptions.*' => 'nullable|string|max:1000',
            'RequestID' => 'nullable|uuid',
        ], [
            'msgPriorityID.required' => 'انتخاب اولویت پیام الزامی است.',
        ]);

        $fields = [
            'MessageTypeID'    => $validated['MessageTypeID'],
            'msgPriorityID'    => $validated['msgPriorityID'],
            'Subject'          => $validated['Subject'],
            'MessageText'      => $validated['MessageText'] ?? null,
            'RecipientType'    => (int) $validated['RecipientType'],
            'RecipientUserIDs' => $validated['RecipientUserIDs'] ?? null,
            'CopyUserIDs'      => $validated['CopyUserIDs'] ?? null,
            'CopyDescription'  => $validated['CopyDescription'] ?? null,
            'SenderUserID'     => Auth::id(),
            'CreateUserID'     => Auth::id(),
            'DueDate'          => $validated['DueDate'] ?? null,
            'RequestID'        => $validated['RequestID'] ?? null,
        ];

        $files = $request->file('attachments', []);
        $descriptions = AttachmentBatch::descriptionsFor($files, $validated['attachment_descriptions'] ?? [], 'attachment_descriptions');
        $result = $files === []
            ? $this->composer->insert($fields)
            : AttachmentBatch::store($files, 'messages/uploads', function (array $prepared) use ($fields) {
                $result = $this->composer->insert($fields);
                if (!$result['success']) {
                    throw \Illuminate\Validation\ValidationException::withMessages([
                        'Subject' => $result['message'] ?? 'خطا در ارسال پیام',
                    ]);
                }
                if ($result['replayed']) {
                    AttachmentBatch::scheduleDiscard($prepared);
                    DB::afterCommit(fn () => AttachmentBatch::discard($prepared, alreadyScheduled: true));
                } else {
                    $this->composer->attachFiles((int) $result['messageId'], $prepared, (int) $fields['CreateUserID']);
                }

                return $result;
            }, $descriptions);

        if (! $result['success']) {
            return back()->withErrors([
                'Subject' => $result['message'] ?? 'خطا در ارسال پیام',
            ]);
        }

        return redirect()->route('messages.index')
            ->with('success', $result['message']);
    }

    public function show($id)
    {
        $id = (int) $id;
        $state = DB::selectOne('EXEC dbo.sp_GetPersonalCartableMessageState ?, ?', [Auth::id(), $id]);
        abort_unless($state !== null, 403, 'شما به این پیام دسترسی ندارید.');
        $token = Crypt::encryptString(implode(':', [$id, Auth::id(), $state->Revision, $state->NotificationID]));

        $header = DB::select('EXEC dbo.sp_GetMessageHeader @MessageID = ?, @ViewerID = ?', [$id, Auth::id()]);
        $message = $header[0] ?? null;

        if (!$message) {
            return redirect()->route('messages.index')
                ->with('error', 'پیام مورد نظر یافت نشد');
        }

        $details = DB::select('EXEC sp_GetMessageDetailsList @MessageID = ?', [$id]);
        $copies = DB::select('EXEC sp_GetMessageCopiesList @MessageID = ?', [$id]);
        $attachments = DB::select('EXEC sp_GetMessageAttachmentsList @MessageID = ?', [$id]);
        $statuses = DB::select('EXEC sp_GetMessageStatuses @SearchText = NULL, @IsActive = 1');
        $priorities = $this->activePriorities();

        $users = DB::select('EXEC sp_GetForwardTargets @UserID = ?', [Auth::id()]);

        $comments = DB::select('EXEC sp_GetMessageComments @MessageID = ?', [$id]);

        if ($comments !== []) {
            $commentIds = array_map(fn ($comment) => (int) $comment->MessageCommentID, $comments);
            $byComment = collect(DB::select('EXEC dbo.sp_GetMessageCommentAttachmentsBatch ?', [
                json_encode($commentIds, JSON_THROW_ON_ERROR),
            ]))->groupBy('MessageCommentID');
            foreach ($comments as $comment) {
                $comment->attachments = $byComment->get($comment->MessageCommentID, collect())->all();
            }
        }

        $lastDetail = !empty($details) ? $details[count($details) - 1] : null;
        $currentUserId = Auth::id();

        $isLastRecipient = $lastDetail && (int) $lastDetail->ToUserID === (int) $currentUserId;
        $isTask = $message->MessageTypeName === 'وظیفه';
        $isWfTask = (bool) ($message->IsWfTask ?? false);

        $perm = DB::select('EXEC sp_CheckMessageCommentPermission @MessageID = ?, @UserID = ?', [$id, $currentUserId]);
        $canComment = !empty($perm) && (int) ($perm[0]->CanComment ?? 0) === 1;

        // فقط برایِ محاسبهٔ canStartWorkflow — روی workflowPermissions (که مقدارش
        // برایِ پیامِ غیرِ Workflow عمداً [] می‌ماند) هیچ اثری ندارد.
        $wfPermissions = $this->workflowPermissions($currentUserId);

        return Inertia::render('Messages/Show', [
            'message' => $message,
            'cartableSeenToken' => $token,
            'statusRevision' => (string) $state->Revision,
            'details' => $details,
            'copies' => $copies,
            'attachments' => $attachments,
            'statuses' => $statuses,
            'priorities' => $priorities,
            'users' => $users,
            'comments' => $comments,
            'currentUserId' => $currentUserId,
            'isLastRecipient' => $isLastRecipient,
            'isTask' => $isTask,
            'isWfTask' => $isWfTask,
            // فقط کدهایِ WORKFLOW_* — همان الگویِ CalendarController::calendarPermissions().
            // Frontend فقط برایِ UX (پنهان‌کردنِ دکمه‌هایِ Forward/Delegate) از این استفاده می‌کند؛
            // مرجعِ نهاییِ ۴۰۳ همچنان WorkflowApiController::authorizeWorkflow() سمتِ Backend است.
            'workflowPermissions' => $isWfTask ? $wfPermissions : [],
            // آیا دکمهٔ «شروع فرایند» نمایش داده شود — فقط UX؛ اجازهٔ نهایی همچنان
            // در WorkflowRuntimeController::start() (WORKFLOW_START + سایرِ Validationها) است.
            'canStartWorkflow' => !$isWfTask && in_array('WORKFLOW_START', $wfPermissions, true),
            'canComment' => $canComment,
            'canDeleteMessageAttachments' => AttachmentBatch::canDelete(Auth::user())
                && (bool) DB::scalar('EXEC dbo.sp_DeleteMessageAttachment ?, NULL, ?, 1', [$id, $currentUserId]),
        ]);
    }

    /** @return string[] کدهایِ WORKFLOW_* که کاربرِ جاری دارد (سمتِ UX — نه مرجعِ Authorization) */
    private function workflowPermissions(int $userId): array
    {
        $rows = RequestPermissions::rows($userId);

        return collect($rows)
            ->pluck('PermissionCode')
            ->filter(fn ($code) => str_starts_with($code, 'WORKFLOW_'))
            ->values()
            ->all();
    }

    /**
     * نمایش/دانلود یک ضمیمه‌ی اصلی پیام — از طریق خود PHP سرو می‌شود
     * (نه لینک مستقیم nginx/storage) تا مشکل symlink بین کانتینرها دور زده شود
     * و فقط فرستنده/گیرنده/رونوشت‌گیرنده‌های پیام دسترسی داشته باشند.
     */
    public function downloadAttachment(int $id, int $attachmentId)
    {
        if (DB::selectOne('EXEC dbo.sp_GetPersonalCartableMessageState ?, ?', [Auth::id(), $id]) === null) {
            abort(403, 'شما به این پیام دسترسی ندارید.');
        }

        $attachments = DB::select('EXEC sp_GetMessageAttachmentsList @MessageID = ?', [$id]);
        $attachment = collect($attachments)->firstWhere('MessageAttachmentID', $attachmentId);

        if (!$attachment) {
            abort(404, 'فایل مورد نظر یافت نشد.');
        }

        return AttachmentDownload::open('public', $attachment->FilePath, $attachment->FileName);
    }

    /**
     * نمایش/دانلود یک ضمیمه‌ی مربوط به یک نظر (کامنت) پیام
     */
    public function downloadCommentAttachment(int $id, int $commentId, int $attachmentId)
    {
        if (DB::selectOne('EXEC dbo.sp_GetPersonalCartableMessageState ?, ?', [Auth::id(), $id]) === null) {
            abort(403, 'شما به این پیام دسترسی ندارید.');
        }

        $comments = DB::select('EXEC sp_GetMessageComments @MessageID = ?', [$id]);
        abort_unless(collect($comments)->contains(fn ($comment) => (int) $comment->MessageCommentID === $commentId), 404);

        $attachments = DB::select('EXEC sp_GetMessageCommentAttachments @MessageCommentID = ?', [$commentId]);
        $attachment = collect($attachments)->firstWhere('MessageCommentAttachmentID', $attachmentId);

        if (!$attachment) {
            abort(404, 'فایل مورد نظر یافت نشد.');
        }

        return AttachmentDownload::open('public', $attachment->FilePath, $attachment->FileName);
    }

    public function destroyAttachment(Request $request, int $id, int $attachmentId)
    {
        AttachmentBatch::authorizeDeletion($request->user());
        $actor = (int) Auth::id();
        AttachmentBatch::deletePublic('message', $actor, $id, $attachmentId,
            fn () => DB::selectOne('EXEC dbo.sp_DeleteMessageAttachment ?, ?, ?', [$id, $attachmentId, $actor]));

        return response()->json(['success' => true, 'message' => 'پیوست حذف شد.']);
    }

    public function destroyCommentAttachment(Request $request, int $id, int $commentId, int $attachmentId)
    {
        AttachmentBatch::authorizeDeletion($request->user());
        $actor = (int) Auth::id();
        AttachmentBatch::deletePublic('message-comment', $actor, $commentId, $attachmentId,
            fn () => DB::selectOne('EXEC dbo.sp_DeleteMessageCommentAttachment ?, ?, ?, ?', [$id, $commentId, $attachmentId, $actor]));

        return response()->json(['success' => true, 'message' => 'پیوست حذف شد.']);
    }

    public function updateAttachmentDescription(Request $request, int $id, int $attachmentId)
    {
        return $this->editAttachmentDescription($request, $id, $attachmentId);
    }

    public function updateCommentAttachmentDescription(Request $request, int $id, int $commentId, int $attachmentId)
    {
        return $this->editAttachmentDescription($request, $id, $attachmentId, $commentId);
    }

    private function editAttachmentDescription(Request $request, int $id, int $attachmentId, ?int $commentId = null)
    {
        $userId = (int) Auth::id();
        abort_unless(DB::selectOne('EXEC dbo.sp_GetPersonalCartableMessageState ?, ?', [$userId, $id]), 403);
        $input = $request->validate([
            'description' => 'present|nullable|string|max:1000',
            'expectedDescription' => 'present|nullable|string|max:1000',
        ]);
        if ($commentId === null) {
            $rows = DB::select('EXEC dbo.sp_GetMessageAttachmentsList ?', [$id]);
            $item = collect($rows)->firstWhere('MessageAttachmentID', $attachmentId);
            $command = 'EXEC dbo.sp_UpdateMessageAttachmentDescription ?, ?, ?, ?, ?';
            $scope = [$id];
        } else {
            $comments = DB::select('EXEC dbo.sp_GetMessageComments @MessageID = ?', [$id]);
            abort_unless(collect($comments)->contains(fn ($row) => (int) $row->MessageCommentID === $commentId), 404);
            $rows = DB::select('EXEC dbo.sp_GetMessageCommentAttachments ?', [$commentId]);
            $item = collect($rows)->firstWhere('MessageCommentAttachmentID', $attachmentId);
            $command = 'EXEC dbo.sp_UpdateMessageCommentAttachmentDescription ?, ?, ?, ?, ?, ?';
            $scope = [$id, $commentId];
        }
        abort_unless($item, 404);
        abort_unless((int) $item->CreateUser === $userId, 403);
        $result = DB::selectOne($command, [...$scope, $attachmentId, $userId, $input['description'], $input['expectedDescription']]);
        abort_unless((int) ($result->Updated ?? 0) === 1, 409, 'توضیح پیوست تغییر کرده است. صفحه را تازه‌سازی کنید.');

        return response()->json(['success' => true, 'message' => 'توضیح پیوست ذخیره شد.']);
    }

    /**
     * آیا کاربر جاری در این پیام نقشی دارد؟ (فرستنده، گیرنده یا رونوشت)
     * منطقِ واقعی در MessageAccessChecker است — مشترک با مسیرِ Start Workflow.
     */
    private function isMessageParticipant(int $messageId): bool
    {
        $userId = Auth::id();
        if (!$userId) {
            return false;
        }

        return $this->access->isParticipant($messageId, (int) $userId);
    }

    public function changeStatus(Request $request, $id)
    {
        $id = (int) $id;

        $validated = $request->validate([
            'MessageStatusID' => 'required|integer',
            'Description' => 'nullable|string|max:1000',
            'ExpectedRevision' => 'nullable|integer|min:0',
        ]);

        $userId = (int) Auth::id();
        $statusId = (int) $validated['MessageStatusID'];
        $revision = $validated['ExpectedRevision'] ?? null;
        if ($statusId === 6 || $revision !== null) {
            $message = DB::selectOne('EXEC dbo.sp_GetMessageHeader @MessageID = ?, @ViewerID = ?', [$id, $userId]);
            abort_unless($message?->MessageTypeName === 'وظیفه' && ! ($message->IsWfTask ?? false), 403);
            $details = DB::select('EXEC dbo.sp_GetMessageDetailsList @MessageID = ?', [$id]);
            $latest = $details === [] ? null : $details[array_key_last($details)];
            abort_unless($latest && (int) $latest->ToUserID === $userId, 403);
        }

        $result = DB::select(
            'EXEC sp_UpdateMessageDetailStatus
                @MessageID = ?, @UserID = ?, @MessageStatusID = ?, @Description = ?, @CreateUser = ?, @ExpectedRevision = ?',
            [
                $id,
                $userId,
                $statusId,
                $validated['Description'] ?? null,
                $userId,
                $revision,
            ]
        );

        $response = (array) ($result[0] ?? []);

        if (empty($response['Success'])) {
            return back()->withErrors([
                'status' => $response['Message'] ?? 'خطا در تغییر وضعیت',
            ]);
        }

        return redirect()->route('messages.show', $id)
            ->with('success', $response['Message']);
    }

    public function forward(Request $request, $id)
    {
        $id = (int) $id;

        $validated = $request->validate([
            'ToUserID' => 'required|integer',
            'Description' => 'nullable|string|max:1000',
            'RequestID' => 'nullable|uuid',
        ]);

        $result = DB::select(
            'EXEC sp_ForwardMessage
                @MessageID = ?, @FromUserID = ?, @ToUserID = ?, @Description = ?, @CreateUser = ?, @RequestID = ?',
            [
                $id,
                Auth::id(),
                $validated['ToUserID'],
                $validated['Description'] ?? null,
                Auth::id(),
                $validated['RequestID'] ?? null,
            ]
        );

        $response = (array) ($result[0] ?? []);
        $json = $request->expectsJson() && !$request->header('X-Inertia');
        if (empty($response['Success'])) {
            $sqlError = (int) ($response['ErrorNumber'] ?? 0);
            $retryable = in_array($sqlError, [1205, 1222], true);
            $message = $response['Message'] ?? 'خطا در ارجاع';
            if ($sqlError !== 0) {
                Log::warning('Message forwarding rolled back.', ['messageId' => (int) $id, 'sqlError' => $sqlError]);
                $message = $retryable ? 'ارجاع ثبت نشد. لطفاً دوباره تلاش کنید.' : 'خطا در ارجاع وظیفه.';
            }
            if ($json) {
                $status = $retryable ? 503 : ($sqlError !== 0 ? 500 : 422);
                return response()->json(['success' => false, 'message' => $message, 'retryable' => $retryable], $status);
            }
            return back()->withErrors([
                'status' => $message,
            ]);
        }

        if ($json) {
            return response()->json(['success' => true, 'message' => $response['Message']]);
        }

        return redirect()->route('messages.show', $id)
            ->with('success', $response['Message']);
    }

    /**
     * ثبت یک نظر و پیوست‌های همان نظر در یک تراکنش.
     */
    public function addComment(Request $request, $id)
    {
        $id = (int) $id;

        $validated = $request->validate([
            'Comment' => 'nullable|string',
            'comment_attachments' => 'nullable|array',
            'comment_attachments.*' => 'file|max:10240',
            'comment_attachment_descriptions' => 'sometimes|array',
            'comment_attachment_descriptions.*' => 'nullable|string|max:1000',
        ]);

        $comment = $validated['Comment'] ?? null;
        $hasComment = $comment !== null && trim($comment) !== '';
        $hasFiles = $request->hasFile('comment_attachments') && count($request->file('comment_attachments')) > 0;

        if (!$hasComment && !$hasFiles) {
            return back()->withErrors([
                'comment' => 'توضیح یا ضمیمه را وارد کنید.',
            ]);
        }

        $useCommentAttachments = array_key_exists('comment_attachment_descriptions', $validated);
        AttachmentBatch::store($request->file('comment_attachments', []), 'messages/' . $id,
            function (array $prepared) use ($id, $hasComment, $comment, $useCommentAttachments) {
                $result = DB::selectOne(
                    'EXEC sp_InsertMessageComment @MessageID = ?, @UserID = ?, @Comment = ?',
                    [$id, Auth::id(), $hasComment ? $comment : 'ضمیمه اضافه شد']
                );
                AttachmentBatch::requireSuccess($result, 'comment');
                $this->composer->attachFiles($id, $prepared, (int) Auth::id(), $useCommentAttachments ? (int) $result->NewCommentID : null);
            },
            $validated['comment_attachment_descriptions'] ?? []
        );

        // پیام موفقیت بر اساس محتوا
        $successMessage = $hasComment && $hasFiles
            ? 'توضیح و ضمیمه با موفقیت ثبت شد.'
            : ($hasComment
                ? 'توضیح با موفقیت ثبت شد.'
                : 'ضمیمه با موفقیت اضافه شد.');

        return redirect()->route('messages.show', $id)
            ->with('success', $successMessage);
    }

    /**
     * افزودن رونوشت جدید به پیام
     */
    public function addCopy(Request $request, $id)
    {
        $id = (int) $id;

        $validated = $request->validate([
            'CopyUserID' => 'required|integer',
            'Description' => 'nullable|string|max:1000',
        ]);

        $result = DB::select(
            'EXEC sp_AddMessageCopy
                @MessageID = ?, @UserID = ?, @CopyUserID = ?, @Description = ?, @CreateUser = ?',
            [
                $id,
                Auth::id(),
                $validated['CopyUserID'],
                $validated['Description'] ?? null,
                Auth::id(),
            ]
        );

        $response = (array) ($result[0] ?? []);

        if (empty($response['Success'])) {
            return back()->withErrors([
                'copy' => $response['Message'] ?? 'خطا در افزودن رونوشت',
            ]);
        }

        return redirect()->route('messages.show', $id)
            ->with('success', $response['Message']);
    }
}
