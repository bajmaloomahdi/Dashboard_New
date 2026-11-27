-- Serialize MAX+1 allocation with the inserts that consume it.
/* ===================== CrmPartyTypes ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SavePartyType
    @PartyTypeID  INT           = NULL,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @PartyTypeID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SavePartyType';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode2 INT;
            SELECT @NextCode2 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmPartyTypes WHERE ISNUMERIC(Code) = 1;
            IF @NextCode2 < 101 SET @NextCode2 = 101;

            INSERT INTO dbo.CrmPartyTypes (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode2 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'نوع ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyTypeID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmPartyTypes WHERE PartyTypeID = @PartyTypeID)
        BEGIN SELECT 0 AS Success, N'نوع یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmPartyTypes
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PartyTypeID = @PartyTypeID;

        SELECT 1 AS Success, N'نوع ویرایش شد.' AS Message, @PartyTypeID AS PartyTypeID;
    END
END
GO

/* ===================== CrmActivities ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveActivity
    @ActivityID   INT           = NULL,
    @PartyTypeID  INT,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmPartyTypes WHERE PartyTypeID = @PartyTypeID)
    BEGIN SELECT 0 AS Success, N'نوعِ انتخاب‌شده معتبر نیست.' AS Message; RETURN; END
    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @ActivityID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveActivity';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode3 INT;
            SELECT @NextCode3 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmActivities WHERE ISNUMERIC(Code) = 1;
            IF @NextCode3 < 101 SET @NextCode3 = 101;

            INSERT INTO dbo.CrmActivities (PartyTypeID, Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@PartyTypeID, CAST(@NextCode3 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'فعالیت ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ActivityID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmActivities WHERE ActivityID = @ActivityID)
        BEGIN SELECT 0 AS Success, N'فعالیت یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmActivities
        SET PartyTypeID = @PartyTypeID, DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE ActivityID = @ActivityID;

        SELECT 1 AS Success, N'فعالیت ویرایش شد.' AS Message, @ActivityID AS ActivityID;
    END
END
GO

/* اعلانِ آزمایشی برایِ دستگاه‌هایِ خودِ کاربر (برایِ تستِ واقعی روی دستگاه). */
CREATE OR ALTER PROCEDURE dbo.sp_Push_EnqueueTest
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Now DATETIME2(0) = SYSDATETIME();
    BEGIN TRAN;
    DECLARE @QueueLock int;
    EXEC @QueueLock = sys.sp_getapplock @Resource = N'PushEnqueue', @LockMode = N'Exclusive', @LockOwner = N'Transaction', @LockTimeout = 30000;
    IF @QueueLock < 0 THROW 51000, 'Could not lock push enqueue.', 1;
    DECLARE @Next BIGINT = (SELECT ISNULL(MAX(SourceID), 0) + 1 FROM dbo.PushOutbox WHERE SourceType = 'TEST');
    DECLARE @HasSub BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.PushSubscriptions WHERE UserID = @UserID AND IsActive = 1) THEN 1 ELSE 0 END;
    INSERT INTO dbo.PushOutbox (SourceType, SourceID, SourceVersion, UserID, EventAt, Kind, TargetUrl, Tag, Status, CompletedAt)
    VALUES ('TEST', @Next, '19000101', @UserID, @Now, 'TEST', N'/dashboard', 'test-' + CAST(@Next AS VARCHAR(20)),
            CASE WHEN @HasSub = 1 THEN 'PENDING' ELSE 'SKIPPED_NO_SUBSCRIPTION' END, CASE WHEN @HasSub = 1 THEN NULL ELSE @Now END);
    DECLARE @ID BIGINT = SCOPE_IDENTITY();
    COMMIT;
    IF @HasSub = 0
    BEGIN SELECT 0 AS Success, N'هیچ دستگاهِ فعالی برایِ شما ثبت نشده است.' AS Message, @ID AS PushOutboxID; RETURN; END
    SELECT 1 AS Success, N'اعلانِ آزمایشی در صف قرار گرفت و تا حدودِ یک دقیقهٔ دیگر ارسال می‌شود.' AS Message, @ID AS PushOutboxID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveProductCategory
    @ProductCategoryID INT           = NULL,
    @ParentCategoryID  INT           = NULL,
    @DisplayName       NVARCHAR(200),
    @SortOrder         INT           = 0,
    @UserID            INT
AS
BEGIN
    SET NOCOUNT ON;

    SET @DisplayName = LTRIM(RTRIM(@DisplayName));
    IF NULLIF(@DisplayName, N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ دسته‌بندی الزامی است.' AS Message; RETURN; END

    DECLARE @CurrentParent INT, @Exists BIT = 0;
    IF @ProductCategoryID IS NOT NULL
    BEGIN
        SELECT @Exists = 1, @CurrentParent = ParentCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ProductCategoryID;
        IF @Exists = 0
        BEGIN SELECT 0 AS Success, N'دسته‌بندی یافت نشد.' AS Message; RETURN; END
    END

    IF @ParentCategoryID IS NOT NULL
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ParentCategoryID)
        BEGIN SELECT 0 AS Success, N'دستهٔ والد یافت نشد.' AS Message; RETURN; END

        -- والدِ جدید (در ایجاد یا تغییرِ والد) باید فعال باشد
        IF (@ProductCategoryID IS NULL OR ISNULL(@CurrentParent, 0) <> @ParentCategoryID)
           AND EXISTS (SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ParentCategoryID AND IsActive = 0)
        BEGIN SELECT 0 AS Success, N'زیرِ دستهٔ غیرفعال نمی‌توان دسته تعریف یا منتقل کرد.' AS Message; RETURN; END

        -- جلوگیری از حلقه: والدِ جدید نباید خودِ دسته یا یکی از زیرمجموعه‌هایش باشد
        IF @ProductCategoryID IS NOT NULL
        BEGIN
            ;WITH Sub AS (
                SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ProductCategoryID
                UNION ALL
                SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Sub s ON c.ParentCategoryID = s.ProductCategoryID
            )
            SELECT @Exists = 1 FROM Sub WHERE ProductCategoryID = @ParentCategoryID OPTION (MAXRECURSION 0);
            IF @@ROWCOUNT > 0
            BEGIN SELECT 0 AS Success, N'دسته را نمی‌توان زیرِ خودش یا یکی از زیرمجموعه‌هایش قرار داد.' AS Message; RETURN; END
        END
    END

    IF EXISTS (SELECT 1 FROM dbo.CrmProductCategories
               WHERE DisplayName = @DisplayName
                 AND ((ParentCategoryID IS NULL AND @ParentCategoryID IS NULL) OR ParentCategoryID = @ParentCategoryID)
                 AND ProductCategoryID <> ISNULL(@ProductCategoryID, 0))
    BEGIN SELECT 0 AS Success, N'دسته‌ای با این نام زیرِ همین والد وجود دارد.' AS Message; RETURN; END

    IF @ProductCategoryID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveProductCategory';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmProductCategories WHERE ISNUMERIC(Code) = 1;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmProductCategories (ParentCategoryID, Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@ParentCategoryID, CAST(@NextCode AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'دسته‌بندی ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ProductCategoryID;
    END
    ELSE
    BEGIN
        UPDATE dbo.CrmProductCategories
        SET ParentCategoryID = @ParentCategoryID, DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE ProductCategoryID = @ProductCategoryID;

        SELECT 1 AS Success, N'دسته‌بندی ویرایش شد.' AS Message, @ProductCategoryID AS ProductCategoryID;
    END
END
GO

/* ===================== CrmTitles ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveTitle
    @TitleID      INT           = NULL,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @TitleID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveTitle';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode4 INT;
            SELECT @NextCode4 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmTitles WHERE ISNUMERIC(Code) = 1;
            IF @NextCode4 < 101 SET @NextCode4 = 101;

            INSERT INTO dbo.CrmTitles (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode4 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'عنوان ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS TitleID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmTitles WHERE TitleID = @TitleID)
        BEGIN SELECT 0 AS Success, N'عنوان یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmTitles
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE TitleID = @TitleID;

        SELECT 1 AS Success, N'عنوان ویرایش شد.' AS Message, @TitleID AS TitleID;
    END
END
GO

/* ===================== CrmPositions ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SavePosition
    @PositionID   INT           = NULL,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @PositionID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SavePosition';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode5 INT;
            SELECT @NextCode5 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmPositions WHERE ISNUMERIC(Code) = 1;
            IF @NextCode5 < 101 SET @NextCode5 = 101;

            INSERT INTO dbo.CrmPositions (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode5 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'سمت ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PositionID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmPositions WHERE PositionID = @PositionID)
        BEGIN SELECT 0 AS Success, N'سمت یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmPositions
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE PositionID = @PositionID;

        SELECT 1 AS Success, N'سمت ویرایش شد.' AS Message, @PositionID AS PositionID;
    END
END
GO

/* ===================== CrmContactRoles ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveContactRole
    @ContactRoleID INT           = NULL,
    @DisplayName   NVARCHAR(200),
    @SortOrder     INT           = 0,
    @UserID        INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @ContactRoleID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveContactRole';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode6 INT;
            SELECT @NextCode6 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmContactRoles WHERE ISNUMERIC(Code) = 1;
            IF @NextCode6 < 101 SET @NextCode6 = 101;

            INSERT INTO dbo.CrmContactRoles (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode6 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'نقش ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ContactRoleID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmContactRoles WHERE ContactRoleID = @ContactRoleID)
        BEGIN SELECT 0 AS Success, N'نقش یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmContactRoles
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE ContactRoleID = @ContactRoleID;

        SELECT 1 AS Success, N'نقش ویرایش شد.' AS Message, @ContactRoleID AS ContactRoleID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_InsertMsgPriority
    @Name        NVARCHAR(100),
    @Description NVARCHAR(500) = NULL,
    @CreateUser  INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Success          BIT           = 0;
    DECLARE @Message          NVARCHAR(500) = N'';
    DECLARE @NewPriorityID    INT           = NULL;
    DECLARE @NewCode          INT           = NULL;
    DECLARE @NewSortOrder     INT           = NULL;

    BEGIN TRY
        -- ---------- اعتبارسنجی ----------
        IF NULLIF(@Name, N'') IS NULL
        BEGIN
            SELECT 0 AS Success, N'نام اولویت الزامی است.' AS Message,
                   NULL AS NewPriorityID, NULL AS NewCode, NULL AS NewSortOrder;
            RETURN;
        END

        BEGIN TRAN;
        DECLARE @PriorityLock int;
        EXEC @PriorityLock = sys.sp_getapplock @Resource = N'Raga360:allocate:sp_InsertMsgPriority',
            @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @PriorityLock < 0 THROW 51000, 'Could not lock priority allocation.', 1;

        IF EXISTS (SELECT 1 FROM dbo.msgPriorities
                   WHERE Name = @Name AND IsActive = 1)
        BEGIN
            COMMIT;
            SELECT 0 AS Success, N'اولویت با این نام قبلاً ثبت شده است.' AS Message,
                   NULL AS NewPriorityID, NULL AS NewCode, NULL AS NewSortOrder;
            RETURN;
        END


        -- ---------- کد خودکار (شروع از 101) ----------
        IF NOT EXISTS (SELECT 1 FROM dbo.CodeCounters WHERE EntityName = N'MsgPriority')
        BEGIN
            INSERT INTO dbo.CodeCounters (EntityName, LastNumber)
            SELECT N'MsgPriority',
                   CASE WHEN MAX(Code) >= 100 THEN MAX(Code) ELSE 100 END
            FROM dbo.msgPriorities;
        END

        MERGE dbo.CodeCounters WITH (HOLDLOCK) AS T
        USING (VALUES (N'MsgPriority')) AS S (EntityName)
            ON T.EntityName = S.EntityName
        WHEN MATCHED THEN
            UPDATE SET LastNumber = T.LastNumber + 1
        WHEN NOT MATCHED THEN
            INSERT (EntityName, LastNumber) VALUES (N'MsgPriority', 101);

        SELECT @NewCode = LastNumber
        FROM dbo.CodeCounters
        WHERE EntityName = N'MsgPriority';

        -- ---------- SortOrder خودکار (بعدی از بزرگترین موجود) ----------
        SELECT @NewSortOrder = ISNULL(MAX(SortOrder), 0) + 1
        FROM dbo.msgPriorities;

        -- ---------- ثبت ----------
        INSERT INTO dbo.msgPriorities
        (
            Code, Name, Description, SortOrder, IsActive,
            Date_InsertFirst, UserID_InsertFirst
        )
        VALUES
        (
            @NewCode, @Name, @Description, @NewSortOrder, 1,
            SYSDATETIME(), @CreateUser
        );

        SET @NewPriorityID = SCOPE_IDENTITY();
        COMMIT;

        SET @Success = 1;
        SET @Message = N'اولویت با موفقیت ایجاد شد.';
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Message = N'خطا در ایجاد اولویت: ' + ERROR_MESSAGE();
    END CATCH

    SELECT @Success AS Success, @Message AS Message,
           @NewPriorityID AS NewPriorityID, @NewCode AS NewCode, @NewSortOrder AS NewSortOrder;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_InsertMenu
    @ParentID INT = NULL,
    @MenuTitle NVARCHAR(200),
    @MenuKind NVARCHAR(50),        -- PAGE / FOLDER / REPORT
    @Url NVARCHAR(500) = NULL,
    @Icon NVARCHAR(100) = NULL,
    @SortOrder INT = NULL,
    @OpenInNewTab BIT = 0,
    @IsVisible BIT = 1,
    @IsHomeTab BIT = 0,            -- << جدید: نمایش به‌عنوان تب در صفحه اصلی
    @Description NVARCHAR(500) = NULL,
    @CreateUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- محاسبه Level خودکار بر اساس Parent
    DECLARE @Level INT = 1;
    IF @ParentID IS NOT NULL
    BEGIN
        SELECT @Level = ISNULL(Level, 0) + 1
        FROM Menu
        WHERE MenuID = @ParentID;

        -- چک کردن وجود Parent
        IF NOT EXISTS (SELECT 1 FROM Menu WHERE MenuID = @ParentID)
        BEGIN
            SELECT
                0 AS Success,
                'منوی والد یافت نشد' AS Message,
                NULL AS MenuID;
            RETURN;
        END
    END

    -- محاسبه کد بعدی (شروع از 101)
    DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AllocationSavepoint;
        DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_InsertMenu';
        DECLARE @AllocationLock int;
        EXEC @AllocationLock = sys.sp_getapplock
            @Resource = @AllocationResource, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

        DECLARE @NextCode INT;

        SELECT @NextCode = ISNULL(MAX(CAST(MenuCode AS INT)), 100) + 1
        FROM Menu
        WHERE ISNUMERIC(MenuCode) = 1;

        IF @NextCode < 101
            SET @NextCode = 101;

        -- محاسبه SortOrder خودکار اگر تعیین نشده
        IF @SortOrder IS NULL
        BEGIN
            SELECT @SortOrder = ISNULL(MAX(SortOrder), 0) + 1
            FROM Menu
            WHERE ISNULL(ParentID, 0) = ISNULL(@ParentID, 0);
        END

        -- درج منوی جدید
        INSERT INTO Menu (
            RowGuid,
            ParentID,
            MenuCode,
            MenuTitle,
            MenuKind,
            Url,
            Icon,
            Level,
            SortOrder,
            OpenInNewTab,
            IsVisible,
            IsHomeTab,
            Description,
            CreateDate,
            CreateUser,
            IsActive
        )
        VALUES (
            NEWID(),
            @ParentID,
            CAST(@NextCode AS NVARCHAR(50)),
            @MenuTitle,
            @MenuKind,
            @Url,
            @Icon,
            @Level,
            @SortOrder,
            @OpenInNewTab,
            @IsVisible,
            ISNULL(@IsHomeTab, 0),
            @Description,
            GETDATE(),
            @CreateUser,
            1
        );
        IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
        THROW;
    END CATCH;

    SELECT
        1 AS Success,
        'منو با موفقیت ایجاد شد' AS Message,
        SCOPE_IDENTITY() AS MenuID,
        @NextCode AS MenuCode;
END
GO

/* ===================== CrmContactTypes ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveContactType
    @ContactTypeID INT           = NULL,
    @DisplayName   NVARCHAR(200),
    @SortOrder     INT           = 0,
    @UserID        INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @ContactTypeID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveContactType';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode7 INT;
            SELECT @NextCode7 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmContactTypes WHERE ISNUMERIC(Code) = 1;
            IF @NextCode7 < 101 SET @NextCode7 = 101;

            INSERT INTO dbo.CrmContactTypes (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode7 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'نوعِ تماس ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ContactTypeID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmContactTypes WHERE ContactTypeID = @ContactTypeID)
        BEGIN SELECT 0 AS Success, N'نوعِ تماس یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmContactTypes
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE ContactTypeID = @ContactTypeID;

        SELECT 1 AS Success, N'نوعِ تماس ویرایش شد.' AS Message, @ContactTypeID AS ContactTypeID;
    END
END
GO

/* ===================== CrmAddressTitles ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveAddressTitle
    @AddressTitleID INT           = NULL,
    @DisplayName    NVARCHAR(200),
    @SortOrder      INT           = 0,
    @UserID         INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @AddressTitleID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveAddressTitle';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode8 INT;
            SELECT @NextCode8 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmAddressTitles WHERE ISNUMERIC(Code) = 1;
            IF @NextCode8 < 101 SET @NextCode8 = 101;

            INSERT INTO dbo.CrmAddressTitles (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode8 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'عنوانِ آدرس ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS AddressTitleID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmAddressTitles WHERE AddressTitleID = @AddressTitleID)
        BEGIN SELECT 0 AS Success, N'عنوانِ آدرس یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmAddressTitles
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE AddressTitleID = @AddressTitleID;

        SELECT 1 AS Success, N'عنوانِ آدرس ویرایش شد.' AS Message, @AddressTitleID AS AddressTitleID;
    END
END
GO

/* ===================== CrmProvinces ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveProvince
    @ProvinceID   INT           = NULL,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @ProvinceID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveProvince';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode9 INT;
            SELECT @NextCode9 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmProvinces WHERE ISNUMERIC(Code) = 1;
            IF @NextCode9 < 101 SET @NextCode9 = 101;

            INSERT INTO dbo.CrmProvinces (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode9 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'استان ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS ProvinceID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmProvinces WHERE ProvinceID = @ProvinceID)
        BEGIN SELECT 0 AS Success, N'استان یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmProvinces
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE ProvinceID = @ProvinceID;

        SELECT 1 AS Success, N'استان ویرایش شد.' AS Message, @ProvinceID AS ProvinceID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCity
    @CityID       INT           = NULL,
    @CountyID     INT,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT,
    @Population   INT           = NULL  -- جمعیتِ شهر (اختیاری)؛ جمعیتِ شهرستان/استان از جمعِ شهرها محاسبه می‌شود
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmCounties WHERE CountyID = @CountyID)
    BEGIN SELECT 0 AS Success, N'شهرستانِ انتخاب‌شده معتبر نیست.' AS Message; RETURN; END
    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END
    IF @Population < 0
    BEGIN SELECT 0 AS Success, N'جمعیت نمی‌تواند منفی باشد.' AS Message; RETURN; END

    IF @CityID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveCity';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmCities WHERE ISNUMERIC(Code) = 1;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmCities (CountyID, Code, DisplayName, SortOrder, Population, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@CountyID, CAST(@NextCode AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), @Population, 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'شهر ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS CityID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmCities WHERE CityID = @CityID)
        BEGIN SELECT 0 AS Success, N'شهر یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmCities
        SET CountyID = @CountyID, DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0), Population = @Population,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE CityID = @CityID;

        SELECT 1 AS Success, N'شهر ویرایش شد.' AS Message, @CityID AS CityID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCounty
    @CountyID     INT           = NULL,
    @ProvinceID   INT,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmProvinces WHERE ProvinceID = @ProvinceID)
    BEGIN SELECT 0 AS Success, N'استانِ انتخاب‌شده معتبر نیست.' AS Message; RETURN; END
    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @CountyID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveCounty';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmCounties WHERE ISNUMERIC(Code) = 1;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmCounties (ProvinceID, Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@ProvinceID, CAST(@NextCode AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'شهرستان ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS CountyID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmCounties WHERE CountyID = @CountyID)
        BEGIN SELECT 0 AS Success, N'شهرستان یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmCounties
        SET ProvinceID = @ProvinceID, DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE CountyID = @CountyID;

        SELECT 1 AS Success, N'شهرستان ویرایش شد.' AS Message, @CountyID AS CountyID;
    END
END
GO

/* ===================== CrmMunicipalZones ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveMunicipalZone
    @MunicipalZoneID INT           = NULL,
    @DisplayName     NVARCHAR(200),
    @SortOrder       INT           = 0,
    @UserID          INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @MunicipalZoneID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveMunicipalZone';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode12 INT;
            SELECT @NextCode12 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmMunicipalZones WHERE ISNUMERIC(Code) = 1;
            IF @NextCode12 < 101 SET @NextCode12 = 101;

            INSERT INTO dbo.CrmMunicipalZones (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode12 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'منطقهٔ شهرداری ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS MunicipalZoneID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmMunicipalZones WHERE MunicipalZoneID = @MunicipalZoneID)
        BEGIN SELECT 0 AS Success, N'منطقهٔ شهرداری یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmMunicipalZones
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE MunicipalZoneID = @MunicipalZoneID;

        SELECT 1 AS Success, N'منطقهٔ شهرداری ویرایش شد.' AS Message, @MunicipalZoneID AS MunicipalZoneID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveNeighborhood
    @NeighborhoodID INT           = NULL,
    @CityID         INT,
    @DisplayName    NVARCHAR(200),
    @SortOrder      INT           = 0,
    @UserID         INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmCities WHERE CityID = @CityID)
    BEGIN SELECT 0 AS Success, N'شهرِ انتخاب‌شده معتبر نیست.' AS Message; RETURN; END
    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @NeighborhoodID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveNeighborhood';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmNeighborhoods WHERE ISNUMERIC(Code) = 1;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmNeighborhoods (CityID, Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@CityID, CAST(@NextCode AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'محله ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS NeighborhoodID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmNeighborhoods WHERE NeighborhoodID = @NeighborhoodID)
        BEGIN SELECT 0 AS Success, N'محله یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmNeighborhoods
        SET CityID = @CityID, DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE NeighborhoodID = @NeighborhoodID;

        SELECT 1 AS Success, N'محله ویرایش شد.' AS Message, @NeighborhoodID AS NeighborhoodID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveInteractionType
    @InteractionTypeID INT           = NULL,
    @DisplayName        NVARCHAR(200),
    @SortOrder           INT           = 0,
    @UserID              INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @InteractionTypeID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveInteractionType';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmInteractionTypes WHERE ISNUMERIC(Code) = 1;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmInteractionTypes (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'نوعِ تعامل ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS InteractionTypeID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmInteractionTypes WHERE InteractionTypeID = @InteractionTypeID)
        BEGIN SELECT 0 AS Success, N'نوعِ تعامل یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmInteractionTypes
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE InteractionTypeID = @InteractionTypeID;

        SELECT 1 AS Success, N'نوعِ تعامل ویرایش شد.' AS Message, @InteractionTypeID AS InteractionTypeID;
    END
END
GO

-- 4) sp_Crm_AddPartyImage: پذیرشِ @Description اختیاری
CREATE OR ALTER PROCEDURE dbo.sp_Crm_AddPartyImage
    @PartyID       INT,
    @ImagePath     NVARCHAR(500),
    @ImageMimeType NVARCHAR(50),
    @Description   NVARCHAR(500) = NULL,
    @SortOrder     INT = NULL,
    @UserID        INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
    BEGIN SELECT 0 AS Success, N'طرف‌حساب یافت نشد.' AS Message; RETURN; END
    IF NULLIF(LTRIM(RTRIM(@ImagePath)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'مسیرِ تصویر نامعتبر است.' AS Message; RETURN; END

    DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AllocationSavepoint;
        DECLARE @AllocationResource nvarchar(255) = CONCAT(N'Raga360:allocate:sp_Crm_AddPartyImage:', @PartyID);
        DECLARE @AllocationLock int;
        EXEC @AllocationLock = sys.sp_getapplock
            @Resource = @AllocationResource, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

        IF @SortOrder IS NULL
            SELECT @SortOrder = ISNULL(MAX(SortOrder), 0) + 1 FROM dbo.CrmPartyImages WHERE PartyID = @PartyID AND IsActive = 1;

        INSERT INTO dbo.CrmPartyImages (PartyID, ImagePath, ImageMimeType, Description, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
        VALUES (@PartyID, @ImagePath, @ImageMimeType, NULLIF(LTRIM(RTRIM(@Description)), N''), @SortOrder, 1, SYSDATETIME(), @UserID);
        IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
        THROW;
    END CATCH;

    SELECT 1 AS Success, N'تصویر ثبت شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyImageID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_InsertUser
    @UserName NVARCHAR(100),
    @PasswordHash NVARCHAR(255),
    @FirstName NVARCHAR(100) = NULL,
    @LastName NVARCHAR(100) = NULL,
    @Email NVARCHAR(200) = NULL,
    @Mobile NVARCHAR(20) = NULL,
    @Description NVARCHAR(500) = NULL,
    @CreateUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AllocationSavepoint;
        DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_InsertUser';
        DECLARE @AllocationLock int;
        EXEC @AllocationLock = sys.sp_getapplock
            @Resource = @AllocationResource, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

        -- چک کردن تکراری نبودن UserName
        IF EXISTS (SELECT 1 FROM Users WHERE UserName = @UserName)
        BEGIN
            SELECT
                0 AS Success,
                'نام کاربری قبلاً ثبت شده است' AS Message,
                NULL AS UserID;
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- محاسبه کد بعدی (شروع از 101)
        DECLARE @NextCode INT;

        SELECT @NextCode = ISNULL(MAX(CAST(UserCode AS INT)), 100) + 1
        FROM Users
        WHERE ISNUMERIC(UserCode) = 1;

        IF @NextCode < 101
            SET @NextCode = 101;

        -- درج کاربر جدید
        INSERT INTO Users (
            RowGuid,
            UserCode,
            UserName,
            PasswordHash,
            FirstName,
            LastName,
            Email,
            Mobile,
            Description,
            FailedLoginCount,
            IsLocked,
            IsActive,
            CreateDate,
            CreateUser
        )
        VALUES (
            NEWID(),
            CAST(@NextCode AS NVARCHAR(50)),
            @UserName,
            @PasswordHash,
            @FirstName,
            @LastName,
            @Email,
            @Mobile,
            @Description,
            0,
            0,
            1,
            GETDATE(),
            @CreateUser
        );
        IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
        THROW;
    END CATCH;

    -- برگرداندن نتیجه موفق
    SELECT
        1 AS Success,
        'کاربر با موفقیت ایجاد شد' AS Message,
        SCOPE_IDENTITY() AS UserID,
        @NextCode AS UserCode;
END
GO

-- ساخت نسخه کامل
CREATE OR ALTER PROCEDURE dbo.sp_InsertRole
    @RoleName NVARCHAR(100),
    @Description NVARCHAR(500) = NULL,
    @CreateUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION AllocationSavepoint;
        DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_InsertRole';
        DECLARE @AllocationLock int;
        EXEC @AllocationLock = sys.sp_getapplock
            @Resource = @AllocationResource, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

        -- چک کردن تکراری نبودن نام نقش
        IF EXISTS (SELECT 1 FROM Roles WHERE RoleName = @RoleName)
        BEGIN
            SELECT
                0 AS Success,
                'نام نقش قبلاً ثبت شده است' AS Message,
                NULL AS RoleID,
                NULL AS RoleCode;
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
            RETURN;
        END

        -- محاسبه کد بعدی (شروع از 101)
        DECLARE @NextCode INT;

        SELECT @NextCode = ISNULL(MAX(CAST(RoleCode AS INT)), 100) + 1
        FROM Roles
        WHERE ISNUMERIC(RoleCode) = 1;

        IF @NextCode < 101
            SET @NextCode = 101;

        -- درج نقش جدید
        INSERT INTO Roles (
            RowGuid,
            RoleCode,
            RoleName,
            Description,
            CreateDate,
            CreateUser,
            IsActive
        )
        VALUES (
            NEWID(),
            CAST(@NextCode AS NVARCHAR(50)),
            @RoleName,
            @Description,
            GETDATE(),
            @CreateUser,
            1
        );
        IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
        THROW;
    END CATCH;

    -- برگرداندن نتیجه موفق
    SELECT
        1 AS Success,
        'نقش با موفقیت ایجاد شد' AS Message,
        SCOPE_IDENTITY() AS RoleID,
        @NextCode AS RoleCode;
END
GO

-- =============================================================
-- CRM Master Data: auto-generate Code starting at 101 (mirrors
-- sp_InsertMenu / sp_InsertUser / sp_InsertRole's existing pattern:
-- MAX(CAST(Code AS INT)) among numeric codes, +1, floored at 101).
-- Code becomes immutable after creation (not passed/updated).
-- =============================================================

/* ===================== CrmDepartments ===================== */
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveDepartment
    @DepartmentID INT           = NULL,
    @DisplayName  NVARCHAR(200),
    @SortOrder    INT           = 0,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @DepartmentID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveDepartment';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode1 INT;
            SELECT @NextCode1 = ISNULL(MAX(CAST(Code AS INT)), 100) + 1 FROM dbo.CrmDepartments WHERE ISNUMERIC(Code) = 1;
            IF @NextCode1 < 101 SET @NextCode1 = 101;

            INSERT INTO dbo.CrmDepartments (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode1 AS NVARCHAR(64)), @DisplayName, ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'دپارتمان ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS DepartmentID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmDepartments WHERE DepartmentID = @DepartmentID)
        BEGIN SELECT 0 AS Success, N'دپارتمان یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmDepartments
        SET DisplayName = @DisplayName, SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE DepartmentID = @DepartmentID;

        SELECT 1 AS Success, N'دپارتمان ویرایش شد.' AS Message, @DepartmentID AS DepartmentID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveOwnershipType
    @OwnershipTypeID INT           = NULL,
    @DisplayName     NVARCHAR(200),
    @SortOrder       INT           = 0,
    @UserID          INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NULLIF(LTRIM(RTRIM(@DisplayName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نامِ نمایشی الزامی است.' AS Message; RETURN; END

    IF @OwnershipTypeID IS NULL
    BEGIN
        DECLARE @OwnAllocationTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        BEGIN TRY
            IF @OwnAllocationTransaction = 1 BEGIN TRANSACTION;
            ELSE SAVE TRANSACTION AllocationSavepoint;
            DECLARE @AllocationResource nvarchar(255) = N'Raga360:allocate:sp_Crm_SaveOwnershipType';
            DECLARE @AllocationLock int;
            EXEC @AllocationLock = sys.sp_getapplock
                @Resource = @AllocationResource, @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @AllocationLock < 0 THROW 51000, 'Could not lock code or order allocation.', 1;

            DECLARE @NextCode INT;
            SELECT @NextCode = ISNULL(MAX(TRY_CAST(Code AS INT)), 100) + 1 FROM dbo.CrmOwnershipTypes;
            IF @NextCode < 101 SET @NextCode = 101;

            INSERT INTO dbo.CrmOwnershipTypes (Code, DisplayName, SortOrder, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (CAST(@NextCode AS NVARCHAR(64)), LTRIM(RTRIM(@DisplayName)), ISNULL(@SortOrder, 0), 1, SYSDATETIME(), @UserID);
            IF @OwnAllocationTransaction = 1 COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @OwnAllocationTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            ELSE IF XACT_STATE() = 1 ROLLBACK TRANSACTION AllocationSavepoint;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'نوعِ مالکیت ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS OwnershipTypeID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmOwnershipTypes WHERE OwnershipTypeID = @OwnershipTypeID)
        BEGIN SELECT 0 AS Success, N'نوعِ مالکیت یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmOwnershipTypes
        SET DisplayName = LTRIM(RTRIM(@DisplayName)), SortOrder = ISNULL(@SortOrder, 0),
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE OwnershipTypeID = @OwnershipTypeID;

        SELECT 1 AS Success, N'نوعِ مالکیت ویرایش شد.' AS Message, @OwnershipTypeID AS OwnershipTypeID;
    END
END
GO
