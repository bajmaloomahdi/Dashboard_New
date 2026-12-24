-- Patch 259: edit the CRM interaction relationship and synchronize dependent follow-ups.
GO
ALTER PROCEDURE dbo.sp_Crm_SaveInteraction
    @InteractionID      INT            = NULL,
    @InteractionTypeID  INT,
    @PartyID             INT            = NULL,
    @PersonID            INT            = NULL,
    @ProjectID            BIGINT         = NULL,
    @Subject              NVARCHAR(200),
    @Description          NVARCHAR(MAX)  = NULL,
    @Outcome              NVARCHAR(MAX)  = NULL,
    @InteractionDate      DATETIME2(0),
    @Status               NVARCHAR(20)   = NULL,
    @FollowUpOfID         INT            = NULL,
    @OwnerUserID          INT            = NULL,
    @UserID               INT,
    @RequestID           UNIQUEIDENTIFIER = NULL,
    @ExpectedVersion      DATETIME2(3) = NULL,
    @ProvidedFields       NVARCHAR(400) = NULL,
    @ProjectContractorCreate BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TypeCode NVARCHAR(64);
    SELECT @TypeCode = Code FROM dbo.CrmInteractionTypes WHERE InteractionTypeID = @InteractionTypeID AND IsActive = 1;
    IF @TypeCode IS NULL
    BEGIN SELECT 0 AS Success, N'نوعِ تعامل نامعتبر است.' AS Message; RETURN; END
    IF @PartyID IS NULL
    BEGIN SELECT 0 AS Success, N'انتخاب طرف‌حساب الزامی است.' AS Message; RETURN; END;
    IF @PersonID IS NULL AND ISNULL(@ProjectContractorCreate, 0) = 0
    BEGIN SELECT 0 AS Success, N'انتخاب فرد مرتبط الزامی است.' AS Message; RETURN; END;
    IF @ProvidedFields IS NOT NULL AND ISJSON(@ProvidedFields, ARRAY) <> 1
    BEGIN SELECT 0 AS Success, N'فهرست فیلدهای ویرایش معتبر نیست.' AS Message; RETURN; END;

    SET XACT_ABORT ON;
    DECLARE @OwnTransaction BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRANSACTION;

        DECLARE @PolicyLock INT;
        EXEC @PolicyLock = sys.sp_getapplock @Resource = N'Raga360:AccessPolicy', @LockMode = 'Shared',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @PolicyLock < 0 THROW 51640, N'بررسی دسترسی موقتاً در دسترس نیست.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
            THROW 51031, N'مجوز ذخیره تعامل وجود ندارد.', 1;
        IF @ProjectContractorCreate = 1
        BEGIN
            -- Existing project-only entry point: it cannot edit an interaction or assign a follow-up.
            IF @InteractionID IS NOT NULL OR @FollowUpOfID IS NOT NULL OR @ProjectID IS NULL
                OR NOT EXISTS (SELECT 1 FROM dbo.ProjectMembers WITH (HOLDLOCK)
                    WHERE ProjectID = @ProjectID AND UserID = @UserID AND IsActive = 1 AND IsResponsible = 1)
                THROW 51031, N'مجوز ثبت تعامل پیمانکار این پروژه وجود ندارد.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.ProjectContractors WITH (HOLDLOCK)
                WHERE ProjectID = @ProjectID AND PartyID = @PartyID AND IsActive = 1)
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
                  SELECT 0 AS Success, N'طرف‌حساب پیمانکار فعال این پروژه نیست.' AS Message; RETURN; END;
        END
        ELSE IF NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CRM_MANAGE_PARTIES'))
            THROW 51031, N'مجوز ذخیره تعامل وجود ندارد.', 1;

        -- Serialize changes to follow-up links before locking any interaction rows.
        IF @InteractionID IS NOT NULL OR @FollowUpOfID IS NOT NULL
        BEGIN
            DECLARE @FollowUpLock INT;
            EXEC @FollowUpLock = sys.sp_getapplock @Resource = N'Raga360:CrmInteractionFollowUps', @LockMode = 'Exclusive',
                @LockOwner = 'Transaction', @LockTimeout = 10000;
            IF @FollowUpLock < 0 THROW 51000, N'ویرایش ارتباط تعامل در حال انجام است. دوباره تلاش کنید.', 1;
        END;

        DECLARE @CurTypeID INT, @CurParty INT, @CurPerson INT, @CurFollowUp INT, @CurrentVersion DATETIME2(3);
        IF @InteractionID IS NOT NULL
        BEGIN
            SELECT @CurTypeID = InteractionTypeID, @CurParty = PartyID, @CurPerson = PersonID, @CurFollowUp = FollowUpOfID,
                   @CurrentVersion = COALESCE(Date_LastUpdate, Date_InsertFirst),
                   @Subject = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'subject') THEN Subject ELSE @Subject END,
                   @InteractionDate = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'interactionDate') THEN InteractionDate ELSE @InteractionDate END,
                   @ProjectID = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'projectId') THEN ProjectID ELSE @ProjectID END,
                   @Description = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'description') THEN Description ELSE @Description END,
                   @Outcome = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'outcome') THEN Outcome ELSE @Outcome END,
                   @FollowUpOfID = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'followUpOfId') THEN FollowUpOfID ELSE @FollowUpOfID END,
                   @OwnerUserID = CASE WHEN @ProvidedFields IS NOT NULL AND NOT EXISTS
                       (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'ownerUserId') THEN OwnerUserID ELSE @OwnerUserID END
            FROM dbo.CrmInteractions WITH (UPDLOCK) WHERE InteractionID = @InteractionID;

            IF @CurTypeID IS NULL
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'تعامل یافت نشد.' AS Message; RETURN; END;
            IF @CurTypeID <> @InteractionTypeID
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'نوع تعامل پس از ثبت قابل تغییر نیست.' AS Message; RETURN; END;
            IF (@ExpectedVersion IS NOT NULL AND @CurrentVersion <> @ExpectedVersion)
              OR (@ExpectedVersion IS NULL AND
                  (ISNULL(@CurParty, 0) <> @PartyID OR ISNULL(@CurPerson, 0) <> @PersonID
                   OR ISNULL(@CurFollowUp, 0) <> ISNULL(@FollowUpOfID, 0)))
            BEGIN
                IF @OwnTransaction = 1 COMMIT TRANSACTION;
                SELECT 0 AS Success, N'برای تغییر ارتباط، اطلاعات تعامل را تازه‌سازی کنید.' AS Message;
                RETURN;
            END;
        END;

        IF NULLIF(LTRIM(RTRIM(@Subject)), N'') IS NULL
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
              SELECT 0 AS Success, N'موضوع الزامی است.' AS Message; RETURN; END;
        IF @InteractionDate IS NULL
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
              SELECT 0 AS Success, N'تاریخ و ساعت الزامی است.' AS Message; RETURN; END;

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
           OR (@PersonID IS NOT NULL AND NOT EXISTS (
               SELECT 1 FROM dbo.CrmPartyPersonRelations WITH (HOLDLOCK)
               WHERE PartyID = @PartyID AND PersonID = @PersonID AND IsActive = 1))
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
              SELECT 0 AS Success, N'فرد انتخاب‌شده با طرف‌حساب ارتباط فعال ندارد.' AS Message; RETURN; END;

        IF @ProjectID IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.Projects WITH (HOLDLOCK) WHERE ProjectID = @ProjectID AND OwnerPartyID = @PartyID)
           AND NOT EXISTS (SELECT 1 FROM dbo.ProjectContractors WITH (HOLDLOCK)
               WHERE ProjectID = @ProjectID AND PartyID = @PartyID AND IsActive = 1)
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
              SELECT 0 AS Success, N'طرف‌حساب مالک یا پیمانکار فعال پروژه انتخاب‌شده نیست.' AS Message; RETURN; END;

        IF @FollowUpOfID IS NOT NULL AND (
            @TypeCode <> N'FOLLOWUP' OR @FollowUpOfID = @InteractionID OR NOT EXISTS (
                SELECT 1 FROM dbo.CrmInteractions WHERE InteractionID = @FollowUpOfID
                    AND (PartyID = @PartyID OR (PartyID IS NULL AND PersonID = @PersonID))
            ))
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
              SELECT 0 AS Success, N'تعامل مبدأ پیگیری با انتخاب جدید سازگار نیست.' AS Message; RETURN; END;

        IF @InteractionID IS NULL OR @ProvidedFields IS NULL
           OR EXISTS (SELECT 1 FROM OPENJSON(@ProvidedFields) WHERE value = N'ownerUserId')
            SET @OwnerUserID = ISNULL(@OwnerUserID, @UserID);
        IF @OwnerUserID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @OwnerUserID)
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
              SELECT 0 AS Success, N'مسئول انتخاب‌شده معتبر نیست.' AS Message; RETURN; END;

        DECLARE @FollowUps TABLE (InteractionID INT PRIMARY KEY, PersonID INT NULL);
        DECLARE @ScopeChanged BIT = CASE WHEN @InteractionID IS NOT NULL
           AND (ISNULL(@CurParty, 0) <> @PartyID OR ISNULL(@CurPerson, 0) <> @PersonID) THEN 1 ELSE 0 END;
        IF @InteractionID IS NOT NULL AND (@ScopeChanged = 1 OR ISNULL(@CurFollowUp, 0) <> ISNULL(@FollowUpOfID, 0))
        BEGIN
            -- Walk the existing descendants without revisiting a row, including legacy trees.
            INSERT @FollowUps VALUES (@InteractionID, @PersonID);
            WHILE 1 = 1
            BEGIN
                INSERT @FollowUps
                SELECT i.InteractionID, CASE WHEN i.PersonID IS NULL OR i.PersonID = @CurPerson THEN @PersonID ELSE i.PersonID END
                FROM dbo.CrmInteractions i
                JOIN @FollowUps f ON f.InteractionID = i.FollowUpOfID
                WHERE NOT EXISTS (SELECT 1 FROM @FollowUps existing WHERE existing.InteractionID = i.InteractionID);
                IF @@ROWCOUNT = 0 BREAK;
            END;
            IF EXISTS (SELECT 1 FROM @FollowUps WHERE InteractionID = @FollowUpOfID)
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
                  SELECT 0 AS Success, N'انتخاب مبدأ، زنجیره پیگیری را دوری می‌کند.' AS Message; RETURN; END;
            DELETE FROM @FollowUps WHERE InteractionID = @InteractionID;

            IF @ScopeChanged = 1 AND EXISTS (
                SELECT 1 FROM @FollowUps f
                JOIN dbo.CrmInteractions i ON i.InteractionID = f.InteractionID
                WHERE NOT EXISTS (SELECT 1 FROM dbo.CrmPartyPersonRelations r WITH (HOLDLOCK)
                        WHERE r.PartyID = @PartyID AND r.PersonID = f.PersonID AND r.IsActive = 1)
                   OR (i.ProjectID IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM dbo.Projects p WITH (HOLDLOCK) WHERE p.ProjectID = i.ProjectID AND p.OwnerPartyID = @PartyID)
                       AND NOT EXISTS (SELECT 1 FROM dbo.ProjectContractors pc WITH (HOLDLOCK)
                            WHERE pc.ProjectID = i.ProjectID AND pc.PartyID = @PartyID AND pc.IsActive = 1))
            )
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION;
                  SELECT 0 AS Success, N'طرف‌حساب جدید با فرد یا پروژه یکی از پیگیری‌ها سازگار نیست.' AS Message; RETURN; END;
        END;


        IF @InteractionID IS NULL
        BEGIN
            IF @RequestID IS NOT NULL
            BEGIN
                DECLARE @LockResult INT, @ReplayID INT,
                    @Resource NVARCHAR(255) = CONCAT(N'crm-interaction:', @UserID, N':', @RequestID);
                EXEC @LockResult = sys.sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive',
                    @LockOwner = 'Transaction', @LockTimeout = 10000;
                IF @LockResult < 0 THROW 51000, N'ثبت پیگیری در حال انجام است. دوباره تلاش کنید.', 1;
                SELECT @ReplayID = InteractionID FROM dbo.CrmInteractions
                WHERE UserID_InsertFirst = @UserID AND CalendarRequestID = @RequestID
                    AND CalendarRequestID IS NOT NULL;
                IF @ReplayID IS NOT NULL
                BEGIN
                    IF @OwnTransaction = 1 COMMIT TRANSACTION;
                    SELECT 1 AS Success, N'تعامل قبلاً ثبت شده است.' AS Message, @ReplayID AS InteractionID;
                    RETURN;
                END;
            END;

            IF @TypeCode = N'NOTE'
            BEGIN
                IF @Status IS NOT NULL AND @Status <> N'DONE'
                BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'یادداشت همیشه «انجام‌شده» ثبت می‌شود.' AS Message; RETURN; END
                SET @Status = N'DONE';
            END
            ELSE IF @TypeCode = N'FOLLOWUP'
            BEGIN
                IF @Status IS NOT NULL AND @Status <> N'PLANNED'
                BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'پیگیری هنگامِ ثبت باید «برنامه‌ریزی‌شده» باشد.' AS Message; RETURN; END
                SET @Status = N'PLANNED';
            END
            ELSE
            BEGIN
                SET @Status = ISNULL(@Status, N'DONE');
                IF @Status NOT IN (N'PLANNED', N'DONE')
                BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'تماس/جلسه هنگامِ ثبت فقط می‌تواند «برنامه‌ریزی‌شده» یا «انجام‌شده» باشد.' AS Message; RETURN; END
            END

            INSERT INTO dbo.CrmInteractions (InteractionType, InteractionTypeID, PartyID, PersonID, ProjectID, Subject, Description, Outcome, InteractionDate,
                                             Status, FollowUpOfID, OwnerUserID, IsActive, Date_InsertFirst, UserID_InsertFirst, CalendarRequestID)
            VALUES (@TypeCode, @InteractionTypeID, @PartyID, @PersonID, @ProjectID, @Subject, @Description, @Outcome, @InteractionDate,
                    @Status, @FollowUpOfID, @OwnerUserID, 1, SYSDATETIME(), @UserID, @RequestID);

            SET @InteractionID = CONVERT(INT, SCOPE_IDENTITY());
            EXEC dbo.sp_Crm_SyncFollowUpCalendar @InteractionID, @UserID;
            IF @OwnTransaction = 1 COMMIT TRANSACTION;
            SELECT 1 AS Success, N'تعامل ثبت شد.' AS Message, @InteractionID AS InteractionID;
        END
        ELSE
        BEGIN
            UPDATE dbo.CrmInteractions
            SET PartyID = @PartyID, PersonID = @PersonID, ProjectID = @ProjectID, Subject = @Subject, Description = @Description, Outcome = @Outcome,
                InteractionDate = @InteractionDate, FollowUpOfID = @FollowUpOfID, OwnerUserID = @OwnerUserID,
                Date_LastUpdate = CASE WHEN CAST(SYSDATETIME() AS DATETIME2(3)) <= @CurrentVersion
                                       THEN DATEADD(MILLISECOND, 1, @CurrentVersion) ELSE SYSDATETIME() END,
                UserID_LastUpdate = @UserID
            WHERE InteractionID = @InteractionID;

            IF @ScopeChanged = 1
            BEGIN
                UPDATE i
                SET PartyID = @PartyID, PersonID = f.PersonID, UserID_LastUpdate = @UserID,
                    Date_LastUpdate = CASE WHEN CAST(SYSDATETIME() AS DATETIME2(3)) <= COALESCE(i.Date_LastUpdate, i.Date_InsertFirst)
                        THEN DATEADD(MILLISECOND, 1, COALESCE(i.Date_LastUpdate, i.Date_InsertFirst)) ELSE SYSDATETIME() END
                FROM dbo.CrmInteractions i
                JOIN @FollowUps f ON f.InteractionID = i.InteractionID
                WHERE ISNULL(i.PartyID, 0) <> @PartyID OR ISNULL(i.PersonID, 0) <> f.PersonID;

                DECLARE @SyncID INT;
                SELECT @SyncID = MIN(InteractionID) FROM @FollowUps;
                WHILE @SyncID IS NOT NULL
                BEGIN
                    EXEC dbo.sp_Crm_SyncFollowUpCalendar @SyncID, @UserID;
                    SELECT @SyncID = MIN(InteractionID) FROM @FollowUps WHERE InteractionID > @SyncID;
                END;
            END;

            EXEC dbo.sp_Crm_SyncFollowUpCalendar @InteractionID, @UserID;
            IF @OwnTransaction = 1 COMMIT TRANSACTION;
            SELECT 1 AS Success, N'تعامل ویرایش شد.' AS Message, @InteractionID AS InteractionID;
        END
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
