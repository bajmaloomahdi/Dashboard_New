-- Optional event links and a record-scoped attachment deletion grant.
IF NOT EXISTS (
    SELECT 1 FROM dbo.Permissions
    WHERE PermissionCode = N'COMMERCE_PRODUCT_FILE_DELETE'
)
    THROW 51643, N'Attachment delete permission is missing.', 1;

UPDATE dbo.Permissions SET PermissionName = N'حذف پیوست'
WHERE PermissionCode = N'COMMERCE_PRODUCT_FILE_DELETE'
  AND PermissionName <> N'حذف پیوست';
GO

ALTER PROCEDURE dbo.sp_Calendar_SetEventLinks
    @EventID    BIGINT,
    @UserID     INT,
    @PartyIDs   NVARCHAR(MAX) = NULL,
    @PersonIDs  NVARCHAR(MAX) = NULL,
    @ProjectIDs NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRAN;
    DECLARE @Creator INT, @Owner INT, @Unit INT;
    SELECT @Creator = CreatedByUserID, @Owner = OwnerUserID, @Unit = OrganizationalUnitID
    FROM dbo.CalendarEvents WITH (UPDLOCK, HOLDLOCK)
    WHERE EventID = @EventID AND IsActive = 1;

    DECLARE @Error nvarchar(300);
    IF @Creator IS NULL
        SET @Error = N'رویداد یافت نشد.';
    ELSE IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
         OR (@UserID <> @Creator AND (@Owner IS NULL OR @UserID <> @Owner)
             AND NOT (@Unit IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.fn_UserActiveUnits(@UserID) WHERE UnitID = @Unit)
                      AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_UNIT_MANAGE'))))
        SET @Error = N'مجوز ویرایش ارتباط‌های رویداد وجود ندارد.';
    ELSE IF @PartyIDs IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CRM_VIEW'))
        SET @Error = N'مجوز انتخاب طرف‌حساب وجود ندارد.';
    ELSE IF @PersonIDs IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CRM_VIEW'))
        SET @Error = N'مجوز انتخاب فرد مرتبط وجود ندارد.';

    DECLARE @Requested TABLE (LinkType varchar(20), EntityID int NULL);
    IF @Error IS NULL AND NULLIF(TRIM(@PartyIDs), N'') IS NOT NULL
        INSERT INTO @Requested SELECT 'PARTY', TRY_CONVERT(int, NULLIF(TRIM(value), N'')) FROM STRING_SPLIT(@PartyIDs, ',');
    IF @Error IS NULL AND NULLIF(TRIM(@PersonIDs), N'') IS NOT NULL
        INSERT INTO @Requested SELECT 'PERSON', TRY_CONVERT(int, NULLIF(TRIM(value), N'')) FROM STRING_SPLIT(@PersonIDs, ',');

    IF @Error IS NULL AND EXISTS (
        SELECT 1 FROM @Requested r
        LEFT JOIN dbo.CrmParties p WITH (HOLDLOCK) ON p.PartyID = r.EntityID
        WHERE r.LinkType = 'PARTY' AND (p.PartyID IS NULL OR (p.IsActive <> 1 AND NOT EXISTS (
            SELECT 1 FROM dbo.CalendarEventLinks l WHERE l.EventID = @EventID AND l.LinkType = 'PARTY'
                AND l.EntityID = r.EntityID AND l.IsActive = 1))))
        SET @Error = N'طرف‌حساب انتخاب‌شده یافت نشد یا غیرفعال است.';
    IF @Error IS NULL AND EXISTS (
        SELECT 1 FROM @Requested r
        LEFT JOIN dbo.CrmPersons p WITH (HOLDLOCK) ON p.PersonID = r.EntityID
        WHERE r.LinkType = 'PERSON' AND (p.PersonID IS NULL OR (p.IsActive <> 1 AND NOT EXISTS (
            SELECT 1 FROM dbo.CalendarEventLinks l WHERE l.EventID = @EventID AND l.LinkType = 'PERSON'
                AND l.EntityID = r.EntityID AND l.IsActive = 1))))
        SET @Error = N'فرد انتخاب‌شده یافت نشد یا غیرفعال است.';

    IF @Error IS NULL AND (@PartyIDs IS NOT NULL OR @PersonIDs IS NOT NULL)
    BEGIN
        DECLARE @Pairs TABLE (LinkType varchar(20), EntityID int, PRIMARY KEY (LinkType, EntityID));
        INSERT @Pairs SELECT DISTINCT LinkType, EntityID FROM @Requested;
        INSERT @Pairs SELECT l.LinkType, l.EntityID FROM dbo.CalendarEventLinks l
        WHERE l.EventID = @EventID AND l.IsActive = 1
          AND ((l.LinkType = 'PARTY' AND @PartyIDs IS NULL) OR (l.LinkType = 'PERSON' AND @PersonIDs IS NULL));

        IF EXISTS (SELECT 1 FROM @Pairs WHERE LinkType = 'PARTY')
           AND EXISTS (
               SELECT 1 FROM @Pairs person WHERE person.LinkType = 'PERSON' AND NOT EXISTS (
                   SELECT 1 FROM @Pairs party JOIN dbo.CrmPartyPersonRelations r WITH (HOLDLOCK)
                     ON r.PartyID = party.EntityID AND r.PersonID = person.EntityID AND r.IsActive = 1
                   WHERE party.LinkType = 'PARTY'))
            SET @Error = N'فرد انتخاب‌شده با هیچ‌یک از طرف‌حساب‌ها ارتباط فعال ندارد.';
    END;

    IF @Error IS NOT NULL
    BEGIN
        COMMIT;
        SELECT CAST(0 AS bit) AS Success, @Error AS Message;
        RETURN;
    END;

    DECLARE @Want TABLE (LinkType varchar(20) NOT NULL, EntityID bigint NOT NULL, PRIMARY KEY (LinkType, EntityID));
    INSERT @Want SELECT DISTINCT LinkType, EntityID FROM @Requested;
    IF NULLIF(TRIM(@ProjectIDs), N'') IS NOT NULL
        INSERT INTO @Want SELECT DISTINCT 'PROJECT', p.ProjectID FROM STRING_SPLIT(@ProjectIDs, ',') s
        INNER JOIN dbo.Projects p ON p.ProjectID = TRY_CAST(LTRIM(RTRIM(s.value)) AS BIGINT)
        WHERE p.UserID_InsertFirst = @UserID
           OR EXISTS (SELECT 1 FROM dbo.ProjectMembers pm WHERE pm.ProjectID = p.ProjectID AND pm.UserID = @UserID AND pm.IsActive = 1)
           -- پروژه‌ای که از قبل وصل است و کاربر عضوش نیست، با ویرایشِ همین رویداد جدا نمی‌شود
           OR EXISTS (SELECT 1 FROM dbo.CalendarEventLinks x WHERE x.EventID = @EventID AND x.LinkType = 'PROJECT' AND x.EntityID = p.ProjectID AND x.IsActive = 1);

    -- نوع‌هایی که فرستاده شده‌اند: بقیه غیرفعال، موجودها فعال، تازه‌ها درج
    UPDATE l SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    FROM dbo.CalendarEventLinks l
    WHERE l.EventID = @EventID AND l.IsActive = 1
      AND ((l.LinkType = 'PARTY' AND @PartyIDs IS NOT NULL) OR (l.LinkType = 'PERSON' AND @PersonIDs IS NOT NULL) OR (l.LinkType = 'PROJECT' AND @ProjectIDs IS NOT NULL))
      AND NOT EXISTS (SELECT 1 FROM @Want w WHERE w.LinkType = l.LinkType AND w.EntityID = l.EntityID);
    UPDATE l SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    FROM dbo.CalendarEventLinks l INNER JOIN @Want w ON w.LinkType = l.LinkType AND w.EntityID = l.EntityID
    WHERE l.EventID = @EventID AND l.IsActive = 0;
    INSERT INTO dbo.CalendarEventLinks (EventID, LinkType, EntityID, UserID_InsertFirst)
    SELECT @EventID, w.LinkType, w.EntityID, @UserID FROM @Want w
    WHERE NOT EXISTS (SELECT 1 FROM dbo.CalendarEventLinks l WHERE l.EventID = @EventID AND l.LinkType = w.LinkType AND l.EntityID = w.EntityID);
    COMMIT;
    SELECT CAST(1 AS BIT) AS Success, N'ارتباط‌هایِ رویداد ثبت شد.' AS Message;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_DeactivateEventAttachments
    @EventID bigint,
    @UserID int,
    @AttachmentIDs nvarchar(max),
    @OriginalStart datetime2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- The caller saves the event and writes replacement metadata in this same transaction.
    IF @@TRANCOUNT = 0
    BEGIN
        SELECT CAST(0 AS bit) AS Success, N'تغییر پیوست باید همراه با ذخیرهٔ رویداد انجام شود.' AS Message;
        RETURN;
    END;

    DECLARE @Creator int, @Owner int, @Unit int, @RecurrenceType varchar(20);
    SELECT @Creator = CreatedByUserID, @Owner = OwnerUserID, @Unit = OrganizationalUnitID,
           @RecurrenceType = RecurrenceType
    FROM dbo.CalendarEvents WITH (UPDLOCK, HOLDLOCK)
    WHERE EventID = @EventID AND IsActive = 1;

    IF @Creator IS NULL OR @UserID IS NULL
       OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'COMMERCE_PRODUCT_FILE_DELETE'))
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_EDIT'))
       OR (@UserID <> @Creator AND (@Owner IS NULL OR @UserID <> @Owner)
           AND NOT (@Unit IS NOT NULL
                    AND EXISTS (SELECT 1 FROM dbo.fn_UserActiveUnits(@UserID) WHERE UnitID = @Unit)
                    AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_UNIT_MANAGE'))))
       OR EXISTS (SELECT 1 FROM dbo.CalendarEventLinks
                  WHERE EventID = @EventID AND LinkType = 'CRM_INTERACTION' AND IsActive = 1)
    BEGIN
        SELECT CAST(0 AS bit) AS Success, N'شما اجازهٔ ویرایش پیوست‌های این رویداد را ندارید.' AS Message;
        RETURN;
    END;

    IF ISNULL(ISJSON(@AttachmentIDs), 0) <> 1
       OR LEFT(LTRIM(@AttachmentIDs), 1) <> N'['
       OR (@OriginalStart IS NOT NULL AND ISNULL(@RecurrenceType, 'NONE') = 'NONE')
    BEGIN
        SELECT CAST(0 AS bit) AS Success, N'فهرست یا محدودهٔ پیوست‌ها معتبر نیست.' AS Message;
        RETURN;
    END;

    DECLARE @RequestedCount int = (SELECT COUNT(*) FROM OPENJSON(@AttachmentIDs));
    DECLARE @IDs table (AttachmentID int PRIMARY KEY);
    INSERT INTO @IDs (AttachmentID)
    SELECT DISTINCT TRY_CONVERT(int, [value])
    FROM OPENJSON(@AttachmentIDs)
    WHERE [type] = 2 AND TRY_CONVERT(int, [value]) > 0;

    IF @RequestedCount NOT BETWEEN 1 AND 100
       OR @RequestedCount <> (SELECT COUNT(*) FROM @IDs)
       OR @RequestedCount <> (
           SELECT COUNT(*)
           FROM dbo.CalendarEventAttachments a WITH (UPDLOCK, HOLDLOCK)
           INNER JOIN @IDs i ON i.AttachmentID = a.CalendarEventAttachmentID
           WHERE a.EventID = @EventID AND a.IsActive = 1
             AND (a.OriginalStart = @OriginalStart OR (a.OriginalStart IS NULL AND @OriginalStart IS NULL))
       )
    BEGIN
        SELECT CAST(0 AS bit) AS Success,
               N'یک یا چند پیوست تغییر کرده‌اند یا در محدودهٔ انتخاب‌شده نیستند. رویداد را دوباره باز کنید.' AS Message;
        RETURN;
    END;

    DECLARE @Removed table (AttachmentID int PRIMARY KEY, Description nvarchar(500) NULL);
    UPDATE a
    SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    OUTPUT deleted.CalendarEventAttachmentID, deleted.Description INTO @Removed
    FROM dbo.CalendarEventAttachments a
    INNER JOIN @IDs i ON i.AttachmentID = a.CalendarEventAttachmentID;

    SELECT CAST(1 AS bit) AS Success, AttachmentID, Description FROM @Removed;
END
GO

ALTER PROCEDURE dbo.sp_Crm_DeletePartyAttachment
    @PartyAttachmentID int, @UserID int, @PartyID int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'COMMERCE_PRODUCT_FILE_DELETE'))
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CRM_MANAGE_PARTIES'))
        THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    DECLARE @Updated table (PartyID int);
    UPDATE a SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    OUTPUT inserted.PartyID INTO @Updated
    FROM dbo.CrmPartyAttachments a JOIN dbo.CrmParties p ON p.PartyID = a.PartyID
    WHERE a.PartyAttachmentID = @PartyAttachmentID AND a.IsActive = 1
      AND (@PartyID IS NULL OR a.PartyID = @PartyID);
    IF @@ROWCOUNT = 0
    BEGIN SELECT 0 AS Success, N'پیوست یافت نشد.' AS Message; RETURN; END;

    SELECT 1 AS Success, N'فایل حذف شد.' AS Message, PartyID FROM @Updated;
END;
GO

ALTER PROCEDURE dbo.sp_Crm_DeleteInteractionAttachment
    @InteractionAttachmentID int, @UserID int, @InteractionID int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'COMMERCE_PRODUCT_FILE_DELETE'))
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CRM_MANAGE_PARTIES'))
        THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @Deleted table (InteractionID int, FilePath nvarchar(1000));
    DECLARE @Path nvarchar(1000), @LockResult int;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRAN;
        EXEC @LockResult = sys.sp_getapplock @Resource = N'Raga360:AttachmentDelete', @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, N'حذف پیوست در حال انجام است. دوباره تلاش کنید.', 1;

        DELETE a OUTPUT deleted.InteractionID, deleted.FilePath INTO @Deleted
        FROM dbo.CrmInteractionAttachments a JOIN dbo.CrmInteractions i ON i.InteractionID = a.InteractionID
        WHERE a.InteractionAttachmentID = @InteractionAttachmentID AND (@InteractionID IS NULL OR i.InteractionID = @InteractionID);
        IF @@ROWCOUNT = 0
        BEGIN
            IF @OwnTransaction = 1 COMMIT;
            SELECT 0 AS Success, N'پیوست یافت نشد.' AS Message;
            RETURN;
        END;

        SELECT @Path = FilePath FROM @Deleted;
        IF @Path IS NOT NULL AND (
                EXISTS (SELECT 1 FROM dbo.CrmInteractionAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.CrmPartyAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.CalendarEventAttachments WHERE FilePath = @Path)
        ) SET @Path = NULL;

        IF @OwnTransaction = 1 COMMIT;
        SELECT 1 AS Success, N'پیوست حذف شد.' AS Message, @Path AS FilePath, InteractionID FROM @Deleted;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_DeleteMessageAttachment
    @MessageID int, @AttachmentID int, @UserID int, @CheckOnly bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'COMMERCE_PRODUCT_FILE_DELETE'))
    BEGIN
        IF @CheckOnly = 1
        BEGIN SELECT CAST(0 AS bit) AS CanManage; RETURN; END;
        THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;
    END;

    DECLARE @CanManage bit = CASE WHEN EXISTS (
        SELECT 1 FROM dbo.Messages m WHERE m.MessageID = @MessageID
          AND (m.SenderUserID = @UserID OR @UserID = (
                SELECT TOP (1) d.ToUserID FROM dbo.MessageDetails d
                WHERE d.MessageID = m.MessageID ORDER BY d.CreateDate DESC, d.MessageDetailID DESC
              ) OR EXISTS (
                SELECT 1 FROM dbo.WorkflowStepInstances s
                JOIN dbo.WorkflowTaskAssignees w ON w.StepInstanceID = s.StepInstanceID
                WHERE s.MessageID = m.MessageID AND w.UserID = @UserID AND w.IsActive = 1
              ))
    ) THEN 1 ELSE 0 END;
    IF @CheckOnly = 1
    BEGIN SELECT @CanManage AS CanManage; RETURN; END;
    IF @CanManage = 0 THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @Deleted table (FilePath nvarchar(1000));
    DECLARE @Path nvarchar(1000), @LockResult int;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRAN;
        EXEC @LockResult = sys.sp_getapplock @Resource = N'Raga360:AttachmentDelete', @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, N'حذف پیوست در حال انجام است. دوباره تلاش کنید.', 1;

        DELETE a OUTPUT deleted.FilePath INTO @Deleted
        FROM dbo.MessageAttachments a
        WHERE a.MessageID = @MessageID AND a.MessageAttachmentID = @AttachmentID;
        IF @@ROWCOUNT = 0
        BEGIN
            IF @OwnTransaction = 1 COMMIT;
            SELECT 0 AS Success, N'پیوست یافت نشد.' AS Message;
            RETURN;
        END;

        SELECT @Path = FilePath FROM @Deleted;
        IF @Path IS NOT NULL AND (
                EXISTS (SELECT 1 FROM dbo.MessageAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.MessageCommentAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.ProjectAttachments WHERE FilePath = @Path)
        ) SET @Path = NULL;

        IF @OwnTransaction = 1 COMMIT;
        SELECT 1 AS Success, N'پیوست حذف شد.' AS Message, @Path AS FilePath;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_DeleteMessageCommentAttachment
    @MessageID int, @CommentID int, @AttachmentID int, @UserID int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'COMMERCE_PRODUCT_FILE_DELETE'))
        THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    DECLARE @CanManage bit = CASE WHEN EXISTS (
        SELECT 1 FROM dbo.Messages m WHERE m.MessageID = @MessageID
          AND (m.SenderUserID = @UserID OR @UserID = (
                SELECT TOP (1) d.ToUserID FROM dbo.MessageDetails d
                WHERE d.MessageID = m.MessageID ORDER BY d.CreateDate DESC, d.MessageDetailID DESC
              ) OR EXISTS (
                SELECT 1 FROM dbo.WorkflowStepInstances s
                JOIN dbo.WorkflowTaskAssignees w ON w.StepInstanceID = s.StepInstanceID
                WHERE s.MessageID = m.MessageID AND w.UserID = @UserID AND w.IsActive = 1
              ))
    ) THEN 1 ELSE 0 END;
    IF @CanManage = 0 THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @Deleted table (FilePath nvarchar(1000));
    DECLARE @Path nvarchar(1000), @LockResult int;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRAN;
        EXEC @LockResult = sys.sp_getapplock @Resource = N'Raga360:AttachmentDelete', @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, N'حذف پیوست در حال انجام است. دوباره تلاش کنید.', 1;

        DELETE a OUTPUT deleted.FilePath INTO @Deleted
        FROM dbo.MessageCommentAttachments a
        JOIN dbo.MessageComments c ON c.MessageCommentID = a.MessageCommentID
        WHERE c.MessageID = @MessageID AND c.MessageCommentID = @CommentID AND a.MessageCommentAttachmentID = @AttachmentID;
        IF @@ROWCOUNT = 0
        BEGIN
            IF @OwnTransaction = 1 COMMIT;
            SELECT 0 AS Success, N'پیوست یافت نشد.' AS Message;
            RETURN;
        END;

        SELECT @Path = FilePath FROM @Deleted;
        IF @Path IS NOT NULL AND (
                EXISTS (SELECT 1 FROM dbo.MessageAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.MessageCommentAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.ProjectAttachments WHERE FilePath = @Path)
        ) SET @Path = NULL;

        IF @OwnTransaction = 1 COMMIT;
        SELECT 1 AS Success, N'پیوست حذف شد.' AS Message, @Path AS FilePath;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_DeleteProjectAttachment
    @ProjectID bigint, @AttachmentID int, @UserID int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'COMMERCE_PRODUCT_FILE_DELETE'))
        THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.ProjectMembers WHERE ProjectID = @ProjectID AND UserID = @UserID AND IsActive = 1)
        THROW 51031, N'مجوز حذف پیوست وجود ندارد.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @Deleted table (FilePath nvarchar(1000));
    DECLARE @Path nvarchar(1000), @LockResult int;
    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRAN;
        EXEC @LockResult = sys.sp_getapplock @Resource = N'Raga360:AttachmentDelete', @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @LockResult < 0 THROW 51000, N'حذف پیوست در حال انجام است. دوباره تلاش کنید.', 1;

        DELETE a OUTPUT deleted.FilePath INTO @Deleted
        FROM dbo.ProjectAttachments a
        WHERE a.ProjectID = @ProjectID AND a.ProjectAttachmentID = @AttachmentID;
        IF @@ROWCOUNT = 0
        BEGIN
            IF @OwnTransaction = 1 COMMIT;
            SELECT 0 AS Success, N'پیوست یافت نشد.' AS Message;
            RETURN;
        END;

        SELECT @Path = FilePath FROM @Deleted;
        IF @Path IS NOT NULL AND (
                EXISTS (SELECT 1 FROM dbo.MessageAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.MessageCommentAttachments WHERE FilePath = @Path)
                OR EXISTS (SELECT 1 FROM dbo.ProjectAttachments WHERE FilePath = @Path)
        ) SET @Path = NULL;

        IF @OwnTransaction = 1 COMMIT;
        SELECT 1 AS Success, N'پیوست حذف شد.' AS Message, @Path AS FilePath;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO
