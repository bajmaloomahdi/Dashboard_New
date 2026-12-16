-- Personal cartable. Requires the installed message receipts, workflow task integration,
-- LetterTemplates, and the request-aware sp_InsertMessage from earlier patches.
-- Existing messages and receipts are read in place. No backfill or permission changes.
IF COL_LENGTH('dbo.Messages', 'LetterTemplateID') IS NULL
    ALTER TABLE dbo.Messages ADD LetterTemplateID int NULL
        CONSTRAINT FK_Messages_CartableLetterTemplate REFERENCES dbo.LetterTemplates(LetterTemplateID);
IF COL_LENGTH('dbo.MessageViews', 'LastCartableVersion') IS NULL
    ALTER TABLE dbo.MessageViews ADD LastCartableVersion bigint NULL;
IF OBJECT_ID('dbo.MessageCartableRevisions', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.MessageCartableRevisions (
        MessageID int NOT NULL CONSTRAINT PK_MessageCartableRevisions PRIMARY KEY
            CONSTRAINT FK_MessageCartableRevisions_Message REFERENCES dbo.Messages(MessageID) ON DELETE CASCADE,
        Revision bigint NOT NULL
    );
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_Messages ON dbo.Messages
AFTER INSERT, UPDATE
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT MessageID, Subject, MessageText, DueDate, msgPriorityID, MessageTypeID, LetterTemplateID FROM inserted
        EXCEPT
        SELECT MessageID, Subject, MessageText, DueDate, msgPriorityID, MessageTypeID, LetterTemplateID FROM deleted
    ), RemovedOrUpdated AS (
        SELECT MessageID, Subject, MessageText, DueDate, msgPriorityID, MessageTypeID, LetterTemplateID FROM deleted
        EXCEPT
        SELECT MessageID, Subject, MessageText, DueDate, msgPriorityID, MessageTypeID, LetterTemplateID FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT MessageID FROM Changed
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_MessageComments ON dbo.MessageComments
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT MessageCommentID, MessageID, Comment FROM inserted
        EXCEPT
        SELECT MessageCommentID, MessageID, Comment FROM deleted
    ), RemovedOrUpdated AS (
        SELECT MessageCommentID, MessageID, Comment FROM deleted
        EXCEPT
        SELECT MessageCommentID, MessageID, Comment FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT MessageID FROM Changed
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_MessageAttachments ON dbo.MessageAttachments
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT MessageAttachmentID, MessageID, FileName, FileExtension, FileSize, FilePath FROM inserted
        EXCEPT
        SELECT MessageAttachmentID, MessageID, FileName, FileExtension, FileSize, FilePath FROM deleted
    ), RemovedOrUpdated AS (
        SELECT MessageAttachmentID, MessageID, FileName, FileExtension, FileSize, FilePath FROM deleted
        EXCEPT
        SELECT MessageAttachmentID, MessageID, FileName, FileExtension, FileSize, FilePath FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT MessageID FROM Changed
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_MessageCommentAttachments ON dbo.MessageCommentAttachments
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT MessageCommentAttachmentID, MessageCommentID, FileName, FileExtension, FileSize, FilePath FROM inserted
        EXCEPT
        SELECT MessageCommentAttachmentID, MessageCommentID, FileName, FileExtension, FileSize, FilePath FROM deleted
    ), RemovedOrUpdated AS (
        SELECT MessageCommentAttachmentID, MessageCommentID, FileName, FileExtension, FileSize, FilePath FROM deleted
        EXCEPT
        SELECT MessageCommentAttachmentID, MessageCommentID, FileName, FileExtension, FileSize, FilePath FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT c.MessageID FROM Changed x JOIN dbo.MessageComments c ON c.MessageCommentID = x.MessageCommentID
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_MessageDetails ON dbo.MessageDetails
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT MessageDetailID, MessageID, ToUserID, FromUserID, MessageStatusID, Description FROM inserted
        EXCEPT
        SELECT MessageDetailID, MessageID, ToUserID, FromUserID, MessageStatusID, Description FROM deleted
    ), RemovedOrUpdated AS (
        SELECT MessageDetailID, MessageID, ToUserID, FromUserID, MessageStatusID, Description FROM deleted
        EXCEPT
        SELECT MessageDetailID, MessageID, ToUserID, FromUserID, MessageStatusID, Description FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT MessageID FROM Changed
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_MessageCopies ON dbo.MessageCopies
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT MessageCopyID, MessageID, UserID, Description FROM inserted
        EXCEPT
        SELECT MessageCopyID, MessageID, UserID, Description FROM deleted
    ), RemovedOrUpdated AS (
        SELECT MessageCopyID, MessageID, UserID, Description FROM deleted
        EXCEPT
        SELECT MessageCopyID, MessageID, UserID, Description FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT MessageID FROM Changed
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO
CREATE OR ALTER TRIGGER dbo.tr_Cartable_WorkflowHistory ON dbo.WorkflowHistory
AFTER INSERT
AS
BEGIN
    IF ROWCOUNT_BIG() = 0 RETURN;
    SET NOCOUNT ON;

    ;WITH AddedOrUpdated AS (
        SELECT HistoryID, MessageID, EventCode FROM inserted
        EXCEPT
        SELECT HistoryID, MessageID, EventCode FROM deleted
    ), RemovedOrUpdated AS (
        SELECT HistoryID, MessageID, EventCode FROM deleted
        EXCEPT
        SELECT HistoryID, MessageID, EventCode FROM inserted
    ), Changed AS (
        SELECT * FROM AddedOrUpdated
        UNION ALL
        SELECT * FROM RemovedOrUpdated
    ), Affected AS (
        SELECT MessageID FROM Changed
        WHERE MessageID IS NOT NULL AND EventCode IN (
            'TASK_CREATED','TASK_DECISION','TASK_COMPLETED','TASK_FORWARDED',
            'TASK_DELEGATED','TASK_DELEGATION_REVOKED','TASK_CANCELLED'
        )
        UNION ALL
        SELECT s.MessageID FROM inserted h JOIN dbo.WorkflowStepInstances s ON s.InstanceID = h.InstanceID
        WHERE s.MessageID IS NOT NULL AND h.EventCode IN (
            'INSTANCE_COMPLETED','INSTANCE_CANCELLED','INSTANCE_SUSPENDED','INSTANCE_RESUMED','INSTANCE_FAILED'
        )
    )
    MERGE dbo.MessageCartableRevisions WITH (HOLDLOCK) AS target
    USING (SELECT DISTINCT a.MessageID FROM Affected a
           JOIN dbo.Messages m ON m.MessageID = a.MessageID) AS source
       ON target.MessageID = source.MessageID
    WHEN MATCHED THEN UPDATE SET Revision = target.Revision + 1
    WHEN NOT MATCHED THEN INSERT (MessageID, Revision) VALUES (source.MessageID, 1);
END;
GO


CREATE OR ALTER PROCEDURE dbo.sp_InsertMessage
    @MessageTypeID    INT,                  -- از جدول MessageTypes
    @msgPriorityID    INT,                  -- << جدید: از جدول msgPriorities
    @Subject          NVARCHAR(500),
    @MessageText      NVARCHAR(MAX) = NULL,
    @RecipientType    TINYINT,              -- 1=کاربر/های مشخص  2=همه کاربران  3=همه مدیرها
    @RecipientUserIDs NVARCHAR(MAX) = NULL,
    @CopyUserIDs      NVARCHAR(MAX) = NULL,
    @CopyDescription  NVARCHAR(1000) = NULL,
    @SenderUserID     INT,
    @Year             SMALLINT,
    @CreateUser       INT,
    @DueDate          DATE = NULL,
    @RequestID         uniqueidentifier = NULL,
    @LetterTemplateID  INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Success          BIT           = 0;
    DECLARE @Message          NVARCHAR(500) = N'';
    DECLARE @NewMessageID     INT           = NULL;
    DECLARE @MessageNumber    NVARCHAR(100) = N'';
    DECLARE @IsTask           BIT           = 0;
    DECLARE @DefaultStatusID  INT;

    BEGIN TRY
        -- ---------- اعتبارسنجی ----------
        IF NULLIF(@Subject, N'') IS NULL
        BEGIN
            SELECT 0 AS Success, N'موضوع پیام الزامی است.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.MessageTypes
                       WHERE MessageTypeID = @MessageTypeID AND IsActive = 1)
        BEGIN
            SELECT 0 AS Success, N'نوع پیام نامعتبر است.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        -- ========== اعتبارسنجی اولویت (جدید) ==========
        IF @msgPriorityID IS NULL
        BEGIN
            SELECT 0 AS Success, N'انتخاب اولویت پیام الزامی است.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.msgPriorities
                       WHERE msgPriorityID = @msgPriorityID AND IsActive = 1)
        BEGIN
            SELECT 0 AS Success, N'اولویت انتخاب‌شده نامعتبر یا غیرفعال است.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        IF @Year IS NULL OR @Year < 1300 OR @Year > 1600
        BEGIN
            SELECT 0 AS Success, N'سال نامعتبر است.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        SELECT @IsTask = CASE WHEN MessageTypeName = N'وظیفه' THEN 1 ELSE 0 END
        FROM dbo.MessageTypes WHERE MessageTypeID = @MessageTypeID;

        IF @RecipientType NOT IN (1, 2, 3)
        BEGIN
            SELECT 0 AS Success, N'نوع گیرنده نامعتبر است.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        IF @IsTask = 1 AND (@RecipientType <> 1 OR NULLIF(@RecipientUserIDs, N'') IS NULL)
        BEGIN
            SELECT 0 AS Success, N'برای وظیفه باید یک گیرنده مشخص انتخاب شود.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        IF @RecipientType = 1 AND NULLIF(@RecipientUserIDs, N'') IS NULL
        BEGIN
            SELECT 0 AS Success, N'حداقل یک گیرنده انتخاب کنید.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        SELECT @DefaultStatusID = MessageStatusID
        FROM dbo.MessageStatuses
        WHERE MessageStatusName = N'ارسال شده' AND IsActive = 1;

        IF @DefaultStatusID IS NULL
            SELECT @DefaultStatusID = MIN(MessageStatusID) FROM dbo.MessageStatuses;

        BEGIN TRAN;

        IF @RequestID IS NOT NULL
        BEGIN
            DECLARE @RequestLock nvarchar(255) = CONCAT(N'Raga360:send-message:', @SenderUserID, N':', @RequestID);
            DECLARE @LockResult int;
            EXEC @LockResult = sys.sp_getapplock
                @Resource = @RequestLock, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @LockResult < 0 THROW 51000, 'Could not lock message request.', 1;

            SELECT @NewMessageID = MessageID, @MessageNumber = MessageNumber
            FROM dbo.Messages WHERE SenderUserID = @SenderUserID AND RequestID = @RequestID;
            IF @NewMessageID IS NOT NULL
            BEGIN
                COMMIT;
                SELECT 1 AS Success, N'پیام قبلاً ارسال شده است.' AS Message,
                    @NewMessageID AS NewMessageID, @MessageNumber AS MessageNumber, 1 AS Replayed;
                RETURN;
            END;
        END;

        -- ---------- ثبت پیام ----------
        INSERT INTO dbo.Messages
        (
            RowGuid, MessageTypeID, msgPriorityID, SenderUserID, Subject, MessageText,
            CreateDate, CreateUser, DueDate, RequestID, LetterTemplateID
        )
        VALUES
        (
            NEWID(), @MessageTypeID, @msgPriorityID, @SenderUserID, @Subject, @MessageText,
            GETDATE(), @CreateUser, @DueDate, @RequestID, @LetterTemplateID
        );

        SET @NewMessageID = SCOPE_IDENTITY();

        -- ========== شماره‌گذاری خودکار (شروع از 000001) ==========
        DECLARE @NumberFormat NVARCHAR(100) = N'MSG-{YEAR}-{SEQ:6}';
        SELECT @NumberFormat = NumberFormat
        FROM dbo.MessageTypes WHERE MessageTypeID = @MessageTypeID;
        IF NULLIF(@NumberFormat, N'') IS NULL
            SET @NumberFormat = N'MSG-{YEAR}-{SEQ:6}';

        MERGE dbo.MessageNumberCounters WITH (HOLDLOCK) AS T
        USING (VALUES (@MessageTypeID, @Year)) AS S (MessageTypeID, Year)
            ON T.MessageTypeID = S.MessageTypeID AND T.Year = S.Year
        WHEN MATCHED THEN
            UPDATE SET LastNumber = T.LastNumber + 1
        WHEN NOT MATCHED THEN
            INSERT (MessageTypeID, Year, LastNumber) VALUES (@MessageTypeID, @Year, 1);

        DECLARE @Serial INT;
        SELECT @Serial = LastNumber
        FROM dbo.MessageNumberCounters
        WHERE MessageTypeID = @MessageTypeID AND Year = @Year;

        DECLARE @Num NVARCHAR(100) = @NumberFormat;
        SET @Num = REPLACE(@Num, N'{YEAR}', CAST(@Year AS NVARCHAR(4)));

        DECLARE @Padding INT = 0;
        DECLARE @SPos INT = CHARINDEX(N'{SEQ:', @NumberFormat);
        IF @SPos > 0
        BEGIN
            DECLARE @EPos INT = CHARINDEX(N'}', @NumberFormat, @SPos);
            IF @EPos > 0
            BEGIN
                DECLARE @Pad NVARCHAR(10) = SUBSTRING(@NumberFormat, @SPos + 5, @EPos - @SPos - 5);
                IF TRY_CAST(@Pad AS INT) IS NOT NULL SET @Padding = CAST(@Pad AS INT);
            END
        END

        IF @Padding > 0
            SET @Num = REPLACE(@Num, N'{SEQ:' + CAST(@Padding AS NVARCHAR(3)) + N'}',
                RIGHT(REPLICATE(N'0', @Padding) + CAST(@Serial AS NVARCHAR(20)), @Padding));
        SET @Num = REPLACE(@Num, N'{SEQ}', CAST(@Serial AS NVARCHAR(20)));

        SET @MessageNumber = @Num;

        UPDATE dbo.Messages SET MessageNumber = @MessageNumber WHERE MessageID = @NewMessageID;

        -- ---------- گیرندگان ----------
        CREATE TABLE #Recipients (UserID INT NOT NULL PRIMARY KEY);

        IF @RecipientType = 1
        BEGIN
            INSERT INTO #Recipients (UserID)
            SELECT DISTINCT TRY_CAST(value AS INT)
            FROM STRING_SPLIT(@RecipientUserIDs, N',')
            WHERE TRY_CAST(value AS INT) IS NOT NULL
              AND EXISTS (SELECT 1 FROM dbo.Users
                          WHERE UserID = TRY_CAST(value AS INT) AND IsActive = 1);

            IF @IsTask = 1
            BEGIN
                IF (SELECT COUNT(*) FROM #Recipients) <> 1
                BEGIN
                    ROLLBACK;
                    SELECT 0 AS Success, N'برای وظیفه باید دقیقاً یک گیرنده (مدیر واحد) انتخاب شود.' AS Message,
                           NULL AS NewMessageID, N'' AS MessageNumber;
                    RETURN;
                END

                DECLARE @ToUserID INT = (SELECT TOP 1 UserID FROM #Recipients);

                IF NOT EXISTS (
                    SELECT 1 FROM dbo.UserPositions UP
                    JOIN dbo.Positions P ON P.PositionID = UP.PositionID
                    WHERE UP.UserID = @ToUserID AND UP.IsActive = 1
                      AND P.IsUnitManager = 1 AND P.IsActive = 1
                )
                BEGIN
                    ROLLBACK;
                    SELECT 0 AS Success, N'گیرنده باید مدیر واحد باشد.' AS Message,
                           NULL AS NewMessageID, N'' AS MessageNumber;
                    RETURN;
                END

                -- پچِ ۱۳۴: هر کاربری می‌تواند به مدیرِ هر واحدی وظیفه بفرستد (قیدِ «فقط مدیرِ واحدِ خود» برداشته شد)
            END
        END
        ELSE IF @RecipientType = 2
        BEGIN
            IF @IsTask = 1
            BEGIN
                ROLLBACK;
                SELECT 0 AS Success, N'برای وظیفه نمی‌توان به همه ارسال کرد.' AS Message,
                       NULL AS NewMessageID, N'' AS MessageNumber;
                RETURN;
            END
            INSERT INTO #Recipients (UserID)
            SELECT UserID FROM dbo.Users WHERE IsActive = 1;
        END
        ELSE IF @RecipientType = 3
        BEGIN
            IF @IsTask = 1
            BEGIN
                ROLLBACK;
                SELECT 0 AS Success, N'برای وظیفه نمی‌توان به همه مدیران ارسال کرد.' AS Message,
                       NULL AS NewMessageID, N'' AS MessageNumber;
                RETURN;
            END
            INSERT INTO #Recipients (UserID)
            SELECT DISTINCT UP.UserID
            FROM dbo.UserPositions UP
            JOIN dbo.Positions P ON P.PositionID = UP.PositionID
            WHERE UP.IsActive = 1 AND P.IsUnitManager = 1 AND P.IsActive = 1
              AND EXISTS (SELECT 1 FROM dbo.Users U WHERE U.UserID = UP.UserID AND U.IsActive = 1);
        END

        DELETE FROM #Recipients WHERE UserID = @SenderUserID;

        IF NOT EXISTS (SELECT 1 FROM #Recipients)
        BEGIN
            ROLLBACK;
            SELECT 0 AS Success, N'گیرنده‌ای برای ارسال یافت نشد.' AS Message,
                   NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        INSERT INTO dbo.MessageDetails
        (
            RowGuid, MessageID, FromUserID, ToUserID, MessageStatusID,
            CreateDate, CreateUser
        )
        SELECT
            NEWID(), @NewMessageID, @SenderUserID, R.UserID, @DefaultStatusID,
            GETDATE(), @CreateUser
        FROM #Recipients R;

        -- ========== اعلان برای گیرنده‌ها ==========
        INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
        SELECT R.UserID, @NewMessageID, GETDATE(), 0
        FROM #Recipients R
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.UserNotifications UN
            WHERE UN.UserID = R.UserID AND UN.MessageID = @NewMessageID AND UN.IsRead = 0
        );

        -- ---------- رونوشت‌ها (با توضیحات) ----------
        IF NULLIF(@CopyUserIDs, N'') IS NOT NULL
        BEGIN
            INSERT INTO dbo.MessageCopies
            (
                RowGuid, MessageID, UserID, Description, CreateDate, CreateUser
            )
            SELECT DISTINCT
                NEWID(), @NewMessageID, TRY_CAST(value AS INT), @CopyDescription, GETDATE(), @CreateUser
            FROM STRING_SPLIT(@CopyUserIDs, N',')
            WHERE TRY_CAST(value AS INT) IS NOT NULL
              AND TRY_CAST(value AS INT) <> @SenderUserID
              AND EXISTS (SELECT 1 FROM dbo.Users
                          WHERE UserID = TRY_CAST(value AS INT) AND IsActive = 1);

            -- ========== اعلان برای رونوشت‌ها ==========
            INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
            SELECT DISTINCT TRY_CAST(value AS INT), @NewMessageID, GETDATE(), 0
            FROM STRING_SPLIT(@CopyUserIDs, N',')
            WHERE TRY_CAST(value AS INT) IS NOT NULL
              AND TRY_CAST(value AS INT) <> @SenderUserID
              AND NOT EXISTS (
                SELECT 1 FROM dbo.UserNotifications UN
                WHERE UN.UserID = TRY_CAST(value AS INT) AND UN.MessageID = @NewMessageID AND UN.IsRead = 0
              );
        END

        IF @IsTask = 1 AND @DueDate IS NOT NULL
        BEGIN
            DECLARE @EventAssignee INT;
            SELECT @EventAssignee = UserID FROM #Recipients;
            DECLARE @EventResult TABLE (Success BIT, Message NVARCHAR(500), NewEventID BIGINT);
            INSERT INTO @EventResult
                EXEC dbo.sp_Calendar_CreateTaskDueEvent
                    @ProjectID = NULL, @MessageID = @NewMessageID, @Title = @Subject,
                    @Description = @MessageText, @DueDate = @DueDate,
                    @CreatorUserID = @SenderUserID, @AssigneeUserID = @EventAssignee;
            IF NOT EXISTS (SELECT 1 FROM @EventResult WHERE Success = 1 AND NewEventID IS NOT NULL)
                THROW 51000, 'Task calendar event could not be created.', 1;
        END
        COMMIT;

        SET @Success = 1;
        SET @Message = N'پیام با موفقیت ارسال شد. شماره: ' + @MessageNumber;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در ارسال پیام: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message,
           @NewMessageID AS NewMessageID, @MessageNumber AS MessageNumber;
END

GO
CREATE OR ALTER PROCEDURE dbo.sp_GetPersonalCartableMessageState
    @UserID int, @MessageID int
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.Messages WHERE MessageID = @MessageID AND SenderUserID = @UserID)
       AND NOT EXISTS (SELECT 1 FROM dbo.MessageDetails WHERE MessageID = @MessageID AND ToUserID = @UserID)
       AND NOT EXISTS (SELECT 1 FROM dbo.MessageCopies WHERE MessageID = @MessageID AND UserID = @UserID)
       AND NOT EXISTS (
           SELECT 1 FROM dbo.WorkflowStepInstances s JOIN dbo.WorkflowTaskAssignees a ON a.StepInstanceID = s.StepInstanceID
           WHERE s.MessageID = @MessageID AND a.UserID = @UserID AND a.IsActive = 1
       )
    BEGIN
        SELECT CAST(NULL AS varchar(20)) AS Revision, CAST(NULL AS varchar(20)) AS NotificationID WHERE 1 = 0;
        RETURN;
    END;

    DECLARE @NotificationID bigint = (
        SELECT MAX(UserNotificationID) FROM dbo.UserNotifications WHERE UserID = @UserID AND MessageID = @MessageID
    );
    SELECT CONVERT(varchar(20), ISNULL(r.Revision, 0)) AS Revision,
           CONVERT(varchar(20), ISNULL(@NotificationID, 0)) AS NotificationID
    FROM dbo.Messages m LEFT JOIN dbo.MessageCartableRevisions r ON r.MessageID = m.MessageID
    WHERE m.MessageID = @MessageID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_MarkPersonalCartableMessageSeen
    @UserID int, @MessageID int, @Revision bigint, @NotificationID bigint
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @State table (Revision bigint, NotificationID bigint);
    INSERT INTO @State EXEC dbo.sp_GetPersonalCartableMessageState @UserID, @MessageID;
    IF NOT EXISTS (SELECT 1 FROM @State WHERE Revision >= @Revision AND NotificationID >= @NotificationID)
    BEGIN
        SELECT CAST(0 AS bit) AS Accepted;
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRAN;
        UPDATE dbo.UserNotifications SET IsRead = 1
        WHERE UserID = @UserID AND MessageID = @MessageID AND IsRead = 0
          AND UserNotificationID <= @NotificationID;

        DECLARE @ExistingVersion bigint, @Exists bit = 0;
        SELECT @ExistingVersion = LastCartableVersion, @Exists = 1
        FROM dbo.MessageViews WITH (UPDLOCK, HOLDLOCK)
        WHERE UserID = @UserID AND MessageID = @MessageID;

        IF @Exists = 0
            INSERT dbo.MessageViews (UserID, MessageID, LastCartableVersion)
            VALUES (@UserID, @MessageID, @Revision);
        ELSE IF @ExistingVersion IS NULL OR @ExistingVersion < @Revision
            UPDATE dbo.MessageViews
            SET LastCartableVersion = @Revision, LastViewDate = SYSDATETIME()
            WHERE UserID = @UserID AND MessageID = @MessageID;
        COMMIT;
        SELECT CAST(1 AS bit) AS Accepted;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetPersonalCartablePage
    @UserID int, @Mode varchar(8), @Category varchar(12) = 'task',
    @Search nvarchar(200) = NULL, @TemplateIDs nvarchar(max) = N'[]',
    @StatusIDs nvarchar(max) = N'[]', @PriorityIDs nvarchar(max) = N'[]',
    @OpenOnly bit = 0, @Page int = 1, @PageSize int = 20,
    @Sort varchar(16) = 'date', @Ascending bit = 0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @SearchPattern nvarchar(402) = N'%' + REPLACE(REPLACE(REPLACE(REPLACE(@Search,
         N'~', N'~~'), N'%', N'~%'), N'_', N'~_'), N'[', N'~[') + N'%';
    SELECT @Page = CASE WHEN @Page BETWEEN 1 AND 100000 THEN @Page ELSE 1 END,
           @PageSize = CASE WHEN @PageSize IN (10,20,50,100) THEN @PageSize ELSE 20 END;

    ;WITH ParticipantMessages AS (
        SELECT MessageID FROM dbo.Messages WHERE SenderUserID = @UserID AND @Mode IN ('sent','archive')
        UNION
        SELECT MessageID FROM dbo.MessageDetails WHERE ToUserID = @UserID AND @Mode IN ('inbox','archive')
        UNION
        SELECT MessageID FROM dbo.MessageCopies WHERE UserID = @UserID AND @Mode IN ('inbox','archive')
        UNION
        SELECT s.MessageID FROM dbo.WorkflowStepInstances s
        JOIN dbo.WorkflowTaskAssignees a ON a.StepInstanceID = s.StepInstanceID
        WHERE a.UserID = @UserID AND a.IsActive = 1 AND s.MessageID IS NOT NULL AND @Mode IN ('inbox','archive')
    )
    SELECT m.MessageID, m.MessageNumber, m.Subject, m.CreateDate, m.DueDate,
           LTRIM(CONCAT(u.FirstName, N' ', u.LastName)) AS SenderName,
           CAST(ISNULL(wf.IsWorkflow,0) AS bit) AS IsWorkflow,
           CASE WHEN wf.IsWorkflow = 1 THEN 'workflow' WHEN mt.MessageTypeCode = 102 THEN 'task' ELSE 'info' END AS Category,
           COALESCE(m.LetterTemplateID, wf.RuntimeTemplateID, sourceLetter.LetterTemplateID) AS TemplateID, t.Name AS TemplateName,
           m.msgPriorityID, p.Name AS PriorityName, p.SortOrder AS PrioritySortOrder,
           status.MessageStatusID, status.MessageStatusName,
           CAST(CASE WHEN mv.MessageViewID IS NOT NULL OR notification.Viewed = 1 THEN 1 ELSE 0 END AS bit) AS IsRead,
           unseen.HasUnread AS HasUnread,
           CAST(CASE WHEN wf.IsWorkflow = 1 THEN ISNULL(wf.CanAct,0)
               WHEN mt.MessageTypeCode = 102 AND latest.ToUserID = @UserID
                AND currentStatus.MessageStatusCode NOT IN (104,106) THEN 1 ELSE 0 END AS bit) AS CanAct,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.MessageCopies c WHERE c.MessageID = m.MessageID AND c.UserID = @UserID)
                    AND mine.MessageStatusID IS NULL THEN 1 ELSE 0 END AS bit) AS IsCopy,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.MessageComments c WHERE c.MessageID = m.MessageID AND NULLIF(c.Comment,N'') IS NOT NULL)
                    OR EXISTS (SELECT 1 FROM dbo.MessageDetails d WHERE d.MessageID = m.MessageID AND NULLIF(d.Description,N'') IS NOT NULL)
                    OR EXISTS (SELECT 1 FROM dbo.MessageCopies c WHERE c.MessageID = m.MessageID AND NULLIF(c.Description,N'') IS NOT NULL)
                    THEN 1 ELSE 0 END AS bit) AS HasDescription,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.MessageAttachments a WHERE a.MessageID = m.MessageID)
                    OR EXISTS (SELECT 1 FROM dbo.MessageComments c JOIN dbo.MessageCommentAttachments a ON a.MessageCommentID = c.MessageCommentID WHERE c.MessageID = m.MessageID)
                    THEN 1 ELSE 0 END AS bit) AS HasAttachment
    INTO #Scoped
    FROM ParticipantMessages pm
    JOIN dbo.Messages m ON m.MessageID = pm.MessageID
    JOIN dbo.MessageTypes mt ON mt.MessageTypeID = m.MessageTypeID
    LEFT JOIN dbo.Users u ON u.UserID = m.SenderUserID
    LEFT JOIN dbo.msgPriorities p ON p.msgPriorityID = m.msgPriorityID
    LEFT JOIN dbo.MessageViews mv ON mv.MessageID = m.MessageID AND mv.UserID = @UserID
    LEFT JOIN dbo.MessageCartableRevisions rev ON rev.MessageID = m.MessageID
    OUTER APPLY (
        SELECT TOP (1) d.ToUserID, d.MessageStatusID FROM dbo.MessageDetails d WHERE d.MessageID = m.MessageID
        ORDER BY d.CreateDate DESC,d.MessageDetailID DESC
    ) latest
    OUTER APPLY (
        SELECT TOP (1) d.MessageStatusID FROM dbo.MessageDetails d WHERE d.MessageID = m.MessageID AND d.ToUserID = @UserID
        ORDER BY d.CreateDate DESC,d.MessageDetailID DESC
    ) mine
    OUTER APPLY (
        SELECT MAX(1) AS IsWorkflow, MIN(CASE WHEN i.EntityType = 'MESSAGE' THEN i.EntityID END) AS SourceMessageID,
               MIN(startEvent.TemplateID) AS RuntimeTemplateID,
               MAX(CASE WHEN i.Status = 'RUNNING' AND s.Status = 'ACTIVE' AND actor.CanAct = 1 THEN 1 ELSE 0 END) AS CanAct
        FROM dbo.WorkflowStepInstances s JOIN dbo.WorkflowInstances i ON i.InstanceID = s.InstanceID
        OUTER APPLY (SELECT TOP (1) 1 AS CanAct FROM dbo.WorkflowTaskAssignees a
                     WHERE a.StepInstanceID = s.StepInstanceID AND a.UserID = @UserID AND a.IsActive = 1 AND a.Decision IS NULL) actor
        OUTER APPLY (
            SELECT TOP (1) TRY_CONVERT(int, JSON_VALUE(CASE WHEN ISJSON(h.DetailJson)=1 THEN h.DetailJson END,
                '$.letterTemplateId')) AS TemplateID
            FROM dbo.WorkflowHistory h
            WHERE h.InstanceID = i.InstanceID AND h.EventCode = 'INSTANCE_STARTED'
            ORDER BY h.HistoryID
        ) startEvent
        WHERE s.MessageID = m.MessageID
    ) wf
    LEFT JOIN dbo.Messages sourceLetter ON sourceLetter.MessageID = wf.SourceMessageID
    LEFT JOIN dbo.LetterTemplates t ON t.LetterTemplateID = COALESCE(m.LetterTemplateID, wf.RuntimeTemplateID, sourceLetter.LetterTemplateID)
    LEFT JOIN dbo.MessageStatuses currentStatus ON currentStatus.MessageStatusID = latest.MessageStatusID
    LEFT JOIN dbo.MessageStatuses status ON status.MessageStatusID =
        CASE WHEN @Mode = 'sent' THEN latest.MessageStatusID ELSE ISNULL(mine.MessageStatusID,latest.MessageStatusID) END
    OUTER APPLY (
        SELECT MAX(CASE WHEN n.IsRead = 1 THEN 1 ELSE 0 END) AS Viewed,
               MAX(CASE WHEN n.IsRead = 0 THEN 1 ELSE 0 END) AS Unseen
        FROM dbo.UserNotifications n WHERE n.UserID = @UserID AND n.MessageID = m.MessageID
    ) notification
    OUTER APPLY (
        SELECT TOP (1) 1 AS IsParticipant FROM (
            SELECT c.MessageID FROM dbo.MessageCopies c WHERE c.MessageID = m.MessageID AND c.UserID = @UserID
            UNION ALL
            SELECT s.MessageID FROM dbo.WorkflowStepInstances s JOIN dbo.WorkflowTaskAssignees a ON a.StepInstanceID = s.StepInstanceID
            WHERE s.MessageID = m.MessageID AND a.UserID = @UserID AND a.IsActive = 1
        ) participant
    ) actorAccess
    CROSS APPLY (SELECT CAST(CASE
        WHEN rev.Revision > ISNULL(mv.LastCartableVersion,0) THEN 1
        WHEN rev.Revision IS NOT NULL OR mv.LastCartableVersion IS NOT NULL THEN 0
        -- Preserve the placement of historical messages using their existing receipts and allowed recipients.
        WHEN notification.Unseen = 1 AND (latest.ToUserID = @UserID OR
            (mine.MessageStatusID IS NOT NULL AND (mt.MessageTypeCode = 101 OR wf.IsWorkflow = 1))) THEN 1
        WHEN notification.Unseen IS NULL AND notification.Viewed IS NULL AND latest.ToUserID = @UserID
            AND mt.MessageTypeCode = 101 AND mv.MessageViewID IS NULL THEN 1
        WHEN mt.MessageTypeCode = 102 AND mv.MessageViewID IS NULL AND ISNULL(notification.Viewed,0) = 0
            AND ((latest.ToUserID = @UserID AND currentStatus.MessageStatusCode NOT IN (104,106))
                OR (wf.IsWorkflow = 1 AND mine.MessageStatusID IS NOT NULL AND EXISTS (
                    SELECT 1 FROM dbo.MessageStatuses prior
                    WHERE prior.MessageStatusID = mine.MessageStatusID AND prior.MessageStatusCode NOT IN (104,106)
                ))) THEN 1
        ELSE 0 END AS bit) AS HasUnread) unseen
    WHERE (@Mode = 'sent' OR (@Mode = 'inbox' AND unseen.HasUnread = 1)
        OR (@Mode = 'archive' AND (
            (unseen.HasUnread = 0 AND (mine.MessageStatusID IS NOT NULL OR actorAccess.IsParticipant = 1))
            OR (m.SenderUserID = @UserID AND currentStatus.MessageStatusCode IN (104,106))
        )));

    SELECT s.* INTO #Filtered FROM #Scoped s
    WHERE (@Search IS NULL OR s.Subject LIKE @SearchPattern ESCAPE N'~' OR s.MessageNumber LIKE @SearchPattern ESCAPE N'~')
      AND (@OpenOnly = 0 OR s.CanAct = 1)
      AND (@TemplateIDs = N'[]' OR s.TemplateID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@TemplateIDs)))
      AND (@StatusIDs = N'[]' OR s.MessageStatusID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@StatusIDs)))
      AND (@PriorityIDs = N'[]' OR s.msgPriorityID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@PriorityIDs)));

    SELECT
        (SELECT COUNT(*) FROM #Filtered WHERE Category = @Category) AS Total,
        (SELECT Category, COUNT(*) AS Total FROM #Scoped GROUP BY Category FOR JSON PATH) AS Counts,
        (SELECT DISTINCT TemplateID AS value, TemplateName AS label FROM #Scoped
         WHERE Category = 'workflow' AND TemplateID IS NOT NULL ORDER BY label FOR JSON PATH) AS Templates,
        (SELECT DISTINCT MessageStatusID AS value, MessageStatusName AS label FROM #Scoped
         WHERE Category = @Category AND MessageStatusID IS NOT NULL ORDER BY label FOR JSON PATH) AS Statuses,
        (SELECT DISTINCT msgPriorityID AS value, PriorityName AS label FROM #Scoped
         WHERE Category = @Category AND msgPriorityID IS NOT NULL ORDER BY label FOR JSON PATH) AS Priorities,
        (SELECT paged.*,
             CASE WHEN @Mode = 'sent' THEN JSON_QUERY((
                 SELECT LTRIM(CONCAT(u.FirstName,N' ',u.LastName)) AS Name, mv.FirstViewDate AS SeenAt
                 FROM (
                      SELECT d.ToUserID AS UserID FROM dbo.MessageDetails d WHERE d.MessageID = paged.MessageID
                      UNION
                      SELECT c.UserID FROM dbo.MessageCopies c WHERE c.MessageID = paged.MessageID
                 ) r JOIN dbo.Users u ON u.UserID = r.UserID
                 LEFT JOIN dbo.MessageViews mv ON mv.MessageID = paged.MessageID AND mv.UserID = r.UserID
                 ORDER BY u.FirstName,u.LastName,r.UserID FOR JSON PATH
             )) END AS Recipients
         FROM (
             SELECT f.*, ROW_NUMBER() OVER (ORDER BY
                 CASE WHEN @Sort = 'template' AND @Ascending = 1 THEN TemplateName END ASC,
                 CASE WHEN @Sort = 'template' AND @Ascending = 0 THEN TemplateName END DESC,
                 CASE WHEN @Sort = 'subject' AND @Ascending = 1 THEN Subject END ASC,
                 CASE WHEN @Sort = 'subject' AND @Ascending = 0 THEN Subject END DESC,
                 CASE WHEN @Sort = 'priority' AND @Ascending = 1 THEN PrioritySortOrder END ASC,
                 CASE WHEN @Sort = 'priority' AND @Ascending = 0 THEN PrioritySortOrder END DESC,
                 CASE WHEN @Sort = 'date' AND @Ascending = 1 THEN CreateDate END ASC,
                 CreateDate DESC, MessageID DESC) AS RowOrder
             FROM #Filtered f WHERE Category = @Category
         ) paged WHERE paged.RowOrder > (@Page-1)*@PageSize AND paged.RowOrder <= @Page*@PageSize
         ORDER BY paged.RowOrder FOR JSON PATH) AS Items;
END;
GO
