-- Patch 255: staged attachment changes for calendar event edits.
CREATE OR ALTER PROCEDURE dbo.sp_Calendar_DeactivateEventAttachments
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
       OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1)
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

ALTER PROCEDURE dbo.sp_Calendar_GetEventAttachments
    @EventID bigint,
    @OriginalStart datetime2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT a.CalendarEventAttachmentID, a.EventID, a.FileName, a.FileExtension,
           a.FileSize, a.FilePath, a.Date_InsertFirst, a.Description,
           CONVERT(varchar(19), a.Date_InsertFirst, 120) AS UploadedAt,
           dbo.fn_GetUserFullName(u.FirstName, u.LastName, u.UserName) AS UploadedByName,
           CONVERT(varchar(19), a.Date_LastUpdate, 120) AS EditedAt,
           ISNULL(NULLIF(LTRIM(RTRIM(editor.FullName)), N''), editor.UserName) AS EditedByName,
           CONVERT(varchar(19), a.OriginalStart, 120) AS OriginalStart
    FROM dbo.CalendarEventAttachments a
    LEFT JOIN dbo.Users u ON u.UserID = a.UserID_InsertFirst
    LEFT JOIN dbo.Users editor ON editor.UserID = a.UserID_LastUpdate
    WHERE a.EventID = @EventID AND a.IsActive = 1
      AND (a.OriginalStart IS NULL OR a.OriginalStart = @OriginalStart)
    ORDER BY a.CalendarEventAttachmentID;
END
GO
