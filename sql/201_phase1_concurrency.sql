-- Phase 1: concurrency controls for projects, message numbering and workflow version creation.
IF COL_LENGTH(N'dbo.Projects', N'EditVersion') IS NULL
    ALTER TABLE dbo.Projects ADD EditVersion rowversion;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetProjects
    @SearchText      NVARCHAR(250) = NULL,
    @IsActive        INT = NULL,
    @ProjectStatusID INT = NULL,
    @UserID          INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        p.ProjectID,
        CONVERT(char(16), CONVERT(binary(8), p.EditVersion), 2) AS EditVersion,
        p.DepartmentID,
        dept.DisplayName AS DepartmentName,
        CASE WHEN @UserID IS NULL OR (parent.UserID_InsertFirst = @UserID OR EXISTS (SELECT 1 FROM dbo.ProjectMembers m WHERE m.ProjectID = parent.ProjectID AND m.UserID = @UserID AND m.IsActive = 1)) THEN p.ParentProjectID END AS ParentProjectID,
        CAST(CASE WHEN p.ParentProjectID IS NULL THEN 0 ELSE 1 END AS bit) AS HasParentProject,
        p.ProjectCode,
        p.ProjectTitle,
        p.Description,
        p.StartDate,
        p.PlannedEndDate,
        p.ActualEndDate,
        p.ProjectStatusID,
        ps.Title      AS ProjectStatusTitle,
        p.ProgressPercent,
        p.IsActive,
        p.Date_InsertFirst,
        p.UserID_InsertFirst,
        p.ProjectPriorityID,
        pp.Name       AS PriorityName,
        pp.ColorHex   AS PriorityColor,
        pp.SortOrder  AS PrioritySortOrder,
        ISNULL(u.FullName, N'') AS CreatorName,
        ISNULL(resp.FullName, N'') AS ResponsibleName,
        ISNULL((SELECT COUNT(*)
                FROM dbo.ProjectMembers pm
                WHERE pm.ProjectID = p.ProjectID AND pm.IsActive = 1), 0) AS MemberCount
    FROM dbo.Projects p
    LEFT JOIN dbo.CrmDepartments dept ON dept.DepartmentID = p.DepartmentID
    LEFT JOIN dbo.Projects parent ON parent.ProjectID = p.ParentProjectID
    LEFT JOIN dbo.ProjectStatuses ps ON ps.ProjectStatusID = p.ProjectStatusID
    LEFT JOIN dbo.ProjectPriorities pp ON pp.ProjectPriorityID = p.ProjectPriorityID
    LEFT JOIN dbo.Users u ON u.UserID = p.UserID_InsertFirst
    OUTER APPLY (
        SELECT TOP 1 r.FullName
        FROM dbo.ProjectMembers pm2
        LEFT JOIN dbo.Users r ON r.UserID = pm2.UserID
        WHERE pm2.ProjectID = p.ProjectID AND pm2.IsResponsible = 1 AND pm2.IsActive = 1
    ) resp
    WHERE
        (@SearchText IS NULL OR @SearchText = '' OR p.ProjectTitle LIKE N'%' + @SearchText + N'%' OR p.ProjectCode LIKE N'%' + @SearchText + N'%')
        AND (@IsActive IS NULL OR p.IsActive = @IsActive)
        AND (@ProjectStatusID IS NULL OR p.ProjectStatusID = @ProjectStatusID)
        AND (@UserID IS NULL
             OR p.UserID_InsertFirst = @UserID          -- سازنده همیشه پروژه‌ی خودش را می‌بیند
             OR EXISTS (
                SELECT 1 FROM dbo.ProjectMembers pmx
                WHERE pmx.ProjectID = p.ProjectID AND pmx.UserID = @UserID AND pmx.IsActive = 1
            ))
    ORDER BY p.ProjectID DESC;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_UpdateProject
    @ProjectID          BIGINT,
    @ProjectCode        NVARCHAR(50),
    @ProjectTitle       NVARCHAR(250),
    @Description        NVARCHAR(MAX) = NULL,
    @StartDate          DATE = NULL,
    @PlannedEndDate     DATE = NULL,
    @ActualEndDate      DATE = NULL,
    @ProjectStatusID    INT,
    @ProjectPriorityID  INT = NULL,
    @ProgressPercent    DECIMAL(5,2) = 0,
    @IsActive           BIT = 1,
    @ModifyUser         INT = NULL,
    @ParentProjectID    BIGINT = NULL,
    @SetParentProject   BIT = 0,
    @DepartmentID       INT = NULL,
    @SetDepartment      BIT = 0,
    @ExpectedEditVersion char(16) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF @SetDepartment = 1 AND @DepartmentID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmDepartments WHERE DepartmentID=@DepartmentID AND IsActive=1)
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'دپارتمان انتخاب‌شده فعال یا معتبر نیست.' AS Message, CAST(1 AS BIT) AS DepartmentError;
            RETURN;
        END;
        IF @SetParentProject = 1
        BEGIN
            IF @@TRANCOUNT = 0 THROW 51000, 'Parent updates require a transaction.', 1;
            DECLARE @LockResult int;
            EXEC @LockResult = sys.sp_getapplock @Resource = N'Raga360:project-parent',
                @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 5000;
            IF @LockResult < 0 THROW 51000, 'Could not lock the project hierarchy.', 1;
            IF @ParentProjectID IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM dbo.Projects parent WHERE parent.ProjectID = @ParentProjectID AND (parent.UserID_InsertFirst = @ModifyUser OR EXISTS (SELECT 1 FROM dbo.ProjectMembers m WHERE m.ProjectID = parent.ProjectID AND m.UserID = @ModifyUser AND m.IsActive = 1))
        )
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'پروژهٔ والد یافت نشد یا قابل دسترسی نیست.' AS Message, CAST(1 AS BIT) AS ParentError;
            RETURN;
        END;
            DECLARE @Ancestor bigint = @ParentProjectID;
            WHILE @Ancestor IS NOT NULL
            BEGIN
                IF @Ancestor = @ProjectID
                BEGIN
                    SELECT CAST(0 AS BIT) AS Success, N'این انتخاب در سلسله‌مراتب پروژه‌ها چرخه ایجاد می‌کند.' AS Message, CAST(1 AS BIT) AS ParentError;
                    RETURN;
                END;
                SELECT @Ancestor = ParentProjectID FROM dbo.Projects WHERE ProjectID = @Ancestor;
            END;
        END;
        IF EXISTS (SELECT 1 FROM dbo.Projects WHERE ProjectCode = @ProjectCode AND ProjectID <> @ProjectID)
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'کد پروژه تکراری است.' AS Message;
            RETURN;
        END

        UPDATE dbo.Projects SET
            DepartmentID       = CASE WHEN @SetDepartment = 1 THEN @DepartmentID ELSE DepartmentID END,
            ParentProjectID    = CASE WHEN @SetParentProject = 1 THEN @ParentProjectID ELSE ParentProjectID END,
            ProjectCode        = @ProjectCode,
            ProjectTitle       = @ProjectTitle,
            Description        = @Description,
            StartDate          = @StartDate,
            PlannedEndDate     = @PlannedEndDate,
            ActualEndDate      = @ActualEndDate,
            ProjectStatusID    = @ProjectStatusID,
            ProjectPriorityID  = @ProjectPriorityID,
            ProgressPercent    = @ProgressPercent,
            IsActive           = @IsActive,
            Date_LastUpdate    = SYSDATETIME(),
            UserID_LastUpdate  = @ModifyUser
        WHERE ProjectID = @ProjectID
          AND (@ExpectedEditVersion IS NULL OR EditVersion = CONVERT(binary(8), @ExpectedEditVersion, 2));

        IF @@ROWCOUNT = 0
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'پروژه تغییر کرده است. صفحه را تازه کنید و دوباره تلاش کنید.' AS Message, CAST(1 AS BIT) AS VersionConflict;
            RETURN;
        END;

        SELECT CAST(1 AS BIT) AS Success, N'پروژه با موفقیت ویرایش شد.' AS Message;
    END TRY
    BEGIN CATCH
        SELECT CAST(0 AS BIT) AS Success, N'خطا در ویرایش پروژه: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

IF COL_LENGTH(N'dbo.Messages', N'RequestID') IS NULL
    ALTER TABLE dbo.Messages ADD RequestID uniqueidentifier NULL;
IF COL_LENGTH(N'dbo.MessageDetails', N'RequestID') IS NULL
    ALTER TABLE dbo.MessageDetails ADD RequestID uniqueidentifier NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.Messages') AND name=N'UX_Messages_Sender_Request')
    CREATE UNIQUE INDEX UX_Messages_Sender_Request ON dbo.Messages(SenderUserID,RequestID) WHERE RequestID IS NOT NULL;
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.MessageDetails') AND name=N'UX_MessageDetails_Message_Sender_Request')
    CREATE UNIQUE INDEX UX_MessageDetails_Message_Sender_Request ON dbo.MessageDetails(MessageID,FromUserID,RequestID) WHERE RequestID IS NOT NULL;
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
    @RequestID         uniqueidentifier = NULL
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
            CreateDate, CreateUser, DueDate, RequestID
        )
        VALUES
        (
            NEWID(), @MessageTypeID, @msgPriorityID, @SenderUserID, @Subject, @MessageText,
            GETDATE(), @CreateUser, @DueDate, @RequestID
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

CREATE OR ALTER PROCEDURE dbo.sp_InsertProjectTask
    @ProjectID     BIGINT,
    @Subject       NVARCHAR(500),
    @MessageText   NVARCHAR(MAX) = NULL,
    @ToUserID      INT,
    @msgPriorityID INT = NULL,
    @SenderUserID  INT,
    @Year          SMALLINT,
    @CreateUser    INT,
    @DueDate       DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Success        BIT           = 0;
    DECLARE @Message        NVARCHAR(500) = N'';
    DECLARE @NewMessageID   INT           = NULL;
    DECLARE @MessageNumber  NVARCHAR(100) = N'';
    DECLARE @MessageTypeID  INT;
    DECLARE @DefaultStatusID INT;

    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.Projects WHERE ProjectID = @ProjectID)
        BEGIN
            SELECT 0 AS Success, N'پروژه یافت نشد.' AS Message, NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        -- فقط مسئول فعال پروژه اجازه‌ی ایجاد وظیفه دارد
        IF NOT EXISTS (
            SELECT 1 FROM dbo.ProjectMembers
            WHERE ProjectID = @ProjectID AND UserID = @SenderUserID AND IsResponsible = 1 AND IsActive = 1
        )
        BEGIN
            SELECT 0 AS Success, N'فقط مسئول پروژه می‌تواند وظیفه ایجاد کند.' AS Message, NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        -- گیرنده باید عضو فعال همین پروژه باشد
        IF NOT EXISTS (
            SELECT 1 FROM dbo.ProjectMembers
            WHERE ProjectID = @ProjectID AND UserID = @ToUserID AND IsActive = 1
        )
        BEGIN
            SELECT 0 AS Success, N'گیرنده باید عضو فعال این پروژه باشد.' AS Message, NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        SELECT @MessageTypeID = MessageTypeID FROM dbo.MessageTypes WHERE MessageTypeName = N'وظیفه' AND IsActive = 1;
        IF @MessageTypeID IS NULL
        BEGIN
            SELECT 0 AS Success, N'نوع پیام «وظیفه» یافت نشد.' AS Message, NULL AS NewMessageID, N'' AS MessageNumber;
            RETURN;
        END

        -- اعتبارسنجی اولویت؛ اگر ارسال نشده یا نامعتبر بود، پایین‌ترین اولویت فعال پیش‌فرض می‌شود
        IF @msgPriorityID IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM dbo.msgPriorities WHERE msgPriorityID = @msgPriorityID AND IsActive = 1
        )
        BEGIN
            SET @msgPriorityID = NULL;
        END

        IF @msgPriorityID IS NULL
        BEGIN
            SELECT TOP 1 @msgPriorityID = msgPriorityID
            FROM dbo.msgPriorities
            WHERE IsActive = 1
            ORDER BY SortOrder ASC;
        END

        SELECT @DefaultStatusID = MessageStatusID
        FROM dbo.MessageStatuses
        WHERE MessageStatusName = N'ارسال شده' AND IsActive = 1;
        IF @DefaultStatusID IS NULL
            SELECT @DefaultStatusID = MIN(MessageStatusID) FROM dbo.MessageStatuses;

        BEGIN TRAN;

        DECLARE @ProjectTaskLock nvarchar(255) = CONCAT(N'Raga360:project-task-order:', @ProjectID);
        DECLARE @LockResult int;
        EXEC @LockResult = sys.sp_getapplock
            @Resource = @ProjectTaskLock, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, 'Could not lock project task order.', 1;


        INSERT INTO dbo.Messages
            (RowGuid, MessageTypeID, msgPriorityID, SenderUserID, Subject, MessageText, CreateDate, CreateUser, DueDate)
        VALUES
            (NEWID(), @MessageTypeID, @msgPriorityID, @SenderUserID, @Subject, @MessageText, GETDATE(), @CreateUser, @DueDate);

        SET @NewMessageID = SCOPE_IDENTITY();

        -- ---------- شماره‌گذاری خودکار (همانند sp_InsertMessage) ----------
        DECLARE @NumberFormat NVARCHAR(100) = N'MSG-{YEAR}-{SEQ:6}';
        SELECT @NumberFormat = NumberFormat FROM dbo.MessageTypes WHERE MessageTypeID = @MessageTypeID;
        IF NULLIF(@NumberFormat, N'') IS NULL SET @NumberFormat = N'MSG-{YEAR}-{SEQ:6}';

        MERGE dbo.MessageNumberCounters WITH (HOLDLOCK) AS T
        USING (VALUES (@MessageTypeID, @Year)) AS S (MessageTypeID, Year)
            ON T.MessageTypeID = S.MessageTypeID AND T.Year = S.Year
        WHEN MATCHED THEN
            UPDATE SET LastNumber = T.LastNumber + 1
        WHEN NOT MATCHED THEN
            INSERT (MessageTypeID, Year, LastNumber) VALUES (@MessageTypeID, @Year, 1);

        DECLARE @Serial INT;
        SELECT @Serial = LastNumber FROM dbo.MessageNumberCounters WHERE MessageTypeID = @MessageTypeID AND Year = @Year;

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

        -- ---------- گیرنده ----------
        INSERT INTO dbo.MessageDetails
            (RowGuid, MessageID, FromUserID, ToUserID, MessageStatusID, CreateDate, CreateUser)
        VALUES
            (NEWID(), @NewMessageID, @SenderUserID, @ToUserID, @DefaultStatusID, GETDATE(), @CreateUser);

        -- ---------- اعلان ----------
        INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
        VALUES (@ToUserID, @NewMessageID, GETDATE(), 0);

        -- ---------- رونوشت خودکار برای مدیر واحد (اگر خودِ گیرنده مدیر واحد نباشد) ----------
        DECLARE @IsRecipientManager BIT = 0;
        SELECT @IsRecipientManager = 1
        FROM dbo.UserPositions UP
        JOIN dbo.Positions P ON P.PositionID = UP.PositionID
        WHERE UP.UserID = @ToUserID AND UP.IsActive = 1
          AND P.IsUnitManager = 1 AND P.IsActive = 1;

        IF @IsRecipientManager = 0
        BEGIN
            DECLARE @RecipientUnitID INT;
            SELECT TOP 1 @RecipientUnitID = UP.UnitID
            FROM dbo.UserPositions UP
            WHERE UP.UserID = @ToUserID AND UP.IsActive = 1
            ORDER BY UP.CreateDate DESC;

            DECLARE @ManagerUserID INT = NULL;
            IF @RecipientUnitID IS NOT NULL
            BEGIN
                SELECT TOP 1 @ManagerUserID = UP2.UserID
                FROM dbo.UserPositions UP2
                JOIN dbo.Positions P2 ON P2.PositionID = UP2.PositionID
                WHERE UP2.UnitID = @RecipientUnitID AND UP2.IsActive = 1
                  AND P2.IsUnitManager = 1 AND P2.IsActive = 1
                ORDER BY UP2.CreateDate;
            END

            IF @ManagerUserID IS NOT NULL AND @ManagerUserID <> @ToUserID AND @ManagerUserID <> @SenderUserID
            BEGIN
                INSERT INTO dbo.MessageCopies (RowGuid, MessageID, UserID, Description, CreateDate, CreateUser)
                VALUES (NEWID(), @NewMessageID, @ManagerUserID, N'رونوشت خودکار (مدیر واحد عضو پروژه)', GETDATE(), @CreateUser);

                INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
                VALUES (@ManagerUserID, @NewMessageID, GETDATE(), 0);
            END
        END

        -- ---------- اتصال به پروژه از طریق جدول واسط ----------
        INSERT INTO dbo.ProjectMessages
            (RowGuid, ProjectID, MessageID, SortOrder, Date_InsertFirst, UserID_InsertFirst)
        SELECT
            NEWID(), @ProjectID, @NewMessageID,
            ISNULL((SELECT MAX(SortOrder) FROM dbo.ProjectMessages WHERE ProjectID = @ProjectID), 0) + 1,
            SYSDATETIME(), @CreateUser;

        COMMIT;

        SET @Success = 1;
        SET @Message = N'وظیفه با موفقیت ایجاد شد. شماره: ' + @MessageNumber;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در ایجاد وظیفه: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message, @NewMessageID AS NewMessageID, @MessageNumber AS MessageNumber;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Wf_CreateTaskMessage
    @Subject       NVARCHAR(500),
    @MessageText   NVARCHAR(MAX)  = NULL,
    @msgPriorityID INT            = NULL,
    @DueDate       DATE           = NULL,
    @SenderUserID  INT,
    @AssigneesJson NVARCHAR(MAX),          -- [{ "userId": 5 }, ...]
    @CreateUser    INT,
    @RequireAssignees BIT = 1,       -- 0 = مسیرِ Deferred/CONDITION: بدونِ Assignee مجاز است (بدونِ MessageDetails/Notification)
    @CopyUserIDs     NVARCHAR(MAX)  = NULL,  -- رونوشت: شناسه‌هایِ کاربر با «,»
    @CopyDescription NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @TaskTypeID INT = (SELECT MessageTypeID FROM dbo.MessageTypes WHERE MessageTypeName = N'وظیفه' AND IsActive = 1);
    IF @TaskTypeID IS NULL
    BEGIN SELECT 0 AS Success, N'نوعِ پیامِ «وظیفه» یافت نشد.' AS Message, CAST(NULL AS INT) AS MessageID, N'' AS MessageNumber; RETURN; END

    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @SenderUserID)
    BEGIN SELECT 0 AS Success, N'فرستندهٔ وظیفه نامعتبر است.' AS Message, CAST(NULL AS INT) AS MessageID, N'' AS MessageNumber; RETURN; END

    IF NULLIF(LTRIM(RTRIM(@Subject)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'عنوانِ وظیفه الزامی است.' AS Message, CAST(NULL AS INT) AS MessageID, N'' AS MessageNumber; RETURN; END

    -- اولویت: در نبود/نامعتبری → پایین‌ترین اولویتِ فعال
    IF @msgPriorityID IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.msgPriorities WHERE msgPriorityID = @msgPriorityID AND IsActive = 1)
        SELECT TOP 1 @msgPriorityID = msgPriorityID FROM dbo.msgPriorities WHERE IsActive = 1 ORDER BY SortOrder ASC;

    DECLARE @DefaultStatusID INT = (SELECT MessageStatusID FROM dbo.MessageStatuses WHERE MessageStatusName = N'ارسال شده' AND IsActive = 1);
    IF @DefaultStatusID IS NULL SET @DefaultStatusID = (SELECT MIN(MessageStatusID) FROM dbo.MessageStatuses);

    DECLARE @Assignees TABLE (UserID INT PRIMARY KEY);
    IF ISJSON(@AssigneesJson) = 1
        INSERT INTO @Assignees (UserID)
        SELECT DISTINCT j.userId
        FROM OPENJSON(@AssigneesJson) WITH (userId INT N'$.userId') j
        WHERE j.userId IS NOT NULL
          AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID = j.userId AND u.IsActive = 1);

    IF @RequireAssignees = 1 AND NOT EXISTS (SELECT 1 FROM @Assignees)
    BEGIN SELECT 0 AS Success, N'هیچ انجام‌دهندهٔ معتبری برای این مرحله نیست.' AS Message, CAST(NULL AS INT) AS MessageID, N'' AS MessageNumber; RETURN; END

    -- رونوشت: یکتا، فقط کاربرِ فعال، بدونِ فرستنده (همان قواعدِ sp_InsertMessage)
    DECLARE @Copies TABLE (UserID INT PRIMARY KEY);
    IF NULLIF(@CopyUserIDs, N'') IS NOT NULL
        INSERT INTO @Copies (UserID)
        SELECT DISTINCT TRY_CAST(s.value AS INT)
        FROM STRING_SPLIT(@CopyUserIDs, N',') s
        WHERE TRY_CAST(s.value AS INT) IS NOT NULL
          AND TRY_CAST(s.value AS INT) <> @SenderUserID
          AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID = TRY_CAST(s.value AS INT) AND u.IsActive = 1);

    DECLARE @Year SMALLINT = dbo.fn_JalaliYear(GETDATE());
    DECLARE @Format NVARCHAR(100) = (SELECT NumberFormat FROM dbo.MessageTypes WHERE MessageTypeID = @TaskTypeID);
    IF NULLIF(@Format, N'') IS NULL SET @Format = N'MSG-{YEAR}-{SEQ:6}';

    DECLARE @MessageID INT, @MessageNumber NVARCHAR(100) = N'';

    BEGIN TRY
        BEGIN TRAN;

        INSERT INTO dbo.Messages (RowGuid, MessageTypeID, msgPriorityID, SenderUserID, Subject, MessageText, CreateDate, CreateUser, DueDate)
        VALUES (NEWID(), @TaskTypeID, @msgPriorityID, @SenderUserID, @Subject, @MessageText, GETDATE(), @CreateUser, @DueDate);
        SET @MessageID = SCOPE_IDENTITY();

        -- شماره‌گذاری — همان شمارندهٔ MessageNumberCounters و همان fn_FormatMessageNumber موجود
        MERGE dbo.MessageNumberCounters WITH (HOLDLOCK) AS T
        USING (VALUES (@TaskTypeID, @Year)) AS S (MessageTypeID, Year)
            ON T.MessageTypeID = S.MessageTypeID AND T.Year = S.Year
        WHEN MATCHED THEN UPDATE SET LastNumber = T.LastNumber + 1
        WHEN NOT MATCHED THEN INSERT (MessageTypeID, Year, LastNumber) VALUES (@TaskTypeID, @Year, 1);

        DECLARE @Serial INT = (SELECT LastNumber FROM dbo.MessageNumberCounters WHERE MessageTypeID = @TaskTypeID AND Year = @Year);
        SET @MessageNumber = dbo.fn_FormatMessageNumber(@Format, @Year, @Serial);
        UPDATE dbo.Messages SET MessageNumber = @MessageNumber WHERE MessageID = @MessageID;

        -- یک ردیفِ MessageDetails به‌ازای هر assignee (← همین باعثِ دیده‌شدن در کارتابلِ موجود می‌شود).
        -- در مسیرِ Deferred (@RequireAssignees=0 و @Assignees خالی)، عمداً هیچ ردیفی درج نمی‌شود —
        -- هنوز کسی نباید این Message را در کارتابلِ خودش ببیند؛ adoptStepTask() بعداً این کار را می‌کند.
        INSERT INTO dbo.MessageDetails (RowGuid, MessageID, FromUserID, ToUserID, MessageStatusID, CreateDate, CreateUser)
        SELECT NEWID(), @MessageID, @SenderUserID, a.UserID, @DefaultStatusID, GETDATE(), @CreateUser
        FROM @Assignees a;

        INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
        SELECT a.UserID, @MessageID, GETDATE(), 0 FROM @Assignees a;

        -- رونوشت‌ها (با توضیحات) + اعلان؛ اعلانِ تکراری برایِ کسی که همین حالا اعلانِ خوانده‌نشده دارد ساخته نمی‌شود.
        INSERT INTO dbo.MessageCopies (RowGuid, MessageID, UserID, Description, CreateDate, CreateUser)
        SELECT NEWID(), @MessageID, c.UserID, @CopyDescription, GETDATE(), @CreateUser
        FROM @Copies c;

        INSERT INTO dbo.UserNotifications (UserID, MessageID, CreateDate, IsRead)
        SELECT c.UserID, @MessageID, GETDATE(), 0
        FROM @Copies c
        WHERE NOT EXISTS (SELECT 1 FROM dbo.UserNotifications un WHERE un.UserID = c.UserID AND un.MessageID = @MessageID AND un.IsRead = 0);

        COMMIT;
        SELECT 1 AS Success, N'وظیفهٔ فرایند ایجاد شد. شماره: ' + @MessageNumber AS Message, @MessageID AS MessageID, @MessageNumber AS MessageNumber;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SELECT 0 AS Success, N'خطا در ایجاد وظیفهٔ فرایند: ' + ERROR_MESSAGE() AS Message, CAST(NULL AS INT) AS MessageID, N'' AS MessageNumber;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Wf_CreateDraftVersion
    @DefinitionID INT,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.WorkflowDefinitions WHERE DefinitionID = @DefinitionID)
    BEGIN SELECT 0 AS Success, N'فرایند یافت نشد.' AS Message; RETURN; END

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @VersionLock nvarchar(255) = CONCAT(N'Raga360:workflow-version:', @DefinitionID);
        DECLARE @LockResult int;
        EXEC @LockResult = sys.sp_getapplock
            @Resource = @VersionLock, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, 'Could not lock workflow version allocation.', 1;

        DECLARE @No INT = ISNULL((SELECT MAX(VersionNo) FROM dbo.WorkflowVersions WHERE DefinitionID = @DefinitionID), 0) + 1;

        INSERT INTO dbo.WorkflowVersions (DefinitionID, VersionNo, Status, Date_InsertFirst, UserID_InsertFirst)
        VALUES (@DefinitionID, @No, N'DRAFT', SYSDATETIME(), @UserID);
        DECLARE @NewVersionID int = CONVERT(int, SCOPE_IDENTITY());
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT 1 AS Success, N'نسخه‌ی پیش‌نویس ایجاد شد.' AS Message, @NewVersionID AS VersionID, @No AS VersionNo;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Wf_CloneVersion
    @SourceVersionID INT,
    @UserID          INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @DefinitionID INT;
    SELECT @DefinitionID = DefinitionID FROM dbo.WorkflowVersions WHERE VersionID = @SourceVersionID;
    IF @DefinitionID IS NULL
    BEGIN SELECT 0 AS Success, N'نسخه‌ی مبدأ یافت نشد.' AS Message; RETURN; END

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @VersionLock nvarchar(255) = CONCAT(N'Raga360:workflow-version:', @DefinitionID);
        DECLARE @LockResult int;
        EXEC @LockResult = sys.sp_getapplock
            @Resource = @VersionLock, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, 'Could not lock workflow version allocation.', 1;

        DECLARE @No INT = ISNULL((SELECT MAX(VersionNo) FROM dbo.WorkflowVersions WHERE DefinitionID = @DefinitionID), 0) + 1;

        INSERT INTO dbo.WorkflowVersions (DefinitionID, VersionNo, Status, ClonedFromVersionID, Date_InsertFirst, UserID_InsertFirst)
        VALUES (@DefinitionID, @No, N'DRAFT', @SourceVersionID, SYSDATETIME(), @UserID);
        DECLARE @NewVersionID INT = CAST(SCOPE_IDENTITY() AS INT);

        -- Steps  (نگاشت StepID قدیمی → جدید)
        DECLARE @Map TABLE (OldStepID INT PRIMARY KEY, NewStepID INT, Code NVARCHAR(64));

        MERGE dbo.WorkflowSteps AS T
        USING (SELECT * FROM dbo.WorkflowSteps WHERE VersionID = @SourceVersionID) AS S
            ON 1 = 0
        WHEN NOT MATCHED THEN
            INSERT (VersionID, Code, Name, StepType, AssignPolicy, RequiredApprovals, AllowForward, ForwardMax, AllowDelegation, SortOrder,
                    PositionX, PositionY, Description, DueDurationHours, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@NewVersionID, S.Code, S.Name, S.StepType, S.AssignPolicy, S.RequiredApprovals, S.AllowForward, S.ForwardMax, S.AllowDelegation, S.SortOrder,
                    S.PositionX, S.PositionY, S.Description, S.DueDurationHours, SYSDATETIME(), @UserID)
        OUTPUT S.StepID, INSERTED.StepID, INSERTED.Code INTO @Map (OldStepID, NewStepID, Code);

        -- Actions  (نگاشت ActionID قدیمی → جدید)
        DECLARE @AMap TABLE (OldActionID INT PRIMARY KEY, NewActionID INT);

        MERGE dbo.WorkflowStepActions AS T
        USING (SELECT a.*, m.NewStepID FROM dbo.WorkflowStepActions a JOIN @Map m ON m.OldStepID = a.StepID WHERE a.VersionID = @SourceVersionID) AS S
            ON 1 = 0
        WHEN NOT MATCHED THEN
            INSERT (VersionID, StepID, Code, Kind, Label, Icon, Style, RequiresComment, RequiresConfirm, ConfirmMessage, PermissionCode, SortOrder, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@NewVersionID, S.NewStepID, S.Code, S.Kind, S.Label, S.Icon, S.Style, S.RequiresComment, S.RequiresConfirm, S.ConfirmMessage, S.PermissionCode, S.SortOrder, SYSDATETIME(), @UserID)
        OUTPUT S.ActionID, INSERTED.ActionID INTO @AMap (OldActionID, NewActionID);

        -- Assignments
        INSERT INTO dbo.WorkflowStepAssignments (VersionID, StepID, AssigneeType, RefID, RefExpression, SortOrder, IsBackup, Date_InsertFirst, UserID_InsertFirst)
        SELECT @NewVersionID, m.NewStepID, a.AssigneeType, a.RefID, a.RefExpression, a.SortOrder, a.IsBackup, SYSDATETIME(), @UserID
        FROM dbo.WorkflowStepAssignments a
        JOIN @Map m ON m.OldStepID = a.StepID
        WHERE a.VersionID = @SourceVersionID;

        -- Transitions  (با نگاشت Step و Action)
        INSERT INTO dbo.WorkflowTransitions (VersionID, Code, FromStepID, ToStepID, TriggerActionID, Priority, IsDefault, Label, ConditionExpression, RuleJson, Date_InsertFirst, UserID_InsertFirst)
        SELECT @NewVersionID, tr.Code, fm.NewStepID, tm.NewStepID,
               am.NewActionID, tr.Priority, tr.IsDefault, tr.Label, tr.ConditionExpression, tr.RuleJson, SYSDATETIME(), @UserID
        FROM dbo.WorkflowTransitions tr
        JOIN @Map fm ON fm.OldStepID = tr.FromStepID
        JOIN @Map tm ON tm.OldStepID = tr.ToStepID
        LEFT JOIN @AMap am ON am.OldActionID = tr.TriggerActionID
        WHERE tr.VersionID = @SourceVersionID;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT 1 AS Success, N'نسخه‌ی جدید از روی نسخه‌ی قبلی ساخته شد.' AS Message, @NewVersionID AS VersionID, @No AS VersionNo;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_ForwardMessage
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
    DECLARE @Message NVARCHAR(500) = N'';
    DECLARE @ReferralStatusID INT;
    DECLARE @IsTask BIT = 0;
    DECLARE @LastToUserID INT;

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
        SELECT TOP 1 @LastToUserID = MD.ToUserID
        FROM dbo.MessageDetails MD
        WHERE MD.MessageID = @MessageID
        ORDER BY MD.CreateDate DESC, MD.MessageDetailID DESC;

        IF @LastToUserID IS NOT NULL AND @LastToUserID <> @FromUserID
        BEGIN
            ROLLBACK;
            SELECT 0 AS Success, N'فقط آخرین گیرنده وظیفه می‌تواند آن را ارجاع دهد.' AS Message;
            RETURN;
        END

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
        -- پچِ ۱۳۰: بقیهٔ طرف‌هایِ نامه هم از ارجاع باخبر می‌شوند
        EXEC dbo.sp_NotifyMessageParticipants @MessageID = @MessageID, @ExceptUserID = @FromUserID, @AlsoExceptUserID = @ToUserID;

        COMMIT;

        SET @Success = 1;
        SET @Message = N'وظیفه با موفقیت ارجاع شد.';
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در ارجاع وظیفه: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message;
END
GO
