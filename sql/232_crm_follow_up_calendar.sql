-- CRM follow-up calendar integration. Depends on CRM interactions, calendar privacy,
-- calendar links and reminder claims (including patches 171, 203 and 208).
-- Existing rows are not backfilled. The patch runner owns the transaction.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
GO
IF OBJECT_ID('dbo.CrmInteractions', 'U') IS NULL
   OR OBJECT_ID('dbo.CalendarEventLinks', 'U') IS NULL
   OR OBJECT_ID('dbo.CK_CalendarEventLinks_Type', 'C') IS NULL
   OR COL_LENGTH('dbo.Reminders', 'PopupLockedUntil') IS NULL
   OR NOT EXISTS (
       SELECT 1 FROM sys.indexes
       WHERE object_id = OBJECT_ID('dbo.Reminders')
         AND name = 'IX_Reminders_EntityType_EntityID' AND is_disabled = 0
   )
    THROW 51000, 'Install the CRM, calendar links, and reminder claim prerequisites before patch 232.', 1;
GO
IF COL_LENGTH('dbo.CrmInteractions', 'CalendarRequestID') IS NULL
    ALTER TABLE dbo.CrmInteractions ADD CalendarRequestID UNIQUEIDENTIFIER NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.CrmInteractions') AND name = 'UX_CrmInteractions_CalendarRequest')
    CREATE UNIQUE INDEX UX_CrmInteractions_CalendarRequest ON dbo.CrmInteractions (UserID_InsertFirst, CalendarRequestID)
        WHERE CalendarRequestID IS NOT NULL;
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE object_id = OBJECT_ID('dbo.CK_CalendarEventLinks_Type') AND definition NOT LIKE '%CRM_INTERACTION%')
BEGIN
    ALTER TABLE dbo.CalendarEventLinks DROP CONSTRAINT CK_CalendarEventLinks_Type;
    ALTER TABLE dbo.CalendarEventLinks WITH CHECK ADD CONSTRAINT CK_CalendarEventLinks_Type
        CHECK (LinkType IN ('PARTY', 'PERSON', 'PROJECT', 'MESSAGE', 'CRM_INTERACTION'));
END;
IF COL_LENGTH('dbo.CalendarEventLinks', 'CrmInteractionID') IS NULL
    ALTER TABLE dbo.CalendarEventLinks ADD CrmInteractionID INT NULL;
GO
IF OBJECT_ID('dbo.FK_CalendarEventLinks_CrmInteraction', 'F') IS NULL
    ALTER TABLE dbo.CalendarEventLinks WITH CHECK ADD CONSTRAINT FK_CalendarEventLinks_CrmInteraction
        FOREIGN KEY (CrmInteractionID) REFERENCES dbo.CrmInteractions (InteractionID);
IF OBJECT_ID('dbo.CK_CalendarEventLinks_CrmInteraction', 'C') IS NULL
    ALTER TABLE dbo.CalendarEventLinks WITH CHECK ADD CONSTRAINT CK_CalendarEventLinks_CrmInteraction CHECK (
        (LinkType = 'CRM_INTERACTION' AND CrmInteractionID IS NOT NULL AND CrmInteractionID = EntityID)
        OR (LinkType <> 'CRM_INTERACTION' AND CrmInteractionID IS NULL)
    );
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.CalendarEventLinks') AND name = 'UX_CalendarEventLinks_CrmInteraction')
    CREATE UNIQUE INDEX UX_CalendarEventLinks_CrmInteraction ON dbo.CalendarEventLinks (CrmInteractionID)
        INCLUDE (EventID) WHERE CrmInteractionID IS NOT NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SyncFollowUpCalendar
    @InteractionID INT,
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT = 0 THROW 51000, N'همگام‌سازی پیگیری به تراکنش نیاز دارد.', 1;

    DECLARE @Owner INT, @Start DATETIME2(0), @End DATETIME2(0), @Title NVARCHAR(250),
            @Description NVARCHAR(MAX), @Status NVARCHAR(20), @Active BIT, @EventID BIGINT;
    SELECT @Owner = i.OwnerUserID, @Start = i.InteractionDate, @Status = i.Status, @Active = i.IsActive,
           @Title = CONCAT(LEFT(i.Subject, 152), N' — ', LEFT(COALESCE(NULLIF(LTRIM(RTRIM(p.TradeName)), N''), p.OfficialName), 95)),
           @Description = i.Description
    FROM dbo.CrmInteractions i
    JOIN dbo.CrmParties p ON p.PartyID = i.PartyID
    WHERE i.InteractionID = @InteractionID AND i.InteractionType = N'FOLLOWUP';
    IF @Status IS NULL RETURN;

    SELECT @EventID = EventID FROM dbo.CalendarEventLinks
    WHERE CrmInteractionID = @InteractionID AND CrmInteractionID IS NOT NULL;
    DECLARE @Schedule BIT = CASE WHEN @Active = 1 AND @Status = N'PLANNED' AND @Start > SYSDATETIME() THEN 1 ELSE 0 END;
    IF @EventID IS NULL AND @Schedule = 0 RETURN;

    IF @Schedule = 1 AND (
        NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @Owner AND IsActive = 1)
        OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@Owner, N'CRM_VIEW'))
        OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@Owner, N'CALENDAR_VIEW'))
    )
        THROW 51061, N'مسئول پیگیری باید فعال و دارای مجوز مشاهده طرف‌حساب و تقویم باشد.', 1;

    -- The calendar reminder reader accepts reminders through the end of the event.
    SET @End = DATEADD(MINUTE, 30, @Start);
    DECLARE @EventStatus NVARCHAR(20) = CASE
        WHEN @Active = 0 OR @Status = N'CANCELED' THEN N'CANCELLED'
        WHEN @Status = N'DONE' THEN N'DONE'
        WHEN @Schedule = 1 THEN N'CONFIRMED'
        ELSE NULL END;

    DECLARE @NewEvent BIT = CASE WHEN @EventID IS NULL THEN 1 ELSE 0 END;
    IF @NewEvent = 1
    BEGIN
        INSERT dbo.CalendarEvents (Title, Description, StartDateTime, EndDateTime, Status,
                                   CreatedByUserID, OwnerUserID, IsPrivate, UserID_InsertFirst)
        VALUES (@Title, @Description, @Start, @End, @EventStatus, @Owner, @Owner, 1, @UserID);
        SET @EventID = CONVERT(BIGINT, SCOPE_IDENTITY());
        INSERT dbo.CalendarEventLinks (EventID, LinkType, EntityID, CrmInteractionID, UserID_InsertFirst)
        VALUES (@EventID, 'CRM_INTERACTION', @InteractionID, @InteractionID, @UserID);
    END
    ELSE
    BEGIN
        UPDATE dbo.CalendarEvents
        SET Title = @Title, Description = @Description, StartDateTime = @Start, EndDateTime = @End,
            Status = COALESCE(@EventStatus, Status), IsActive = 1, IsPrivate = 1,
            CreatedByUserID = @Owner, OwnerUserID = @Owner,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE EventID = @EventID;

        UPDATE dbo.CalendarEventAttendees
        SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        WHERE EventID = @EventID AND IsActive = 1 AND UserID <> @Owner;
    END;

    IF @NewEvent = 0
    BEGIN
        -- Preserve the delivery state when the title or description alone changes.
        IF @Schedule = 1 AND EXISTS (
            SELECT 1 FROM dbo.Reminders WITH (INDEX(IX_Reminders_EntityType_EntityID))
            WHERE EntityType = N'CALENDAR_EVENT' AND EntityID = @EventID
              AND UserID = @Owner AND IsActive = 1 AND RemindAt = @Start AND OffsetMinutes = 0
        ) RETURN;

        UPDATE r
        SET IsActive = 0, SnoozedUntil = NULL, PopupOwner = NULL, PopupDueAt = NULL, PopupLockedUntil = NULL,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
        FROM dbo.Reminders r WITH (INDEX(IX_Reminders_EntityType_EntityID))
        WHERE r.EntityType = N'CALENDAR_EVENT' AND r.EntityID = @EventID AND r.IsActive = 1;
    END;

    -- A new identity invalidates any queued delivery for the superseded schedule.
    IF @Schedule = 1
        INSERT dbo.Reminders (EntityType, EntityID, UserID, OffsetMinutes, RemindAt, CreatedByUserID, UserID_InsertFirst)
        VALUES (N'CALENDAR_EVENT', @EventID, @Owner, 0, @Start, @UserID, @UserID);
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveInteraction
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
    @ExpectedVersion     DATETIME2(3) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TypeCode NVARCHAR(64);
    SELECT @TypeCode = Code FROM dbo.CrmInteractionTypes WHERE InteractionTypeID = @InteractionTypeID AND IsActive = 1;
    IF @TypeCode IS NULL
    BEGIN SELECT 0 AS Success, N'نوعِ تعامل نامعتبر است.' AS Message; RETURN; END
    -- مالکِ تعامل: طرف‌حساب (با مخاطبِ اختیاری از مخاطبینِ مرتبطش) یا مستقیماً یک مخاطب (بدونِ طرف‌حساب)
    IF @PartyID IS NULL AND @PersonID IS NULL
    BEGIN SELECT 0 AS Success, N'طرف‌حساب یا فردِ مرتبطِ تعامل باید مشخص باشد.' AS Message; RETURN; END
    IF @PartyID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
    BEGIN SELECT 0 AS Success, N'طرف‌حسابِ مربوطه یافت نشد.' AS Message; RETURN; END
    IF @PartyID IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPersons WHERE PersonID = @PersonID)
    BEGIN SELECT 0 AS Success, N'فردِ مرتبطِ مربوطه یافت نشد.' AS Message; RETURN; END
    IF @PartyID IS NULL AND @ProjectID IS NOT NULL
    BEGIN SELECT 0 AS Success, N'ارتباط با پروژه فقط برایِ تعاملِ یک طرف‌حساب ممکن است.' AS Message; RETURN; END
    IF NULLIF(LTRIM(RTRIM(@Subject)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'موضوع الزامی است.' AS Message; RETURN; END
    IF @InteractionDate IS NULL
    BEGIN SELECT 0 AS Success, N'تاریخ و ساعت الزامی است.' AS Message; RETURN; END

    -- ارتباطِ اختیاریِ Project: اگر ارسال شد، Backend مستقل از Frontend بررسی می‌کند که این
    -- طرف‌حساب مالک یا پیمانکار فعال پروژه باشد (دفاع در برابرِ دستکاریِ Request).
    IF @ProjectID IS NOT NULL
    BEGIN
        IF NOT EXISTS (
            SELECT 1 FROM dbo.Projects WHERE ProjectID = @ProjectID AND OwnerPartyID = @PartyID)
        AND NOT EXISTS (
            SELECT 1 FROM dbo.ProjectContractors
            WHERE ProjectID = @ProjectID AND PartyID = @PartyID AND IsActive = 1)
        BEGIN SELECT 0 AS Success, N'این طرف‌حساب مالک یا پیمانکار فعال پروژهٔ انتخاب‌شده نیست.' AS Message; RETURN; END
    END

    IF @PartyID IS NOT NULL AND @PersonID IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PartyID = @PartyID AND PersonID = @PersonID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'فردِ مرتبطِ انتخاب‌شده با این طرف‌حساب رابطهٔ فعال ندارد.' AS Message; RETURN; END

    IF @FollowUpOfID IS NOT NULL
    BEGIN
        IF @TypeCode <> N'FOLLOWUP'
        BEGIN SELECT 0 AS Success, N'فقط «پیگیری» می‌تواند به تعاملِ دیگری ارجاع داشته باشد.' AS Message; RETURN; END
        IF @FollowUpOfID = ISNULL(@InteractionID, 0)
        BEGIN SELECT 0 AS Success, N'یک تعامل نمی‌تواند پیگیریِ خودش باشد.' AS Message; RETURN; END
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmInteractions WHERE InteractionID = @FollowUpOfID
                         AND ((@PartyID IS NOT NULL AND PartyID = @PartyID)
                              OR (@PartyID IS NULL AND PartyID IS NULL AND PersonID = @PersonID)))
        BEGIN SELECT 0 AS Success, N'تعاملِ مبدأِ پیگیری در همین طرف‌حساب/فرد مرتبط یافت نشد.' AS Message; RETURN; END
    END

    SET @OwnerUserID = ISNULL(@OwnerUserID, @UserID);
    IF @OwnerUserID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @OwnerUserID)
    BEGIN SELECT 0 AS Success, N'مسئولِ انتخاب‌شده معتبر نیست.' AS Message; RETURN; END

    SET XACT_ABORT ON;
    DECLARE @OwnTransaction BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRANSACTION;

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
            DECLARE @CurTypeID INT, @CurParty INT, @CurPerson INT, @CurrentVersion DATETIME2(3);
            SELECT @CurTypeID = InteractionTypeID, @CurParty = PartyID, @CurPerson = PersonID,
                   @CurrentVersion = COALESCE(Date_LastUpdate, Date_InsertFirst) FROM dbo.CrmInteractions WITH (UPDLOCK) WHERE InteractionID = @InteractionID;
            IF @CurTypeID IS NULL
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'تعامل یافت نشد.' AS Message; RETURN; END
            IF @CurTypeID <> @InteractionTypeID OR ISNULL(@CurParty, 0) <> ISNULL(@PartyID, 0)
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'نوع و طرف‌حسابِ تعامل پس از ثبت قابلِ‌تغییر نیست.' AS Message; RETURN; END
            IF @CurParty IS NULL AND ISNULL(@CurPerson, 0) <> ISNULL(@PersonID, 0)
            BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'فردِ مرتبطِ تعاملی که بدونِ طرف‌حساب ثبت شده، پس از ثبت قابلِ‌تغییر نیست.' AS Message; RETURN; END

            IF @ExpectedVersion IS NOT NULL AND @CurrentVersion <> @ExpectedVersion
            BEGIN
                IF @OwnTransaction = 1 COMMIT TRANSACTION;
                SELECT 0 AS Success, N'این تعامل تغییر کرده است. پیش از ذخیره، اطلاعات را تازه‌سازی کنید.' AS Message;
                RETURN;
            END;

            UPDATE dbo.CrmInteractions
            SET PersonID = @PersonID, ProjectID = @ProjectID, Subject = @Subject, Description = @Description, Outcome = @Outcome,
                InteractionDate = @InteractionDate, FollowUpOfID = @FollowUpOfID, OwnerUserID = @OwnerUserID,
                Date_LastUpdate = CASE WHEN CAST(SYSDATETIME() AS DATETIME2(3)) <= @CurrentVersion
                                       THEN DATEADD(MILLISECOND, 1, @CurrentVersion) ELSE SYSDATETIME() END,
                UserID_LastUpdate = @UserID
            WHERE InteractionID = @InteractionID;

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
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SetInteractionStatus
    @InteractionID INT,
    @Status        NVARCHAR(20),
    @UserID        INT
AS
BEGIN
    SET NOCOUNT ON;

    IF @Status IS NULL OR @Status NOT IN (N'DONE', N'CANCELED')
    BEGIN SELECT 0 AS Success, N'وضعیتِ مقصد فقط می‌تواند «انجام‌شده» یا «لغوشده» باشد.' AS Message; RETURN; END

    SET XACT_ABORT ON;
    DECLARE @OwnTransaction BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRANSACTION;
        DECLARE @Type NVARCHAR(20), @Cur NVARCHAR(20), @CurrentVersion DATETIME2(3);
        SELECT @Type = InteractionType, @Cur = Status, @CurrentVersion = COALESCE(Date_LastUpdate, Date_InsertFirst)
        FROM dbo.CrmInteractions WITH (UPDLOCK) WHERE InteractionID = @InteractionID;

        IF @Type IS NULL
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'تعامل یافت نشد.' AS Message; RETURN; END
        IF @Type = N'NOTE'
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'وضعیتِ یادداشت قابلِ‌تغییر نیست.' AS Message; RETURN; END
        IF @Cur = @Status
        BEGIN
            IF @OwnTransaction = 1 COMMIT TRANSACTION;
            SELECT 1 AS Success, N'وضعیت تعامل قبلاً ثبت شده است.' AS Message;
            RETURN;
        END;
        IF @Cur <> N'PLANNED'
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'فقط تعاملِ «برنامه‌ریزی‌شده» قابلِ‌تغییرِ وضعیت است.' AS Message; RETURN; END

        UPDATE dbo.CrmInteractions
        SET Status = @Status,
            Date_LastUpdate = CASE WHEN CAST(SYSDATETIME() AS DATETIME2(3)) <= @CurrentVersion
                                   THEN DATEADD(MILLISECOND, 1, @CurrentVersion) ELSE SYSDATETIME() END,
            UserID_LastUpdate = @UserID
        WHERE InteractionID = @InteractionID;

        EXEC dbo.sp_Crm_SyncFollowUpCalendar @InteractionID, @UserID;
        IF @OwnTransaction = 1 COMMIT TRANSACTION;
        SELECT 1 AS Success,
               CASE WHEN @Status = N'DONE' THEN N'تعامل «انجام‌شده» شد.' ELSE N'تعامل لغو شد.' END AS Message;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_ToggleInteractionActive
    @InteractionID INT,
    @UserID        INT,
    @IsActive      BIT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @OwnTransaction BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRANSACTION;
        DECLARE @Current BIT, @CurrentVersion DATETIME2(3);
        SELECT @Current = IsActive, @CurrentVersion = COALESCE(Date_LastUpdate, Date_InsertFirst)
        FROM dbo.CrmInteractions WITH (UPDLOCK) WHERE InteractionID = @InteractionID;

        IF @Current IS NULL
        BEGIN IF @OwnTransaction = 1 COMMIT TRANSACTION; SELECT 0 AS Success, N'تعامل یافت نشد.' AS Message; RETURN; END

        SET @IsActive = COALESCE(@IsActive, 1 - @Current);
        IF @IsActive = @Current
        BEGIN
            IF @OwnTransaction = 1 COMMIT TRANSACTION;
            SELECT 1 AS Success, N'وضعیت تعامل قبلاً ثبت شده است.' AS Message;
            RETURN;
        END;
        UPDATE dbo.CrmInteractions
        SET IsActive = @IsActive,
            Date_LastUpdate = CASE WHEN CAST(SYSDATETIME() AS DATETIME2(3)) <= @CurrentVersion
                                   THEN DATEADD(MILLISECOND, 1, @CurrentVersion) ELSE SYSDATETIME() END,
            UserID_LastUpdate = @UserID
        WHERE InteractionID = @InteractionID;

        EXEC dbo.sp_Crm_SyncFollowUpCalendar @InteractionID, @UserID;
        IF @OwnTransaction = 1 COMMIT TRANSACTION;
        SELECT 1 AS Success,
               CASE WHEN @Current = 1 THEN N'تعامل غیرفعال شد.' ELSE N'تعامل فعال شد.' END AS Message;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
-- پچِ ۱۳۸: ارتباط‌هایِ فعالِ یک رویداد با نامِ نمایشی (دسترسیِ دیدنِ رویداد در برنامه بررسی می‌شود)
CREATE OR ALTER PROCEDURE dbo.sp_Calendar_GetEventLinks
    @EventID BIGINT = NULL,
    @CrmInteractionID INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT l.LinkType, l.EntityID, i.PartyID,
           CASE l.LinkType
               WHEN 'PARTY'   THEN COALESCE(NULLIF(LTRIM(RTRIM(pa.TradeName)), N''), pa.OfficialName)
               WHEN 'PERSON'  THEN LTRIM(RTRIM(CONCAT(pe.FirstName, N' ', pe.LastName)))
               WHEN 'PROJECT' THEN CONCAT(pr.ProjectTitle, CASE WHEN pr.ProjectCode IS NOT NULL THEN N' (' + pr.ProjectCode + N')' END)
               WHEN 'CRM_INTERACTION' THEN i.Subject
               WHEN 'MESSAGE' THEN CONCAT(m.MessageNumber, CASE WHEN m.Subject IS NOT NULL THEN N' — ' + m.Subject END)
           END AS DisplayName
    FROM dbo.CalendarEventLinks l
    LEFT JOIN dbo.CrmParties pa ON l.LinkType = 'PARTY' AND pa.PartyID = l.EntityID
    LEFT JOIN dbo.CrmPersons pe ON l.LinkType = 'PERSON' AND pe.PersonID = l.EntityID
    LEFT JOIN dbo.Projects pr ON l.LinkType = 'PROJECT' AND pr.ProjectID = l.EntityID
    LEFT JOIN dbo.Messages m ON l.LinkType = 'MESSAGE' AND m.MessageID = l.EntityID
    LEFT JOIN dbo.CrmInteractions i ON i.InteractionID = l.CrmInteractionID
    WHERE l.IsActive = 1 AND (l.EventID = @EventID OR (l.CrmInteractionID = @CrmInteractionID))
    ORDER BY CASE l.LinkType WHEN 'PROJECT' THEN 1 WHEN 'MESSAGE' THEN 2 WHEN 'PARTY' THEN 3 ELSE 4 END, l.CalendarEventLinkID;
END
GO
-- پچِ ۱۳۸: ارتباط‌هایِ فعالِ یک رویداد با نامِ نمایشی (دسترسیِ دیدنِ رویداد در برنامه بررسی می‌شود)
CREATE OR ALTER PROCEDURE dbo.sp_Calendar_GetEventLinksBatch
    @Ids nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT l.EventID, l.LinkType, l.EntityID,
           CASE l.LinkType
               WHEN 'PARTY'   THEN COALESCE(NULLIF(LTRIM(RTRIM(pa.TradeName)), N''), pa.OfficialName)
               WHEN 'PERSON'  THEN LTRIM(RTRIM(CONCAT(pe.FirstName, N' ', pe.LastName)))
               WHEN 'PROJECT' THEN CONCAT(pr.ProjectTitle, CASE WHEN pr.ProjectCode IS NOT NULL THEN N' (' + pr.ProjectCode + N')' END)
               WHEN 'CRM_INTERACTION' THEN i.Subject
               WHEN 'MESSAGE' THEN CONCAT(m.MessageNumber, CASE WHEN m.Subject IS NOT NULL THEN N' — ' + m.Subject END)
           END AS DisplayName
    FROM dbo.CalendarEventLinks l
    LEFT JOIN dbo.CrmParties pa ON l.LinkType = 'PARTY' AND pa.PartyID = l.EntityID
    LEFT JOIN dbo.CrmPersons pe ON l.LinkType = 'PERSON' AND pe.PersonID = l.EntityID
    LEFT JOIN dbo.Projects pr ON l.LinkType = 'PROJECT' AND pr.ProjectID = l.EntityID
    LEFT JOIN dbo.Messages m ON l.LinkType = 'MESSAGE' AND m.MessageID = l.EntityID
    LEFT JOIN dbo.CrmInteractions i ON i.InteractionID = l.CrmInteractionID
    WHERE l.EventID IN (SELECT TRY_CONVERT(bigint, [value]) FROM OPENJSON(@Ids)) AND l.IsActive = 1
    ORDER BY CASE l.LinkType WHEN 'PROJECT' THEN 1 WHEN 'MESSAGE' THEN 2 WHEN 'PARTY' THEN 3 ELSE 4 END, l.CalendarEventLinkID;
END
GO
