-- Patch 257: close ordinary tasks without completing them, and retain their history.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF NOT EXISTS (
    SELECT 1 FROM dbo.MessageStatuses
    WHERE MessageStatusID = 6 AND MessageStatusCode = 106
      AND MessageStatusName COLLATE Latin1_General_100_BIN2 = N'انجام نخواهد شد'
      AND DATALENGTH(MessageStatusName) = DATALENGTH(N'انجام نخواهد شد')
)
    THROW 51257, 'The existing task status 106 does not match the expected record.', 1;
UPDATE dbo.MessageStatuses SET IsActive = 1
WHERE MessageStatusID = 6 AND MessageStatusCode = 106 AND IsActive = 0;
GO

CREATE OR ALTER FUNCTION dbo.fn_IsTaskReminderSuppressed
(
    @SourceKind varchar(20),
    @SourceID bigint,
    @DueAt datetime2(7)
)
RETURNS bit
AS
BEGIN
    DECLARE @EventID bigint;
    IF @SourceKind IN ('CALENDAR_EVENT', 'CALEVENT') SET @EventID = @SourceID;
    IF @SourceKind = 'INVITE'
        SELECT @EventID = EventID FROM dbo.CalendarEventAttendees WHERE CalendarEventAttendeeID = @SourceID;
    IF @SourceKind <> 'MESSAGE' AND @EventID IS NULL RETURN 0;

    -- For each related ordinary task, locate its most recent closure and first later transition.
    -- An unsent occurrence whose due time passed before reopening remains suppressed.
    IF EXISTS (
        SELECT 1
        FROM (
            SELECT TRY_CONVERT(int, @SourceID) AS MessageID WHERE @SourceKind = 'MESSAGE'
            UNION ALL
            SELECT TRY_CONVERT(int, EntityID)
            FROM dbo.CalendarEventLinks
            WHERE EventID = @EventID AND LinkType = 'MESSAGE' AND IsActive = 1
        ) source
        JOIN dbo.Messages m ON m.MessageID = source.MessageID
        JOIN dbo.MessageTypes mt ON mt.MessageTypeID = m.MessageTypeID AND mt.MessageTypeCode = 102
        CROSS APPLY (
            SELECT TOP (1) d.CreateDate, d.MessageDetailID
            FROM dbo.MessageDetails d
            WHERE d.MessageID = m.MessageID AND d.MessageStatusID = 6
            ORDER BY d.CreateDate DESC, d.MessageDetailID DESC
        ) closed
        OUTER APPLY (
            SELECT TOP (1) d.CreateDate, d.MessageDetailID
            FROM dbo.MessageDetails d
            WHERE d.MessageID = m.MessageID AND d.MessageStatusID <> 6
              AND (d.CreateDate > closed.CreateDate OR
                   (d.CreateDate = closed.CreateDate AND d.MessageDetailID > closed.MessageDetailID))
            ORDER BY d.CreateDate, d.MessageDetailID
        ) reopened
        WHERE NOT EXISTS (SELECT 1 FROM dbo.WorkflowStepInstances w WHERE w.MessageID = m.MessageID)
          AND (reopened.MessageDetailID IS NULL OR @DueAt <= reopened.CreateDate)
    ) RETURN 1;
    RETURN 0;
END;
GO

ALTER PROCEDURE dbo.sp_UpdateMessageDetailStatus
    @MessageID       INT,
    @UserID          INT,                  -- آخرین گیرنده (تغییردهنده)
    @MessageStatusID INT,                  -- وضعیت جدید
    @Description     NVARCHAR(1000) = NULL, -- توضیح (اختیاری)
    @CreateUser      INT,
    @ExpectedRevision bigint = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Success BIT = 0;
    DECLARE @Message NVARCHAR(500) = N'';
    DECLARE @TargetDetailID INT;
    DECLARE @CurrentStatusID int, @CurrentRecipientID int, @CurrentFromID int;
    DECLARE @OrdinaryTask bit = 0, @CurrentRevision bigint, @ActionTime datetime;

    BEGIN TRY
        -- ---------- اعتبارسنجی ----------
        IF NOT EXISTS (SELECT 1 FROM dbo.Messages WHERE MessageID = @MessageID)
        BEGIN
            SELECT 0 AS Success, N'پیام مورد نظر یافت نشد.' AS Message;
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.MessageStatuses
                       WHERE MessageStatusID = @MessageStatusID AND IsActive = 1)
        BEGIN
            SELECT 0 AS Success, N'وضعیت نامعتبر است.' AS Message;
            RETURN;
        END

        BEGIN TRAN;
        -- Use the same message lock order as sp_ForwardMessage.
        SELECT @OrdinaryTask = CASE WHEN mt.MessageTypeCode = 102 AND NOT EXISTS (
            SELECT 1 FROM dbo.WorkflowStepInstances w WHERE w.MessageID = m.MessageID
        ) THEN 1 ELSE 0 END
        FROM dbo.Messages m WITH (UPDLOCK, HOLDLOCK)
        JOIN dbo.MessageTypes mt ON mt.MessageTypeID = m.MessageTypeID
        WHERE m.MessageID = @MessageID;

        SELECT TOP (1) @CurrentStatusID = MessageStatusID, @CurrentRecipientID = ToUserID,
               @CurrentFromID = FromUserID, @ActionTime = CreateDate
        FROM dbo.MessageDetails WHERE MessageID = @MessageID
        ORDER BY CreateDate DESC, MessageDetailID DESC;

        IF @MessageStatusID = 6 OR (@OrdinaryTask = 1 AND @CurrentStatusID = 6) OR @ExpectedRevision IS NOT NULL
        BEGIN
            IF @OrdinaryTask = 0 OR @UserID IS NULL OR ISNULL(@CurrentRecipientID, 0) <> @UserID
               OR ISNULL(@CreateUser, 0) <> @UserID
               OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
            BEGIN COMMIT; SELECT 0 AS Success, N'فقط آخرین گیرندهٔ مجاز می‌تواند وضعیت این وظیفه را تغییر دهد.' AS Message; RETURN; END;

            SELECT @CurrentRevision = Revision FROM dbo.MessageCartableRevisions WITH (UPDLOCK, HOLDLOCK)
            WHERE MessageID = @MessageID;
            IF @ExpectedRevision IS NULL OR @ExpectedRevision <> ISNULL(@CurrentRevision, 0)
            BEGIN COMMIT; SELECT 0 AS Success, N'وضعیت وظیفه تغییر کرده است. صفحه را تازه‌سازی کنید.' AS Message; RETURN; END;

            IF @CurrentStatusID = 6 AND @MessageStatusID = 2
            BEGIN COMMIT; SELECT 0 AS Success, N'پیش از ارجاع، وظیفه را بازگشایی کنید.' AS Message; RETURN; END;
        END;

        SELECT TOP (1) @TargetDetailID = MessageDetailID
        FROM dbo.MessageDetails WHERE MessageID = @MessageID AND ToUserID = @UserID
        ORDER BY CreateDate DESC, MessageDetailID DESC;
        IF @TargetDetailID IS NULL
        BEGIN COMMIT; SELECT 0 AS Success, N'این پیام برای شما ثبت نشده است.' AS Message; RETURN; END;

        IF @OrdinaryTask = 1 AND (@MessageStatusID = 6 OR EXISTS (
            SELECT 1 FROM dbo.MessageDetails WHERE MessageID = @MessageID AND MessageStatusID = 6
        ))
        BEGIN
            IF @CurrentRecipientID <> @UserID OR @CurrentRecipientID IS NULL
            BEGIN COMMIT; SELECT 0 AS Success, N'فقط آخرین گیرندهٔ مجاز می‌تواند وضعیت این وظیفه را تغییر دهد.' AS Message; RETURN; END;

            -- Keep the previous status, reason and timestamps, including the reopening cutoff.
            INSERT dbo.MessageDetails (RowGuid, MessageID, FromUserID, ToUserID, MessageStatusID, Description, CreateDate, CreateUser)
            VALUES (NEWID(), @MessageID, @CurrentFromID, @UserID, @MessageStatusID,
                    NULLIF(TRIM(@Description), N''), CASE WHEN @ActionTime > GETDATE() THEN @ActionTime ELSE GETDATE() END, @CreateUser);
        END
        ELSE
        BEGIN
            UPDATE dbo.MessageDetails
            SET MessageStatusID = @MessageStatusID, Description = @Description,
                CreateDate = GETDATE(), CreateUser = @CreateUser
            WHERE MessageDetailID = @TargetDetailID;
        END;

        IF @MessageStatusID = 4
        BEGIN
            UPDATE e SET Status = N'DONE'
            FROM dbo.CalendarEvents AS e
            WHERE e.IsActive = 1 AND e.Status IN (N'CONFIRMED', N'TENTATIVE')
                AND EXISTS (
                    SELECT 1
                    FROM dbo.CalendarEventLinks AS taskLink
                    WHERE taskLink.EventID = e.EventID AND taskLink.LinkType = 'MESSAGE'
                        AND taskLink.EntityID = @MessageID AND taskLink.IsActive = 1
                );
        END

        -- ---------- اعلان برایِ همهٔ طرف‌هایِ نامه به‌جز تغییردهنده (پچِ ۱۳۰؛ قبلاً فقط فرستنده) ----------
        EXEC dbo.sp_NotifyMessageParticipants @MessageID = @MessageID, @ExceptUserID = @UserID;

        COMMIT;

        SET @Success = 1;
        SET @Message = N'وضعیت وظیفه با موفقیت به‌روزرسانی شد.';
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در تغییر وضعیت: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message;
END
GO

ALTER PROCEDURE dbo.sp_ForwardMessage
    @MessageID    INT,
    @FromUserID   INT,
    @ToUserID     INT,
    @Description  NVARCHAR(1000) = NULL,
    @CreateUser   INT,
    @RequestID    uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Success BIT = 0;
    DECLARE @SqlErrorNumber int = NULL;
    DECLARE @Message NVARCHAR(500) = N'';
    DECLARE @ReferralStatusID INT;
    DECLARE @IsTask BIT = 0;
    DECLARE @LastToUserID INT, @CurrentStatusID int;

    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.Messages WHERE MessageID = @MessageID)
        BEGIN
            SELECT 0 AS Success, N'پیام مورد نظر یافت نشد.' AS Message;
            RETURN;
        END

        -- فقط وظیفه قابل ارجاع است
        SELECT @IsTask = CASE WHEN MT.MessageTypeName = N'وظیفه' THEN 1 ELSE 0 END
        FROM dbo.Messages M
        JOIN dbo.MessageTypes MT ON MT.MessageTypeID = M.MessageTypeID
        WHERE M.MessageID = @MessageID;

        IF @IsTask = 0
        BEGIN
            SELECT 0 AS Success, N'فقط پیام‌های وظیفه قابل ارجاع هستند.' AS Message;
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @ToUserID AND IsActive = 1)
        BEGIN
            SELECT 0 AS Success, N'گیرنده جدید نامعتبر است.' AS Message;
            RETURN;
        END

        IF @ToUserID = @FromUserID
        BEGIN
            SELECT 0 AS Success, N'نمی‌توانید وظیفه را به خودتان ارجاع دهید.' AS Message;
            RETURN;
        END

        BEGIN TRAN;
        DECLARE @LockedMessageID int;
        SELECT @LockedMessageID = MessageID FROM dbo.Messages WITH (UPDLOCK, HOLDLOCK) WHERE MessageID = @MessageID;
        IF @LockedMessageID IS NULL
        BEGIN
            ROLLBACK;
            SELECT 0 AS Success, N'پیام مورد نظر یافت نشد.' AS Message;
            RETURN;
        END;

        IF @RequestID IS NOT NULL AND EXISTS (
            SELECT 1 FROM dbo.MessageDetails WHERE MessageID = @MessageID AND FromUserID = @FromUserID AND RequestID = @RequestID
        )
        BEGIN
            COMMIT;
            SELECT 1 AS Success, N'وظیفه با موفقیت ارجاع شد.' AS Message;
            RETURN;
        END;

        -- فقط آخرین گیرنده فعلی می‌تواند ارجاع دهد
        SELECT TOP 1 @LastToUserID = MD.ToUserID, @CurrentStatusID = MD.MessageStatusID
        FROM dbo.MessageDetails MD
        WHERE MD.MessageID = @MessageID
        ORDER BY MD.CreateDate DESC, MD.MessageDetailID DESC;

        IF @LastToUserID IS NOT NULL AND @LastToUserID <> @FromUserID
        BEGIN
            ROLLBACK;
            SELECT 0 AS Success, N'فقط آخرین گیرنده وظیفه می‌تواند آن را ارجاع دهد.' AS Message;
            RETURN;
        END

        IF @CurrentStatusID = 6 AND NOT EXISTS (
            SELECT 1 FROM dbo.WorkflowStepInstances WHERE MessageID = @MessageID
        )
        BEGIN
            COMMIT;
            SELECT 0 AS Success, N'پیش از ارجاع، وظیفه را بازگشایی کنید.' AS Message;
            RETURN;
        END;

        -- ========== مجوز ارجاع ==========
        DECLARE @IsFromManager BIT = 0;
        SELECT @IsFromManager = 1
        FROM dbo.UserPositions UP
        JOIN dbo.Positions P ON P.PositionID = UP.PositionID
        WHERE UP.UserID = @FromUserID AND UP.IsActive = 1
          AND P.IsUnitManager = 1 AND P.IsActive = 1;

        IF @IsFromManager = 0
        BEGIN
            -- کاربر عادی: گیرنده باید هم‌واحدی باشد (کارمند یا مدیر همون واحد)
            IF NOT EXISTS (
                SELECT 1
                FROM dbo.UserPositions UP_From
                JOIN dbo.UserPositions UP_To ON UP_To.UnitID = UP_From.UnitID
                WHERE UP_From.UserID = @FromUserID AND UP_From.IsActive = 1
                  AND UP_To.UserID = @ToUserID AND UP_To.IsActive = 1
            )
            BEGIN
                ROLLBACK;
                SELECT 0 AS Success, N'کاربر عادی فقط می‌تواند به هم‌واحدی‌ها یا مدیر واحد خود ارجاع دهد.' AS Message;
                RETURN;
            END
        END

        -- وضعیت «ارجاع»
        SELECT @ReferralStatusID = MessageStatusID
        FROM dbo.MessageStatuses
        WHERE MessageStatusName = N'ارجاع' AND IsActive = 1;
        IF @ReferralStatusID IS NULL
            SET @ReferralStatusID = 2;

        -- Read the other participants before taking the new MessageDetails write lock.
        -- Both participants introduced by the next row are already excluded here.
        EXEC dbo.sp_NotifyMessageParticipants @MessageID = @MessageID, @ExceptUserID = @FromUserID, @AlsoExceptUserID = @ToUserID;

        INSERT INTO dbo.MessageDetails
        (
            RowGuid, MessageID, FromUserID, ToUserID, MessageStatusID,
            Description, CreateDate, CreateUser, RequestID
        )
        VALUES
        (
            NEWID(), @MessageID, @FromUserID, @ToUserID, @ReferralStatusID,
            @Description, GETDATE(), @CreateUser, @RequestID
        );

        INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
        VALUES (@ToUserID, @MessageID, GETDATE(), 0);

        COMMIT;

        SET @Success = 1;
        SET @Message = N'وظیفه با موفقیت ارجاع شد.';
    END TRY
    BEGIN CATCH
        SET @SqlErrorNumber = ERROR_NUMBER();
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در ارجاع وظیفه: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message, @SqlErrorNumber AS ErrorNumber;
END
GO

ALTER PROCEDURE dbo.sp_GetUserMessagePriorityStats
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;

    ;WITH Base AS
    (
        -- الف) گیرنده اصلی هستم
        SELECT DISTINCT
            M.MessageID,
            M.msgPriorityID,
            IsTask = CASE WHEN MT.MessageTypeName = N'وظیفه' THEN 1 ELSE 0 END,
            IsRead = CASE WHEN EXISTS (
                        SELECT 1 FROM dbo.UserNotifications UN
                        WHERE UN.UserID = @UserID AND UN.MessageID = M.MessageID AND UN.IsRead = 1
                     ) THEN 1 ELSE 0 END,
            LastD.ToUserID    AS LastToUserID,
            LastD.StatusName AS LastStatusName, LastD.StatusCode, M.DueDate
        FROM dbo.Messages M
        JOIN dbo.MessageTypes MT   ON MT.MessageTypeID = M.MessageTypeID
        JOIN dbo.MessageDetails MD ON MD.MessageID = M.MessageID AND MD.ToUserID = @UserID
        OUTER APPLY (
            SELECT TOP 1 MD2.ToUserID, MS2.MessageStatusName AS StatusName, MS2.MessageStatusCode AS StatusCode
            FROM dbo.MessageDetails MD2
            JOIN dbo.MessageStatuses MS2 ON MS2.MessageStatusID = MD2.MessageStatusID
            WHERE MD2.MessageID = M.MessageID
            ORDER BY MD2.CreateDate DESC, MD2.MessageDetailID DESC
        ) LastD

        UNION

        -- ب) رونوشت گرفته‌ام
        SELECT DISTINCT
            M.MessageID,
            M.msgPriorityID,
            IsTask = CASE WHEN MT.MessageTypeName = N'وظیفه' THEN 1 ELSE 0 END,
            IsRead = CASE WHEN EXISTS (
                        SELECT 1 FROM dbo.UserNotifications UN
                        WHERE UN.UserID = @UserID AND UN.MessageID = M.MessageID AND UN.IsRead = 1
                     ) THEN 1 ELSE 0 END,
            NULL AS LastToUserID,
            NULL AS LastStatusName, NULL AS StatusCode, M.DueDate
        FROM dbo.Messages M
        JOIN dbo.MessageTypes MT  ON MT.MessageTypeID = M.MessageTypeID
        JOIN dbo.MessageCopies MC ON MC.MessageID = M.MessageID AND MC.UserID = @UserID
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.MessageDetails MD2
            WHERE MD2.MessageID = M.MessageID AND MD2.ToUserID = @UserID
        )
    ),
    TaskCounts AS
    (
        SELECT
            COUNT(CASE WHEN ISNULL(StatusCode, 0) NOT IN (104, 106) THEN 1 END) AS OpenTaskCount,
            COUNT(CASE WHEN StatusCode = 103 THEN 1 END) AS InProgressTaskCount,
            COUNT(CASE WHEN StatusCode = 104 THEN 1 END) AS CompletedTaskCount,
            COUNT(CASE WHEN StatusCode = 106 THEN 1 END) AS WillNotDoCount,
            COUNT(CASE WHEN ISNULL(StatusCode, 0) NOT IN (104, 106)
                AND DueDate < CONVERT(date, SYSDATETIME()) THEN 1 END) AS OverdueTaskCount
        FROM Base b
        WHERE IsTask = 1 AND LastToUserID = @UserID
          AND NOT EXISTS (SELECT 1 FROM dbo.WorkflowStepInstances w WHERE w.MessageID = b.MessageID)
    ),
    Inbox AS
    (
        SELECT *
        FROM Base
        WHERE
            (IsTask = 1 AND LastToUserID = @UserID
                AND ISNULL(LastStatusName, N'') NOT IN (N'انجام شده', N'انجام نخواهد شد'))
            OR (IsTask = 0 AND IsRead = 0)
    ),
    PriorityCounts AS
    (
        SELECT MP.msgPriorityID, MP.Code, MP.Name AS PriorityName, MP.SortOrder AS PrioritySortOrder,
               COUNT(I.MessageID) AS MessageCount
        FROM dbo.msgPriorities MP
        LEFT JOIN Inbox I ON I.msgPriorityID = MP.msgPriorityID
        WHERE MP.IsActive = 1
        GROUP BY MP.msgPriorityID, MP.Code, MP.Name, MP.SortOrder

        UNION ALL

        -- پیام‌های بدون اولویت (رکوردهای قدیمی)
        SELECT NULL, NULL, N'بدون اولویت', 0,
               (SELECT COUNT(*) FROM Inbox WHERE msgPriorityID IS NULL)
    )
    SELECT p.*, t.OpenTaskCount, t.InProgressTaskCount, t.CompletedTaskCount, t.WillNotDoCount, t.OverdueTaskCount
    FROM PriorityCounts p CROSS JOIN TaskCounts t
    ORDER BY p.PrioritySortOrder DESC;
END
GO

ALTER PROCEDURE [dbo].[sp_GetDueCalendarReminders]
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        r.ReminderID,
        r.EntityType,
        r.EntityID AS EventID,
        ISNULL(r.Title, e.Title) AS Title,
        e.StartDateTime,
        e.EndDateTime,
        e.IsAllDay,
        e.RecurrenceType,
        r.OffsetMinutes,
        r.RemindAt,
        CONVERT(VARCHAR(19), r.SnoozedUntil, 120) AS SnoozedUntil -- پچِ ۱۳۱
    FROM dbo.Reminders r
    LEFT JOIN dbo.CalendarEvents e
        ON r.EntityType = N'CALENDAR_EVENT' AND e.EventID = r.EntityID AND e.IsActive = 1
    WHERE r.UserID = @UserID
      AND r.IsActive = 1
      AND r.IsSent = 0
      AND dbo.fn_IsTaskReminderSuppressed(r.EntityType, r.EntityID, COALESCE(SnoozedUntil, r.RemindAt)) = 0
      AND ISNULL(r.SnoozedUntil, r.RemindAt) <= SYSDATETIME() /* پچِ ۱۳۱: تعویق */
      AND (r.EntityType <> N'CALENDAR_EVENT' OR (e.EventID IS NOT NULL AND e.Status NOT IN (N'CANCELLED', N'DONE') /* پچِ ۱۱۶: انجام‌شده هم */)) /* رویدادِ لغوشده یادآوری ندارد */
      AND (r.EntityType <> N'CALENDAR_EVENT' OR DATEADD(SECOND, DATEDIFF(SECOND, e.StartDateTime, e.EndDateTime), DATEADD(MINUTE, ISNULL(r.OffsetMinutes, 0), r.RemindAt)) >= SYSDATETIME()) /* پچِ ۱۱۳: وقوعِ تمام‌شده = منقضی */
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = r.UserID AND AU.IsActive = 1) /* کاربرِ غیرفعال یادآوری نمی‌گیرد */
      AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(r.UserID, N'CALENDAR_VIEW')) /* بدونِ مجوزِ تقویم یادآوری نمی‌گیرد */
      AND NOT EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees RA WHERE r.EntityType = N'CALENDAR_EVENT' AND RA.EventID = r.EntityID
                      AND RA.UserID = r.UserID AND RA.IsActive = 1 AND RA.ResponseStatus = N'REJECTED') /* دعوت را رد کرده */;
END
GO


-- ---------- همه یادآوری‌های فعال یک کاربر (رویدادی + مستقل) ----------
ALTER PROCEDURE [dbo].[sp_GetUserReminders]
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        r.ReminderID,
        r.EntityType,
        r.EntityID,
        r.OffsetMinutes,
        r.RemindAt,
        r.IsSent,
        ISNULL(r.Title, e.Title) AS Title,
        e.StartDateTime AS EventStartDateTime,
        r.CreatedByUserID,
        dbo.fn_GetUserFullName(cu.FirstName, cu.LastName, cu.UserName) AS CreatorName
    FROM dbo.Reminders r
    LEFT JOIN dbo.CalendarEvents e
        ON r.EntityType = N'CALENDAR_EVENT' AND e.EventID = r.EntityID AND e.IsActive = 1
    LEFT JOIN dbo.Users cu ON cu.UserID = r.CreatedByUserID
    WHERE r.UserID = @UserID
      AND r.IsActive = 1
      AND (r.EntityType <> N'CALENDAR_EVENT' OR e.EventID IS NOT NULL)
      AND dbo.fn_IsTaskReminderSuppressed(r.EntityType, r.EntityID, COALESCE(SnoozedUntil, r.RemindAt)) = 0
    ORDER BY r.RemindAt;
END
GO

-- ---------- دریافت یک یادآوری با شناسه + اطلاعات تکرارِ رویدادِ مرتبط ----------
ALTER PROCEDURE [dbo].[sp_GetReminderById]
    @ReminderID BIGINT,
    @UserID     INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        r.ReminderID,
        r.EntityType,
        r.EntityID,
        r.UserID,
        r.OffsetMinutes,
        r.RemindAt,
        r.IsSent,
        r.CreatedByUserID,
        ISNULL(r.Title, e.Title)  AS Title,
        e.StartDateTime           AS EventStartDateTime,
        e.EndDateTime             AS EventEndDateTime,
        e.IsAllDay                AS EventIsAllDay,
        e.RecurrenceType          AS RecurrenceType,
        e.RecurrenceInterval      AS RecurrenceInterval,
        e.RecurrenceWeekDays      AS RecurrenceWeekDays, -- پچِ ۱۲۷
        e.RecurrenceEndDate       AS RecurrenceEndDate,
        e.IsActive                AS EventIsActive
    FROM dbo.Reminders r
    LEFT JOIN dbo.CalendarEvents e
        ON r.EntityType = N'CALENDAR_EVENT' AND e.EventID = r.EntityID
    WHERE r.ReminderID = @ReminderID
      AND r.UserID = @UserID
      AND r.IsActive = 1
      AND dbo.fn_IsTaskReminderSuppressed(r.EntityType, r.EntityID, COALESCE(SnoozedUntil, r.RemindAt)) = 0;
END
GO

ALTER PROCEDURE dbo.sp_ClaimReminderPopup
    @UserID int,
    @ReminderID int,
    @DueAt datetime2(7),
    @Owner uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Now datetime2(7) = SYSDATETIME();

    UPDATE dbo.Reminders
    SET PopupOwner = @Owner, PopupDueAt = @DueAt, PopupLockedUntil = DATEADD(second, 60, @Now)
    WHERE ReminderID = @ReminderID AND UserID = @UserID
      AND IsActive = 1 AND IsSent = 0
      AND dbo.fn_IsTaskReminderSuppressed(EntityType, EntityID, COALESCE(SnoozedUntil, RemindAt)) = 0
      AND COALESCE(SnoozedUntil, RemindAt) = @DueAt AND @DueAt <= @Now
      AND (PopupOwner = @Owner OR PopupLockedUntil <= @Now OR PopupOwner IS NULL OR PopupDueAt <> @DueAt);

    SELECT @@ROWCOUNT AS Claimed;
END;
GO

/* پچِ ۱۱۳ — یادآوری‌هایِ رویدادِ تکرارشونده که وقوعشان تمام شده و هنوز جلو نرفته‌اند (برنامه با تقویمِ شمسی به وقوعِ بعدی می‌برد).
   @UserID = NULL → همهٔ کاربران (زمان‌بند)؛ وگرنه فقط همان کاربر (هنگامِ دریافتِ یادآوری‌هایِ داخلِ برنامه). */
ALTER PROCEDURE dbo.sp_Calendar_GetRemindersToRoll
    @UserID INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (500) R.ReminderID, R.UserID, R.OffsetMinutes, R.RemindAt,
           E.StartDateTime, E.EndDateTime, E.RecurrenceType, E.RecurrenceInterval, E.RecurrenceEndDate,
           E.RecurrenceWeekDays, R.EntityID AS EventID -- پچِ ۱۲۷: روزهایِ هفته و وقوع‌هایِ «انجام/لغو» شده رد می‌شوند
    FROM dbo.Reminders R
    INNER JOIN dbo.CalendarEvents E ON R.EntityType = N'CALENDAR_EVENT' AND E.EventID = R.EntityID AND E.IsActive = 1
    WHERE R.IsActive = 1 AND R.IsSent = 0 AND E.RecurrenceType <> N'NONE' AND E.Status NOT IN (N'CANCELLED', N'DONE') /* پچِ ۱۱۶: انجام‌شده هم */
      AND dbo.fn_IsTaskReminderSuppressed(R.EntityType, R.EntityID, NULL) = 0
      AND (@UserID IS NULL OR R.UserID = @UserID)
      AND DATEADD(SECOND, DATEDIFF(SECOND, E.StartDateTime, E.EndDateTime), DATEADD(MINUTE, ISNULL(R.OffsetMinutes, 0), R.RemindAt)) < SYSDATETIME()
    ORDER BY R.RemindAt;
END
GO

/* پچِ ۱۱۳ — جلو بردنِ اتمیکِ یک یادآوری (compare-and-set): فقط اگر هنوز همان RemindAt، ارسال‌نشده و فعال است.
   زمان‌بند و درخواستِ داخلِ برنامه ممکن است هم‌زمان همان ردیف را ببینند؛ فقط یکی موفق می‌شود و اگر کاربر در این فاصله
   «دیدم» زده یا رویداد ویرایش شده (RemindAt عوض شده)، هیچ تغییری داده نمی‌شود. @NewRemindAt = NULL → سری تمام شده (بسته شود). */
ALTER PROCEDURE dbo.sp_Calendar_RollReminder
    @ReminderID       BIGINT,
    @ExpectedRemindAt DATETIME2(0),
    @NewRemindAt      DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.Reminders
    SET RemindAt = ISNULL(@NewRemindAt, RemindAt),
        IsSent = CASE WHEN @NewRemindAt IS NULL THEN 1 ELSE 0 END,
        SentDate = SYSDATETIME(),
        SnoozedUntil = NULL, -- پچِ ۱۳۱
        Date_LastUpdate = SYSDATETIME()
    WHERE ReminderID = @ReminderID AND RemindAt = @ExpectedRemindAt AND IsSent = 0 AND IsActive = 1
      AND dbo.fn_IsTaskReminderSuppressed(EntityType, EntityID, @NewRemindAt) = 0;
    SELECT CAST(CASE WHEN @@ROWCOUNT > 0 THEN 1 ELSE 0 END AS BIT) AS Rolled;
END
GO

-- پچِ ۱۳۱: «چند دقیقهٔ دیگر دوباره یادآوری کن» — فقط صاحبِ یادآوری؛ ۵ تا ۶۰ دقیقه با گامِ ۵.
-- RemindAt (لنگرِ وقوع و شمارشِ انقضا) ثابت می‌ماند؛ تا SnoozedUntil نه در برنامه نمایش داده می‌شود نه Push.
ALTER PROCEDURE dbo.sp_Calendar_SnoozeReminder
    @ReminderID BIGINT,
    @UserID     INT,
    @Minutes    INT
AS
BEGIN
    SET NOCOUNT ON;
    IF @Minutes IS NULL OR @Minutes < 5 OR @Minutes > 60 OR @Minutes % 5 <> 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'زمانِ تعویق باید ۵ تا ۶۰ دقیقه (مضربِ ۵) باشد.' AS Message; RETURN; END

    DECLARE @Until DATETIME2(0) = DATEADD(MINUTE, @Minutes, CAST(SYSDATETIME() AS DATETIME2(0)));
    UPDATE dbo.Reminders
    SET SnoozedUntil = @Until, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE ReminderID = @ReminderID AND UserID = @UserID AND IsActive = 1 AND IsSent = 0
      AND dbo.fn_IsTaskReminderSuppressed(EntityType, EntityID, COALESCE(SnoozedUntil, RemindAt)) = 0;

    IF @@ROWCOUNT = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'یادآوری یافت نشد یا قبلاً تأیید شده است.' AS Message; RETURN; END
    SELECT CAST(1 AS BIT) AS Success, N'یادآوری ' + CAST(@Minutes AS NVARCHAR(5)) + N' دقیقهٔ دیگر دوباره نمایش داده می‌شود.' AS Message,
           CONVERT(VARCHAR(19), @Until, 120) AS SnoozedUntil;
END
GO

-- پچِ ۱۳۲: ثبتِ تعویق (۵ تا ۶۰ دقیقه، گامِ ۵) — فقط گیرندهٔ همان اعلان. منبع یا مستقیم (Kind + SourceID از اعلانِ داخلِ برنامه)
-- یا از ردیفِ Pushِ همین کاربر (دکمهٔ «… دقیقه بعد» رویِ اعلانِ گوشی).
ALTER PROCEDURE dbo.sp_Notification_Snooze
    @UserID       INT,
    @Minutes      INT,
    @SourceKind   VARCHAR(20) = NULL,
    @SourceID     BIGINT = NULL,
    @PushOutboxID BIGINT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @Minutes IS NULL OR @Minutes < 5 OR @Minutes > 60 OR @Minutes % 5 <> 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'زمانِ تعویق باید ۵ تا ۶۰ دقیقه (مضربِ ۵) باشد.' AS Message; RETURN; END

    IF @PushOutboxID IS NOT NULL
    BEGIN
        DECLARE @Type VARCHAR(20), @Src BIGINT;
        SELECT @Type = SourceType, @Src = SourceID FROM dbo.PushOutbox WHERE PushOutboxID = @PushOutboxID AND UserID = @UserID;
        SELECT @SourceKind = NULL, @SourceID = NULL;
        IF @Type = 'NOTIFICATION'
            SELECT @SourceKind = 'MESSAGE', @SourceID = MessageID FROM dbo.UserNotifications WHERE UserNotificationID = @Src AND UserID = @UserID;
        ELSE IF @Type IN ('INVITE', 'CANCEL', 'BROADCAST')
            SELECT @SourceKind = @Type, @SourceID = @Src;
        ELSE IF @Type = 'CALEVENT'
            SELECT @SourceKind = 'CALEVENT', @SourceID = EventID FROM dbo.CalendarEventNotices WHERE NoticeID = @Src AND UserID = @UserID;
        ELSE IF @Type = 'SNOOZE'
            SELECT @SourceKind = SourceKind, @SourceID = SourceID FROM dbo.NotificationSnoozes WHERE SnoozeID = @Src AND UserID = @UserID;
    END

    -- دسترسی: کاربر باید گیرندهٔ همان اعلان باشد (و برایِ تقویم مجوزِ مشاهده داشته باشد)
    DECLARE @Ok BIT = 0;
    IF @SourceKind = 'MESSAGE' AND EXISTS (SELECT 1 FROM dbo.UserNotifications WHERE UserID = @UserID AND MessageID = @SourceID)
        SET @Ok = 1;
    ELSE IF @SourceKind IN ('INVITE', 'CANCEL') AND EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees WHERE CalendarEventAttendeeID = @SourceID AND UserID = @UserID)
         AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW'))
        SET @Ok = 1;
    ELSE IF @SourceKind = 'CALEVENT' AND EXISTS (SELECT 1 FROM dbo.CalendarEventNotices WHERE EventID = @SourceID AND UserID = @UserID)
         AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW'))
        SET @Ok = 1;
    ELSE IF @SourceKind = 'BROADCAST' AND EXISTS (SELECT 1 FROM dbo.PushBroadcastRecipients WHERE PushBroadcastRecipientID = @SourceID AND UserID = @UserID)
        SET @Ok = 1;
    IF @Ok = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'اعلان یافت نشد یا به آن دسترسی ندارید.' AS Message; RETURN; END

    DECLARE @Until DATETIME2(0) = DATEADD(MINUTE, @Minutes, CAST(SYSDATETIME() AS DATETIME2(0)));
    IF dbo.fn_IsTaskReminderSuppressed(@SourceKind, @SourceID, @Until) = 1
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'یادآوری این وظیفه متوقف است.' AS Message; RETURN; END;
    DECLARE @Id INT;
    BEGIN TRAN;
    UPDATE dbo.NotificationSnoozes WITH (UPDLOCK, SERIALIZABLE)
    SET @Id = SnoozeID, SnoozedUntil = @Until, ShownAt = NULL, IsActive = 1, Date_LastUpdate = SYSDATETIME()
    WHERE UserID = @UserID AND SourceKind = @SourceKind AND SourceID = @SourceID;
    IF @@ROWCOUNT = 0
    BEGIN
        INSERT INTO dbo.NotificationSnoozes (UserID, SourceKind, SourceID, SnoozedUntil) VALUES (@UserID, @SourceKind, @SourceID, @Until);
        SET @Id = SCOPE_IDENTITY();
    END
    COMMIT;
    SELECT CAST(1 AS BIT) AS Success, N'این اعلان ' + CAST(@Minutes AS NVARCHAR(5)) + N' دقیقهٔ دیگر دوباره یادآوری می‌شود.' AS Message,
           @Id AS SnoozeID, @SourceKind AS SourceKind, @SourceID AS SourceID, CONVERT(VARCHAR(19), @Until, 120) AS SnoozedUntil;
END
GO

-- پچِ ۱۳۲: تعویق‌هایِ سررسیدشدهٔ کاربر برایِ نمایشِ دوباره در برنامه — عنوان از خودِ منبع و فقط اگر هنوز به آن دسترسی دارد
ALTER PROCEDURE dbo.sp_Notification_GetDueSnoozes
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Cal BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW')) THEN 1 ELSE 0 END;
    SELECT Z.SnoozeID, Z.SourceKind, Z.SourceID, CONVERT(VARCHAR(19), Z.SnoozedUntil, 120) AS SnoozedUntil,
           T.Title, T.Subtitle, CONVERT(VARCHAR(19), T.StartDateTime, 120) AS StartDateTime, T.TargetUrl
    FROM dbo.NotificationSnoozes Z
    CROSS APPLY (
        SELECT M.Subject AS Title,
               CONCAT(MT.MessageTypeName, CASE WHEN M.MessageNumber IS NOT NULL THEN N' — شمارهٔ ' + M.MessageNumber END) AS Subtitle,
               CAST(NULL AS DATETIME2(0)) AS StartDateTime, N'/messages/' + CAST(M.MessageID AS NVARCHAR(20)) AS TargetUrl
        FROM dbo.Messages M
        INNER JOIN dbo.MessageTypes MT ON MT.MessageTypeID = M.MessageTypeID
        WHERE Z.SourceKind = 'MESSAGE' AND M.MessageID = Z.SourceID
          AND EXISTS (SELECT 1 FROM dbo.UserNotifications UN WHERE UN.UserID = Z.UserID AND UN.MessageID = M.MessageID)
        UNION ALL
        SELECT E.Title, CASE Z.SourceKind WHEN 'INVITE' THEN N'دعوت به جلسه' ELSE N'لغو یا حذفِ جلسه' END, E.StartDateTime,
               CASE Z.SourceKind WHEN 'INVITE' THEN N'/calendar?invites=1' ELSE N'/calendar' END
        FROM dbo.CalendarEventAttendees A
        INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID
        WHERE Z.SourceKind IN ('INVITE', 'CANCEL') AND @Cal = 1 AND A.CalendarEventAttendeeID = Z.SourceID AND A.UserID = Z.UserID
        UNION ALL
        SELECT E.Title, N'توضیح یا تغییر رویِ رویداد', E.StartDateTime, N'/calendar'
        FROM dbo.CalendarEvents E
        WHERE Z.SourceKind = 'CALEVENT' AND @Cal = 1 AND E.EventID = Z.SourceID AND E.IsActive = 1
        UNION ALL
        SELECT B.Title, LEFT(B.Body, 200), CAST(NULL AS DATETIME2(0)), N'/dashboard'
        FROM dbo.PushBroadcastRecipients R
        INNER JOIN dbo.PushBroadcasts B ON B.PushBroadcastID = R.PushBroadcastID
        WHERE Z.SourceKind = 'BROADCAST' AND R.PushBroadcastRecipientID = Z.SourceID AND R.UserID = Z.UserID
    ) T
    WHERE Z.UserID = @UserID AND Z.IsActive = 1 AND Z.ShownAt IS NULL AND Z.SnoozedUntil <= SYSDATETIME()
      AND dbo.fn_IsTaskReminderSuppressed(Z.SourceKind, Z.SourceID, Z.SnoozedUntil) = 0
    ORDER BY Z.SnoozedUntil, Z.SnoozeID;
END
GO

/* صف‌بندی (با قفلِ برنامه سریالی می‌شود؛ کلیدِ یکتایِ UQ_PushOutbox_Source مانعِ صف‌بندیِ تکراری است).
   پیام/وظیفه: UserNotificationID > کفِ اسکن (≥ Watermarkِ فعال‌سازی). یادآوری: سررسیدشده، IsSent = 0 و RemindAt ≥ ActivatedAt.
   @MaxAgeMinutes = NULL یعنی بدونِ محدودیتِ سن (تصمیمِ مرحلهٔ اول). */
ALTER PROCEDURE dbo.sp_Push_Enqueue
    @MaxAgeMinutes INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Now DATETIME2(0) = SYSDATETIME();
    DECLARE @Enabled BIT, @ActivatedAt DATETIME2(0), @ScanFrom BIGINT;
    SELECT @Enabled = IsEnabled, @ActivatedAt = ActivatedAt, @ScanFrom = NotificationScanFromID FROM dbo.PushState WHERE PushStateID = 1;
    IF ISNULL(@Enabled, 0) = 0 OR @ActivatedAt IS NULL
    BEGIN SELECT 0 AS Success, N'ارسالِ اعلان فعال نیست.' AS Message, 0 AS NotificationsQueued, 0 AS RemindersQueued, 0 AS InvitesQueued, 0 AS CancelsQueued, 0 AS EventNoticesQueued, 0 AS SnoozesQueued; RETURN; END

    DECLARE @Stale DATETIME2(0) = CASE WHEN @MaxAgeMinutes IS NULL THEN NULL ELSE DATEADD(MINUTE, -@MaxAgeMinutes, @Now) END;
    DECLARE @NoVersion DATETIME2(0) = '19000101';
    DECLARE @N INT = 0, @R INT = 0, @I INT = 0, @C INT = 0, @E INT = 0, @Z INT = 0;

    BEGIN TRAN;
    EXEC sp_getapplock @Resource = N'PushEnqueue', @LockMode = N'Exclusive', @LockOwner = N'Transaction', @LockTimeout = 30000;

    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    SELECT 'NOTIFICATION', UN.UserNotificationID, @NoVersion, UN.UserID, CAST(UN.CreateDate AS DATETIME2(0)), K.Kind,
           N'/messages/' + CAST(UN.MessageID AS NVARCHAR(20)), 'msg-' + CAST(UN.MessageID AS VARCHAR(20)),
           S.Status, CASE WHEN S.Status = 'PENDING' THEN NULL ELSE @Now END
    FROM dbo.UserNotifications UN
    LEFT JOIN dbo.Messages M ON M.MessageID = UN.MessageID
    LEFT JOIN dbo.MessageTypes MT ON MT.MessageTypeID = M.MessageTypeID
    CROSS APPLY (SELECT CASE WHEN MT.MessageTypeName = N'وظیفه' THEN 'TASK' ELSE 'MESSAGE' END AS Kind) K
    CROSS APPLY (SELECT CASE
        WHEN M.MessageID IS NULL THEN 'SKIPPED_INVALID'
        WHEN UN.IsRead = 1 THEN 'SKIPPED_READ'
        WHEN @Stale IS NOT NULL AND UN.CreateDate < @Stale THEN 'SKIPPED_STALE'
        -- پچِ ۱۳۰: هر تغییرِ نامه Pushِ خودش را دارد (Tagِ msg-… رویِ دستگاه جایگزینِ اعلانِ قبلیِ همان نامه می‌شود)
        WHEN NOT EXISTS (SELECT 1 FROM dbo.PushSubscriptions PS
                         WHERE PS.UserID = UN.UserID AND PS.IsActive = 1 AND PS.SubscribedAt <= DATEADD(SECOND, 1, UN.CreateDate)) /* SubscribedAt ثانیه‌ای گرد می‌شود */ THEN 'SKIPPED_NO_SUBSCRIPTION'
        ELSE 'PENDING' END AS Status) S
    WHERE UN.UserNotificationID > ISNULL(@ScanFrom, 0)
      AND NOT EXISTS (SELECT 1 FROM dbo.PushOutbox O
                      WHERE O.SourceType = 'NOTIFICATION' AND O.SourceID = UN.UserNotificationID AND O.SourceVersion = @NoVersion);
    SET @N = @@ROWCOUNT;

    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    SELECT 'REMINDER', R.ReminderID, ISNULL(R.SnoozedUntil, R.RemindAt), R.UserID, ISNULL(R.SnoozedUntil, R.RemindAt), 'REMINDER', N'/calendar', /* پچِ ۱۳۱: تعویق */
           'rem-' + CAST(R.ReminderID AS VARCHAR(20)) + '-' + FORMAT(R.RemindAt, 'yyMMddHHmm'),
           S.Status, CASE WHEN S.Status = 'PENDING' THEN NULL ELSE @Now END
    FROM dbo.Reminders R
    LEFT JOIN dbo.CalendarEvents E ON R.EntityType = N'CALENDAR_EVENT' AND E.EventID = R.EntityID AND E.IsActive = 1
    CROSS APPLY (SELECT CASE
        WHEN @Stale IS NOT NULL AND R.RemindAt < @Stale THEN 'SKIPPED_STALE'
        WHEN E.EventID IS NOT NULL AND DATEADD(SECOND, DATEDIFF(SECOND, E.StartDateTime, E.EndDateTime), DATEADD(MINUTE, ISNULL(R.OffsetMinutes, 0), R.RemindAt)) < @Now THEN 'SKIPPED_STALE' /* پچِ ۱۱۳: وقوعِ جلسه تمام شده */
        WHEN NOT EXISTS (SELECT 1 FROM dbo.PushSubscriptions PS WHERE PS.UserID = R.UserID AND PS.IsActive = 1) THEN 'SKIPPED_NO_SUBSCRIPTION'
        ELSE 'PENDING' END AS Status) S
    WHERE R.IsActive = 1 AND R.IsSent = 0
      AND dbo.fn_IsTaskReminderSuppressed(R.EntityType, R.EntityID, COALESCE(R.SnoozedUntil, R.RemindAt)) = 0
      AND ISNULL(R.SnoozedUntil, R.RemindAt) <= @Now AND R.RemindAt >= @ActivatedAt
      AND (R.EntityType <> N'CALENDAR_EVENT' OR (E.EventID IS NOT NULL AND E.Status NOT IN (N'CANCELLED', N'DONE') /* پچِ ۱۱۶: انجام‌شده هم */)) /* رویدادِ لغوشده یادآوری ندارد */
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = R.UserID AND AU.IsActive = 1) /* کاربرِ غیرفعال یادآوری نمی‌گیرد */
      AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(R.UserID, N'CALENDAR_VIEW')) /* بدونِ مجوزِ تقویم یادآوری نمی‌گیرد */
      AND NOT EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees RA WHERE R.EntityType = N'CALENDAR_EVENT' AND RA.EventID = R.EntityID
                      AND RA.UserID = R.UserID AND RA.IsActive = 1 AND RA.ResponseStatus = N'REJECTED') /* دعوت را رد کرده */
      AND NOT EXISTS (SELECT 1 FROM dbo.PushOutbox O
                      WHERE O.SourceType = 'REMINDER' AND O.SourceID = R.ReminderID AND O.SourceVersion = ISNULL(R.SnoozedUntil, R.RemindAt));
    SET @R = @@ROWCOUNT;

    /* دعوت به جلسه: هر نسخهٔ دعوت (InvitedAt) یک‌بار؛ فقط دعوتِ در انتظار، رویدادِ فعال/غیرلغو/تمام‌نشده و گیرندهٔ مجاز */
    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    SELECT 'INVITE', A.CalendarEventAttendeeID, A.InvitedAt, A.UserID, A.InvitedAt, 'INVITE', N'/calendar?invites=1',
           CASE WHEN A.InviteIsUpdate = 1 THEN 'invu-' ELSE 'inv-' END + CAST(A.CalendarEventAttendeeID AS VARCHAR(20)) + '-' + FORMAT(A.InvitedAt, 'yyMMddHHmmss'),
           S.Status, CASE WHEN S.Status = 'PENDING' THEN NULL ELSE @Now END
    FROM dbo.CalendarEventAttendees A
    INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID AND E.IsActive = 1 AND E.Status NOT IN (N'CANCELLED', N'DONE') /* پچِ ۱۱۶: انجام‌شده هم */
    CROSS APPLY (SELECT CASE
        WHEN @Stale IS NOT NULL AND A.InvitedAt < @Stale THEN 'SKIPPED_STALE'
        WHEN NOT EXISTS (SELECT 1 FROM dbo.PushSubscriptions PS WHERE PS.UserID = A.UserID AND PS.IsActive = 1) THEN 'SKIPPED_NO_SUBSCRIPTION'
        ELSE 'PENDING' END AS Status) S
    WHERE A.IsActive = 1 AND A.ResponseStatus = N'PENDING' AND A.RelationType <> N'ORGANIZER'
      AND A.InvitedAt IS NOT NULL AND A.InvitedAt <= @Now AND A.InvitedAt >= @ActivatedAt
      AND A.UserID <> E.CreatedByUserID
      AND (E.RecurrenceType = N'NONE' AND E.EndDateTime >= @Now OR E.RecurrenceType <> N'NONE' AND (E.RecurrenceEndDate IS NULL OR E.RecurrenceEndDate >= CAST(@Now AS DATE)))
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = A.UserID AND AU.IsActive = 1)
          AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(A.UserID, N'CALENDAR_VIEW'))
      AND NOT EXISTS (SELECT 1 FROM dbo.PushOutbox O
                      WHERE O.SourceType = 'INVITE' AND O.SourceID = A.CalendarEventAttendeeID AND O.SourceVersion = A.InvitedAt);
    SET @I = @@ROWCOUNT;

    /* پچِ ۱۱۳ — لغو/حذفِ جلسه: هر نسخهٔ اطلاع (CancelNoticeAt) یک‌بار؛ فقط تا وقتی جلسه هنوز لغو/حذف است و گیرنده مجاز */
    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    SELECT 'CANCEL', A.CalendarEventAttendeeID, A.CancelNoticeAt, A.UserID, A.CancelNoticeAt, 'CANCEL', N'/calendar',
           'cnl-' + CAST(A.CalendarEventAttendeeID AS VARCHAR(20)) + '-' + FORMAT(A.CancelNoticeAt, 'yyMMddHHmmss'),
           S.Status, CASE WHEN S.Status = 'PENDING' THEN NULL ELSE @Now END
    FROM dbo.CalendarEventAttendees A
    INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID AND (E.IsActive = 0 OR (E.Status = N'CANCELLED' AND A.IsActive = 1))
    CROSS APPLY (SELECT CASE
        WHEN @Stale IS NOT NULL AND A.CancelNoticeAt < @Stale THEN 'SKIPPED_STALE'
        WHEN NOT EXISTS (SELECT 1 FROM dbo.PushSubscriptions PS WHERE PS.UserID = A.UserID AND PS.IsActive = 1) THEN 'SKIPPED_NO_SUBSCRIPTION'
        ELSE 'PENDING' END AS Status) S
    WHERE A.CancelNoticeAt IS NOT NULL AND A.CancelNoticeAt <= @Now AND A.CancelNoticeAt >= @ActivatedAt
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = A.UserID AND AU.IsActive = 1)
      AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(A.UserID, N'CALENDAR_VIEW'))
      AND NOT EXISTS (SELECT 1 FROM dbo.PushOutbox O
                      WHERE O.SourceType = 'CANCEL' AND O.SourceID = A.CalendarEventAttendeeID AND O.SourceVersion = A.CancelNoticeAt);
    SET @C = @@ROWCOUNT;

    /* پچِ ۱۳۰ — فعالیت رویِ رویداد (توضیح، ضمیمه، وضعیت، پاسخ): هر اطلاع یک‌بار؛ Tag به‌ازایِ رویداد (رویِ دستگاه جایگزین می‌شود) */
    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    SELECT 'CALEVENT', N.NoticeID, @NoVersion, N.UserID, N.CreateDate, 'CALEVENT', N'/calendar', 'cev-' + CAST(N.EventID AS VARCHAR(20)),
           S.Status, CASE WHEN S.Status = 'PENDING' THEN NULL ELSE @Now END
    FROM dbo.CalendarEventNotices N
    INNER JOIN dbo.CalendarEvents E ON E.EventID = N.EventID AND E.IsActive = 1
    CROSS APPLY (SELECT CASE
        WHEN @Stale IS NOT NULL AND N.CreateDate < @Stale THEN 'SKIPPED_STALE'
        WHEN NOT EXISTS (SELECT 1 FROM dbo.PushSubscriptions PS WHERE PS.UserID = N.UserID AND PS.IsActive = 1) THEN 'SKIPPED_NO_SUBSCRIPTION'
        ELSE 'PENDING' END AS Status) S
    WHERE N.CreateDate <= @Now AND N.CreateDate >= @ActivatedAt
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = N.UserID AND AU.IsActive = 1)
      AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(N.UserID, N'CALENDAR_VIEW'))
      AND NOT EXISTS (SELECT 1 FROM dbo.PushOutbox O
                      WHERE O.SourceType = 'CALEVENT' AND O.SourceID = N.NoticeID AND O.SourceVersion = @NoVersion);
    SET @E = @@ROWCOUNT;

    /* پچِ ۱۳۲ — «بعداً یادآوری کن» رویِ نامه/دعوت/لغو/فعالیتِ رویداد/اعلانِ عمومی: هر پایانِ تعویق یک‌بار (تعویقِ دوباره = نسخهٔ تازه) */
    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    SELECT 'SNOOZE', Z.SnoozeID, Z.SnoozedUntil, Z.UserID, Z.SnoozedUntil, K.Kind, K.Url, 'snz-' + CAST(Z.SnoozeID AS VARCHAR(20)),
           S.Status, CASE WHEN S.Status = 'PENDING' THEN NULL ELSE @Now END
    FROM dbo.NotificationSnoozes Z
    LEFT JOIN dbo.Messages M ON Z.SourceKind = 'MESSAGE' AND M.MessageID = Z.SourceID
    LEFT JOIN dbo.MessageTypes MT ON MT.MessageTypeID = M.MessageTypeID
    CROSS APPLY (SELECT CASE WHEN Z.SourceKind = 'MESSAGE' THEN CASE WHEN MT.MessageTypeName = N'وظیفه' THEN 'TASK' ELSE 'MESSAGE' END ELSE Z.SourceKind END AS Kind,
                        CASE Z.SourceKind WHEN 'MESSAGE' THEN N'/messages/' + CAST(Z.SourceID AS NVARCHAR(20)) WHEN 'INVITE' THEN N'/calendar?invites=1'
                                          WHEN 'BROADCAST' THEN N'/dashboard' ELSE N'/calendar' END AS Url) K
    CROSS APPLY (SELECT CASE
        WHEN @Stale IS NOT NULL AND Z.SnoozedUntil < @Stale THEN 'SKIPPED_STALE'
        WHEN NOT EXISTS (SELECT 1 FROM dbo.PushSubscriptions PS WHERE PS.UserID = Z.UserID AND PS.IsActive = 1) THEN 'SKIPPED_NO_SUBSCRIPTION'
        ELSE 'PENDING' END AS Status) S
    WHERE Z.IsActive = 1 AND Z.SnoozedUntil <= @Now AND Z.SnoozedUntil >= @ActivatedAt
      AND dbo.fn_IsTaskReminderSuppressed(Z.SourceKind, Z.SourceID, Z.SnoozedUntil) = 0
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = Z.UserID AND AU.IsActive = 1)
      AND NOT EXISTS (SELECT 1 FROM dbo.PushOutbox O
                      WHERE O.SourceType = 'SNOOZE' AND O.SourceID = Z.SnoozeID AND O.SourceVersion = Z.SnoozedUntil);
    SET @Z = @@ROWCOUNT;
    -- کفِ اسکن فقط تا جایی جلو می‌رود که رکوردها دستِ‌کم ۱۰ دقیقه پیش صف شده‌اند (تراکنش‌هایِ دیرتر Commitشده جا نمی‌مانند)
    DECLARE @NewScanFrom BIGINT = (SELECT MAX(SourceID) FROM dbo.PushOutbox
                                   WHERE SourceType = 'NOTIFICATION' AND Date_InsertFirst < DATEADD(MINUTE, -10, @Now));
    UPDATE dbo.PushState SET NotificationScanFromID = @NewScanFrom, Date_LastUpdate = SYSDATETIME()
    WHERE PushStateID = 1 AND @NewScanFrom IS NOT NULL AND @NewScanFrom > ISNULL(NotificationScanFromID, 0);

    COMMIT;
    SELECT 1 AS Success, N'صف‌بندی انجام شد.' AS Message, @N AS NotificationsQueued, @R AS RemindersQueued, @I AS InvitesQueued, @C AS CancelsQueued, @E AS EventNoticesQueued, @Z AS SnoozesQueued;
END
GO

/* بررسیِ دوباره پیش از ارسال: پیامِ خوانده‌شده / یادآوریِ تأییدشده یا جابه‌جاشده دیگر ارسال نمی‌شود؛
   اعلانِ عمومی به کاربری که در این فاصله غیرفعال شده ارسال نمی‌شود. */
ALTER PROCEDURE dbo.sp_Push_CheckOutbox
    @PushOutboxID BIGINT,
    @Worker       NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Type VARCHAR(20), @SourceID BIGINT, @Version DATETIME2(0), @UserID INT;
    SELECT @Type = SourceType, @SourceID = SourceID, @Version = SourceVersion, @UserID = UserID
    FROM dbo.PushOutbox WHERE PushOutboxID = @PushOutboxID AND Status = 'SENDING' AND LockedBy = @Worker;
    IF @Type IS NULL
    BEGIN SELECT 'LEASE_LOST' AS Validity; RETURN; END

    IF @Type = 'NOTIFICATION'
    BEGIN
        IF EXISTS (SELECT 1 FROM dbo.UserNotifications WHERE UserNotificationID = @SourceID AND IsRead = 1)
           OR NOT EXISTS (SELECT 1 FROM dbo.UserNotifications WHERE UserNotificationID = @SourceID)
        BEGIN SELECT 'SKIPPED_READ' AS Validity; RETURN; END
    END
    ELSE IF @Type = 'REMINDER'
    BEGIN
        IF EXISTS (SELECT 1 FROM dbo.Reminders r WHERE r.ReminderID = @SourceID
                   AND dbo.fn_IsTaskReminderSuppressed(r.EntityType, r.EntityID, @Version) = 1)
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END;
        IF NOT EXISTS (SELECT 1 FROM dbo.Reminders WHERE ReminderID = @SourceID AND IsActive = 1 AND IsSent = 0 AND ISNULL(SnoozedUntil, RemindAt) = @Version) /* پچِ ۱۳۱ */
        BEGIN SELECT 'SKIPPED_ACKNOWLEDGED' AS Validity; RETURN; END
        /* پچِ ۱۱۳ — وقوعِ جلسه در این فاصله تمام شده (زمان‌بندِ متوقف/گوشیِ آفلاین) → یادآوریِ منقضی ارسال نمی‌شود */
        IF EXISTS (SELECT 1 FROM dbo.Reminders R INNER JOIN dbo.CalendarEvents E ON R.EntityType = N'CALENDAR_EVENT' AND E.EventID = R.EntityID
                   WHERE R.ReminderID = @SourceID AND DATEADD(SECOND, DATEDIFF(SECOND, E.StartDateTime, E.EndDateTime), DATEADD(MINUTE, ISNULL(R.OffsetMinutes, 0), R.RemindAt)) < SYSDATETIME())
        BEGIN SELECT 'SKIPPED_STALE' AS Validity; RETURN; END
        /* رویدادِ یادآوری در این فاصله حذف یا «لغو» شده → ارسال نمی‌شود */
        IF EXISTS (SELECT 1 FROM dbo.Reminders R WHERE R.ReminderID = @SourceID AND R.EntityType = N'CALENDAR_EVENT'
                   AND NOT EXISTS (SELECT 1 FROM dbo.CalendarEvents E WHERE E.EventID = R.EntityID AND E.IsActive = 1 AND E.Status NOT IN (N'CANCELLED', N'DONE') /* پچِ ۱۱۶: انجام‌شده هم */))
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
        /* کاربر در این فاصله غیرفعال شده، مجوزِ تقویم را از دست داده یا دعوت را رد کرده → ارسال نمی‌شود */
        IF NOT EXISTS (SELECT 1 FROM dbo.Reminders R WHERE R.ReminderID = @SourceID
      AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = R.UserID AND AU.IsActive = 1) /* کاربرِ غیرفعال یادآوری نمی‌گیرد */
      AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(R.UserID, N'CALENDAR_VIEW')) /* بدونِ مجوزِ تقویم یادآوری نمی‌گیرد */
      AND NOT EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees RA WHERE R.EntityType = N'CALENDAR_EVENT' AND RA.EventID = R.EntityID
                      AND RA.UserID = R.UserID AND RA.IsActive = 1 AND RA.ResponseStatus = N'REJECTED') /* دعوت را رد کرده */)
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
    END
    ELSE IF @Type = 'INVITE'
    BEGIN
        /* پاسخ داده یا دعوتِ تازه‌تری صادر شده → این نسخه ارسال نمی‌شود */
        IF NOT EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees WHERE CalendarEventAttendeeID = @SourceID AND IsActive = 1
                       AND ResponseStatus = N'PENDING' AND InvitedAt = @Version)
        BEGIN SELECT 'SKIPPED_ACKNOWLEDGED' AS Validity; RETURN; END
        /* رویداد حذف/لغو شده یا تمام شده، یا گیرنده غیرفعال/بی‌مجوز شده */
        IF NOT EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees A
                       INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID AND E.IsActive = 1 AND E.Status NOT IN (N'CANCELLED', N'DONE') /* پچِ ۱۱۶: انجام‌شده هم */
                       WHERE A.CalendarEventAttendeeID = @SourceID
                         AND (E.RecurrenceType = N'NONE' AND E.EndDateTime >= SYSDATETIME() OR E.RecurrenceType <> N'NONE' AND (E.RecurrenceEndDate IS NULL OR E.RecurrenceEndDate >= CAST(SYSDATETIME() AS DATE)))
                         AND EXISTS (SELECT 1 FROM dbo.Users AU WHERE AU.UserID = A.UserID AND AU.IsActive = 1)
          AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(A.UserID, N'CALENDAR_VIEW')))
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
    END
    ELSE IF @Type = 'CANCEL'
    BEGIN
        /* پچِ ۱۱۳ — جلسه دوباره فعال شده یا نسخهٔ تازه‌تری صادر شده → این نسخه ارسال نمی‌شود */
        IF NOT EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees A
                       INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID AND (E.IsActive = 0 OR (E.Status = N'CANCELLED' AND A.IsActive = 1))
                       WHERE A.CalendarEventAttendeeID = @SourceID AND A.CancelNoticeAt = @Version)
        BEGIN SELECT 'SKIPPED_ACKNOWLEDGED' AS Validity; RETURN; END
        /* جلسه در این فاصله تمام شده (مثلاً تلاشِ دوبارهٔ دیرهنگام) → اطلاعِ لغو بی‌معناست */
        IF EXISTS (SELECT 1 FROM dbo.CalendarEventAttendees A INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID
                   WHERE A.CalendarEventAttendeeID = @SourceID
                     AND (E.RecurrenceType = N'NONE' AND E.EndDateTime < SYSDATETIME() OR E.RecurrenceType <> N'NONE' AND E.RecurrenceEndDate < CAST(SYSDATETIME() AS DATE)))
        BEGIN SELECT 'SKIPPED_STALE' AS Validity; RETURN; END
        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
           OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW'))
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
    END
    ELSE IF @Type = 'CALEVENT'
    BEGIN
        /* پچِ ۱۳۰ — رویداد در این فاصله حذف شده، یا گیرنده غیرفعال/بی‌مجوز شده */
        IF NOT EXISTS (SELECT 1 FROM dbo.CalendarEventNotices N INNER JOIN dbo.CalendarEvents E ON E.EventID = N.EventID AND E.IsActive = 1
                       WHERE N.NoticeID = @SourceID AND N.UserID = @UserID)
           OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
           OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW'))
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
    END
    ELSE IF @Type = 'SNOOZE'
    BEGIN
        /* پچِ ۱۳۲ — دوباره تعویق شده (نسخهٔ تازه‌تر) یا گیرنده در این فاصله دسترسی‌اش را از دست داده → این نسخه ارسال نمی‌شود */
        DECLARE @ZKind VARCHAR(20), @ZSrc BIGINT;
        SELECT @ZKind = SourceKind, @ZSrc = SourceID FROM dbo.NotificationSnoozes
        WHERE SnoozeID = @SourceID AND UserID = @UserID AND IsActive = 1 AND SnoozedUntil = @Version;
        IF dbo.fn_IsTaskReminderSuppressed(@ZKind, @ZSrc, @Version) = 1
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END;
        IF @ZKind IS NULL
        BEGIN SELECT 'SKIPPED_ACKNOWLEDGED' AS Validity; RETURN; END
        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
           OR (@ZKind = 'MESSAGE' AND NOT EXISTS (SELECT 1 FROM dbo.UserNotifications WHERE UserID = @UserID AND MessageID = @ZSrc))
           OR (@ZKind IN ('INVITE', 'CANCEL', 'CALEVENT') AND NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW')))
           OR (@ZKind = 'CALEVENT' AND NOT EXISTS (SELECT 1 FROM dbo.CalendarEvents WHERE EventID = @ZSrc AND IsActive = 1))
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
    END
    ELSE IF @Type = 'BROADCAST'
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
           OR NOT EXISTS (SELECT 1 FROM dbo.PushBroadcastRecipients WHERE PushBroadcastRecipientID = @SourceID AND UserID = @UserID)
        BEGIN SELECT 'SKIPPED_INVALID' AS Validity; RETURN; END
    END
    /* پچِ ۱۱۳ — پایانِ اعتبار: Push پس از پایانِ وقوع/جلسه بی‌معناست؛ برنامه TTL را حداکثر تا این لحظه می‌گذارد.
       ثانیه‌هایِ باقی‌مانده همین‌جا با ساعتِ SQL Server حساب می‌شود (Laravel روی UTC است؛ تاریخ‌ها ساعتِ دیواریِ SQL‌اند). NULL = TTLِ پیش‌فرض. */
    DECLARE @ExpiresAt DATETIME2(0) =
           CASE @Type
               WHEN 'REMINDER' THEN (SELECT DATEADD(SECOND, DATEDIFF(SECOND, E.StartDateTime, E.EndDateTime), DATEADD(MINUTE, ISNULL(R.OffsetMinutes, 0), R.RemindAt))
                                     FROM dbo.Reminders R INNER JOIN dbo.CalendarEvents E ON R.EntityType = N'CALENDAR_EVENT' AND E.EventID = R.EntityID
                                     WHERE R.ReminderID = @SourceID)
               WHEN 'INVITE' THEN (SELECT CASE WHEN E.RecurrenceType = N'NONE' THEN E.EndDateTime END
                                   FROM dbo.CalendarEventAttendees A INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID WHERE A.CalendarEventAttendeeID = @SourceID)
               WHEN 'CANCEL' THEN (SELECT CASE WHEN E.RecurrenceType = N'NONE' THEN E.EndDateTime END
                                   FROM dbo.CalendarEventAttendees A INNER JOIN dbo.CalendarEvents E ON E.EventID = A.EventID WHERE A.CalendarEventAttendeeID = @SourceID)
           END;
    SELECT 'OK' AS Validity, DATEDIFF(SECOND, SYSDATETIME(), @ExpiresAt) AS ExpiresInSeconds;
END
GO
