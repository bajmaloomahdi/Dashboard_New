CREATE OR ALTER PROCEDURE dbo.sp_Calendar_GetOccurrenceCommentActivity
    @UserID INT,
    @Occurrences NVARCHAR(MAX) = NULL,
    @IncludeText BIT = 0,
    @EventID BIGINT = NULL,
    @OriginalStart DATETIME2(0) = NULL,
    @ValidateScope BIT = 0,
    @RequiredPermission NVARCHAR(100) = NULL,
    @Valid BIT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Requested TABLE (EventID BIGINT NOT NULL, OriginalStart DATETIME2(0) NULL);
    IF @ValidateScope = 1
        INSERT INTO @Requested VALUES (@EventID, @OriginalStart);
    ELSE IF ISJSON(@Occurrences) = 1
        INSERT INTO @Requested
        SELECT DISTINCT EventID, OriginalStart
        FROM OPENJSON(@Occurrences) WITH (EventID BIGINT, OriginalStart DATETIME2(0))
        WHERE EventID IS NOT NULL;

    DECLARE @CheckAccess BIT = CASE WHEN @ValidateScope = 1 AND @RequiredPermission IS NULL THEN 0 ELSE 1 END;
    SET @RequiredPermission = COALESCE(@RequiredPermission, N'CALENDAR_COMMENT_VIEW');
    IF @CheckAccess = 1 AND (
        NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
        OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, @RequiredPermission)))
        DELETE FROM @Requested;

    -- Comment permissions supplement the same event-detail rules used by the calendar.
    IF @CheckAccess = 1
    BEGIN
        DECLARE @ViewOthers BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_VIEW_OTHERS')) THEN 1 ELSE 0 END;
        DECLARE @ViewCrm BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CRM_VIEW')) THEN 1 ELSE 0 END;
        DELETE r
        FROM @Requested r
        WHERE NOT EXISTS (
            SELECT 1
            FROM dbo.CalendarEvents e
            WHERE e.EventID = r.EventID AND e.IsActive = 1
              AND (@ViewCrm = 1 OR NOT EXISTS (
                    SELECT 1 FROM dbo.CalendarEventLinks l
                    WHERE l.EventID = e.EventID AND l.IsActive = 1 AND l.LinkType = N'CRM_INTERACTION'))
              AND (e.OwnerUserID = @UserID OR e.CreatedByUserID = @UserID OR EXISTS (
                    SELECT 1 FROM dbo.CalendarEventAttendees a
                    WHERE a.EventID = e.EventID AND a.UserID = @UserID AND a.IsActive = 1)
                OR (e.IsPrivate = 0 AND (
                    @ViewOthers = 1
                    OR EXISTS (SELECT 1 FROM dbo.fn_UserActiveUnits(@UserID) WHERE UnitID = e.OrganizationalUnitID)
                    OR EXISTS (
                        SELECT 1 FROM dbo.CalendarEventLinks l
                        INNER JOIN dbo.Projects p ON p.ProjectID = l.EntityID
                        WHERE l.EventID = e.EventID AND l.LinkType = N'PROJECT' AND l.IsActive = 1
                          AND (p.UserID_InsertFirst = @UserID OR EXISTS (
                                SELECT 1 FROM dbo.ProjectMembers m
                                WHERE m.ProjectID = p.ProjectID AND m.UserID = @UserID AND m.IsActive = 1)))
                    OR EXISTS (
                        SELECT 1 FROM dbo.CalendarShares s
                        INNER JOIN dbo.Users u ON u.UserID = s.OwnerUserID AND u.IsActive = 1
                        WHERE s.SharedWithUserID = @UserID AND s.IsActive = 1 AND s.AccessLevel = N'READ'
                          AND (s.OwnerUserID IN (e.OwnerUserID, e.CreatedByUserID) OR EXISTS (
                                SELECT 1 FROM dbo.CalendarEventAttendees a
                                WHERE a.EventID = e.EventID AND a.UserID = s.OwnerUserID AND a.IsActive = 1)))))));
    END;

    IF @ValidateScope = 1
    BEGIN
        SET @Valid = 0;
        IF NOT EXISTS (SELECT 1 FROM @Requested) RETURN;
        DECLARE @Start DATETIME2(0), @End DATE, @Type VARCHAR(20), @Interval INT, @WeekDays NVARCHAR(100);
        SELECT @Start = StartDateTime, @End = RecurrenceEndDate, @Type = COALESCE(RecurrenceType, 'NONE'),
               @Interval = CASE WHEN RecurrenceInterval > 0 THEN RecurrenceInterval ELSE 1 END,
               @WeekDays = RecurrenceWeekDays
        FROM dbo.CalendarEvents WHERE EventID = @EventID AND IsActive = 1;

        IF @Type = 'NONE'
        BEGIN
            IF @OriginalStart IS NULL SET @Valid = 1;
            RETURN;
        END;
        IF @Type IS NULL OR @OriginalStart IS NULL OR @OriginalStart < @Start
           OR CONVERT(time(0), @OriginalStart) <> CONVERT(time(0), @Start)
           OR CONVERT(date, @OriginalStart) > @End RETURN;

        DECLARE @Days INT = DATEDIFF(day, @Start, @OriginalStart);
        DECLARE @StartWeekDay INT = ((DATEDIFF(day, CONVERT(date, '19000106', 112), @Start) % 7) + 7) % 7;
        DECLARE @SelectedDays TABLE (WeekDay INT PRIMARY KEY);
        INSERT INTO @SelectedDays
        SELECT DISTINCT TRY_CONVERT(INT, NULLIF(LTRIM(RTRIM(value)), '')) FROM STRING_SPLIT(@WeekDays, ',')
        WHERE TRY_CONVERT(INT, NULLIF(LTRIM(RTRIM(value)), '')) BETWEEN 0 AND 6;
        IF EXISTS (SELECT 1 FROM @SelectedDays) AND NOT EXISTS (
            SELECT 1 FROM @SelectedDays WHERE WeekDay = (@Days + @StartWeekDay) % 7) RETURN;

        IF @Type = 'DAILY'
            SET @Valid = CASE WHEN @Days % @Interval = 0 THEN 1 ELSE 0 END;
        ELSE IF @Type = 'WEEKLY'
            SET @Valid = CASE WHEN EXISTS (SELECT 1 FROM @SelectedDays)
                THEN CASE WHEN ((@Days + @StartWeekDay) / 7) % @Interval = 0 THEN 1 ELSE 0 END
                ELSE CASE WHEN @Days % (CONVERT(bigint, @Interval) * 7) = 0 THEN 1 ELSE 0 END END;
        ELSE IF @Type IN ('MONTHLY', 'YEARLY')
        BEGIN
            -- Same Persian year breaks as App\Services\Calendar\Jalali.
            DECLARE @Breaks TABLE (YearStart INT PRIMARY KEY);
            INSERT INTO @Breaks VALUES (-61),(9),(38),(199),(426),(686),(756),(818),(1111),
                (1181),(1210),(1635),(2060),(2097),(2192),(2262),(2324),(2394),(2456),(3178);
            DECLARE @Dates TABLE (Kind INT, JalaliYear INT, JalaliMonth INT, JalaliDay INT, MonthLength INT);
            ;WITH Segments AS (
                SELECT YearStart, LEAD(YearStart) OVER (ORDER BY YearStart) AS NextStart FROM @Breaks
            ), Years AS (
                SELECT DISTINCT YEAR(d.DateValue) + x.OffsetYear - 621 AS Jy
                FROM (VALUES (@Start), (@OriginalStart)) d(DateValue)
                CROSS JOIN (VALUES (-1), (0), (1)) x(OffsetYear)
                WHERE YEAR(d.DateValue) + x.OffsetYear - 621 BETWEEN -61 AND 3177
            ), NewYears AS (
                SELECT y.Jy,
                    DATEFROMPARTS(y.Jy + 621, 3, 20 - 14
                        + COALESCE((SELECT SUM((s.NextStart - s.YearStart) / 33 * 8 + (s.NextStart - s.YearStart) % 33 / 4)
                                    FROM Segments s WHERE s.NextStart <= y.Jy), 0)
                        + n.Elapsed / 33 * 8 + (n.Elapsed % 33 + 3) / 4
                        + CASE WHEN (b.NextStart - b.YearStart) % 33 = 4 AND b.NextStart - y.Jy = 4 THEN 1 ELSE 0 END
                        - ((y.Jy + 621) / 4 - (((y.Jy + 621) / 100 + 1) * 3) / 4 - 150)) AS NewYear
                FROM Years y
                INNER JOIN Segments b ON y.Jy >= b.YearStart AND y.Jy < b.NextStart
                CROSS APPLY (VALUES (y.Jy - b.YearStart)) n(Elapsed)
            ), Spans AS (
                SELECT Jy, NewYear, LEAD(NewYear) OVER (ORDER BY Jy) AS NextYear FROM NewYears
            )
            INSERT INTO @Dates
            SELECT d.Kind, s.Jy,
                   CASE WHEN n.DayIndex < 186 THEN n.DayIndex / 31 + 1 ELSE (n.DayIndex - 186) / 30 + 7 END,
                   CASE WHEN n.DayIndex < 186 THEN n.DayIndex % 31 + 1 ELSE (n.DayIndex - 186) % 30 + 1 END,
                   CASE WHEN n.DayIndex < 186 THEN 31 WHEN n.DayIndex < 336 THEN 30
                        ELSE DATEDIFF(day, s.NewYear, s.NextYear) - 336 END
            FROM (VALUES (0, @Start), (1, @OriginalStart)) d(Kind, DateValue)
            INNER JOIN Spans s ON CONVERT(date, d.DateValue) >= s.NewYear AND CONVERT(date, d.DateValue) < s.NextYear
            CROSS APPLY (VALUES (DATEDIFF(day, s.NewYear, d.DateValue))) n(DayIndex);

            IF EXISTS (SELECT 1 FROM @Dates a CROSS JOIN @Dates b
                WHERE a.Kind = 0 AND b.Kind = 1
                  AND b.JalaliDay = CASE WHEN a.JalaliDay < b.MonthLength THEN a.JalaliDay ELSE b.MonthLength END
                  AND ((@Type = 'MONTHLY' AND ((b.JalaliYear - a.JalaliYear) * 12 + b.JalaliMonth - a.JalaliMonth) % @Interval = 0)
                       OR (@Type = 'YEARLY' AND b.JalaliMonth = a.JalaliMonth AND (b.JalaliYear - a.JalaliYear) % @Interval = 0)))
                SET @Valid = 1;
        END;
        RETURN;
    END;

    -- Only currently displayed occurrence keys are eligible. A missing key on a series is never an archive search.
    IF @IncludeText = 1
        SELECT r.EventID, CONVERT(varchar(19), r.OriginalStart, 120) AS OriginalStart, c.CommentText, e.Title, e.Description
        FROM @Requested r
        INNER JOIN dbo.CalendarEvents e ON e.EventID = r.EventID AND e.IsActive = 1
        INNER JOIN dbo.CalendarEventComments c ON c.EventID = r.EventID AND c.IsActive = 1
           AND (c.OriginalStart = r.OriginalStart OR (c.OriginalStart IS NULL AND r.OriginalStart IS NULL))
        WHERE (COALESCE(e.RecurrenceType, 'NONE') = 'NONE' AND r.OriginalStart IS NULL)
           OR (e.RecurrenceType <> 'NONE' AND r.OriginalStart IS NOT NULL);
    ELSE
        SELECT r.EventID, CONVERT(varchar(19), r.OriginalStart, 120) AS OriginalStart, COUNT(*) AS CommentCount
        FROM @Requested r
        INNER JOIN dbo.CalendarEvents e ON e.EventID = r.EventID AND e.IsActive = 1
        INNER JOIN dbo.CalendarEventComments c ON c.EventID = r.EventID AND c.IsActive = 1
           AND (c.OriginalStart = r.OriginalStart OR (c.OriginalStart IS NULL AND r.OriginalStart IS NULL))
        WHERE (COALESCE(e.RecurrenceType, 'NONE') = 'NONE' AND r.OriginalStart IS NULL)
           OR (e.RecurrenceType <> 'NONE' AND r.OriginalStart IS NOT NULL)
        GROUP BY r.EventID, r.OriginalStart;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_GetEventComments
    @EventID BIGINT,
    @OriginalStart DATETIME2(0) = NULL,
    @LegacySeriesOnly BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SELECT C.CommentID, C.EventID, C.CommentText, C.UserID_InsertFirst AS UserID,
           ISNULL(NULLIF(LTRIM(RTRIM(U.FullName)), N''), U.UserName) AS UserName,
           CONVERT(VARCHAR(19), C.Date_InsertFirst, 120) AS CreatedAt,
           CONVERT(VARCHAR(19), C.Date_LastUpdate, 120) AS EditedAt, -- پچِ ۱۳۷: ویرایشِ متن
           ISNULL(NULLIF(LTRIM(RTRIM(EU.FullName)), N''), EU.UserName) AS EditedByName,
           CONVERT(varchar(19), C.OriginalStart, 120) AS OriginalStart
    FROM dbo.CalendarEventComments C
    INNER JOIN dbo.CalendarEvents e ON e.EventID = C.EventID AND e.IsActive = 1
    LEFT JOIN dbo.Users U ON U.UserID = C.UserID_InsertFirst
    LEFT JOIN dbo.Users EU ON EU.UserID = C.UserID_LastUpdate
    WHERE C.EventID = @EventID AND C.IsActive = 1 AND (
          (@LegacySeriesOnly = 1 AND COALESCE(e.RecurrenceType, 'NONE') <> 'NONE' AND @OriginalStart IS NULL AND C.OriginalStart IS NULL)
          OR (@LegacySeriesOnly = 0 AND (
              (COALESCE(e.RecurrenceType, 'NONE') = 'NONE' AND @OriginalStart IS NULL AND C.OriginalStart IS NULL)
              OR (e.RecurrenceType <> 'NONE' AND C.OriginalStart = @OriginalStart))))
    ORDER BY C.CommentID;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_GetEventAttachments
    @EventID bigint,
    @OriginalStart datetime2(0) = NULL,
    @LegacySeriesOnly BIT = 0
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
    INNER JOIN dbo.CalendarEvents e ON e.EventID = a.EventID AND e.IsActive = 1
    LEFT JOIN dbo.Users u ON u.UserID = a.UserID_InsertFirst
    LEFT JOIN dbo.Users editor ON editor.UserID = a.UserID_LastUpdate
    WHERE a.EventID = @EventID AND a.IsActive = 1
      AND (
          (@LegacySeriesOnly = 1 AND COALESCE(e.RecurrenceType, 'NONE') <> 'NONE' AND @OriginalStart IS NULL AND a.OriginalStart IS NULL)
          OR (@LegacySeriesOnly = 0 AND (
              (COALESCE(e.RecurrenceType, 'NONE') = 'NONE' AND @OriginalStart IS NULL AND a.OriginalStart IS NULL)
              OR (e.RecurrenceType <> 'NONE' AND a.OriginalStart = @OriginalStart))))
    ORDER BY a.CalendarEventAttachmentID;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_AddEventComment
    @EventID     BIGINT,
    @CommentText NVARCHAR(2000),
    @UserID      INT,
    @OriginalStart DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ValidOccurrence BIT;
    EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = @UserID, @EventID = @EventID,
         @OriginalStart = @OriginalStart, @ValidateScope = 1, @RequiredPermission = N'CALENDAR_COMMENT_ADD', @Valid = @ValidOccurrence OUTPUT;
    IF COALESCE(@ValidOccurrence, 0) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'محدودهٔ وقوع معتبر نیست یا دسترسی مجاز نیست.' AS Message; RETURN; END;

    SET @CommentText = NULLIF(LTRIM(RTRIM(@CommentText)), N'');
    IF @CommentText IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'متنِ توضیح خالی است.' AS Message; RETURN; END
    IF NOT EXISTS (SELECT 1 FROM dbo.CalendarEvents WHERE EventID = @EventID AND IsActive = 1)
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'رویداد یافت نشد.' AS Message; RETURN; END

    INSERT INTO dbo.CalendarEventComments (EventID, CommentText, UserID_InsertFirst, OriginalStart) VALUES (@EventID, @CommentText, @UserID, @OriginalStart);
    SELECT CAST(1 AS BIT) AS Success, N'توضیح ثبت شد.' AS Message, CAST(SCOPE_IDENTITY() AS BIGINT) AS CommentID;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_UpdateEventComment
    @CommentID   BIGINT,
    @EventID     BIGINT,
    @CommentText NVARCHAR(2000),
    @UserID      INT,
    @OriginalStart DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ValidOccurrence BIT;
    EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = @UserID, @EventID = @EventID,
         @OriginalStart = @OriginalStart, @ValidateScope = 1, @RequiredPermission = N'CALENDAR_COMMENT_EDIT', @Valid = @ValidOccurrence OUTPUT;
    IF COALESCE(@ValidOccurrence, 0) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'محدودهٔ وقوع معتبر نیست یا دسترسی مجاز نیست.' AS Message; RETURN; END;

    SET @CommentText = NULLIF(LTRIM(RTRIM(@CommentText)), N'');
    IF @CommentText IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'متنِ توضیح خالی است.' AS Message; RETURN; END
    UPDATE C
    SET CommentText = @CommentText, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    FROM dbo.CalendarEventComments C
    INNER JOIN dbo.CalendarEvents E ON E.EventID = C.EventID AND E.IsActive = 1
    WHERE C.CommentID = @CommentID AND C.EventID = @EventID AND C.IsActive = 1 AND (C.OriginalStart = @OriginalStart OR (C.OriginalStart IS NULL AND @OriginalStart IS NULL));
    IF @@ROWCOUNT = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'توضیح یافت نشد.' AS Message; RETURN; END
    SELECT CAST(1 AS BIT) AS Success, N'توضیح ویرایش شد.' AS Message;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_AddEventAttachment
    @EventID       BIGINT,
    @FileName      NVARCHAR(255),
    @FileExtension NVARCHAR(20) = NULL,
    @FileSize      BIGINT,
    @FilePath      NVARCHAR(1000),
    @UserID        INT,
    @Description   NVARCHAR(500) = NULL,
    @OriginalStart DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ValidOccurrence BIT;
    EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = @UserID, @EventID = @EventID,
         @OriginalStart = @OriginalStart, @ValidateScope = 1, @Valid = @ValidOccurrence OUTPUT;
    IF COALESCE(@ValidOccurrence, 0) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'محدودهٔ وقوع معتبر نیست یا دسترسی مجاز نیست.' AS Message; RETURN; END;

    DECLARE @Creator INT, @Owner INT, @Unit INT;
    SELECT @Creator = CreatedByUserID, @Owner = OwnerUserID, @Unit = OrganizationalUnitID FROM dbo.CalendarEvents WHERE EventID = @EventID AND IsActive = 1;
    IF @Creator IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'رویداد یافت نشد.' AS Message; RETURN; END
    IF @UserID IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT (EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_EDIT')) OR EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_CREATE')))
       OR (@UserID <> @Creator AND (@Owner IS NULL OR @UserID <> @Owner)
       AND NOT (@Unit IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.fn_UserActiveUnits(@UserID) uu WHERE uu.UnitID = @Unit)
                AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_UNIT_MANAGE'))))
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'فقط ایجادکننده یا مالکِ رویداد می‌تواند فایل ضمیمه کند.' AS Message; RETURN; END

    INSERT INTO dbo.CalendarEventAttachments (EventID, FileName, FileExtension, FileSize, FilePath, UserID_InsertFirst, Description, OriginalStart)
    VALUES (@EventID, @FileName, @FileExtension, @FileSize, @FilePath, @UserID, NULLIF(LTRIM(RTRIM(@Description)), N''), @OriginalStart);
    SELECT CAST(1 AS BIT) AS Success, N'فایل ضمیمه شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS CalendarEventAttachmentID;
END
GO

ALTER PROCEDURE dbo.sp_Calendar_UpdateEventAttachmentDescription
    @CalendarEventAttachmentID INT,
    @EventID     BIGINT,
    @Description NVARCHAR(500) = NULL,
    @UserID      INT,
    @OriginalStart DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ValidOccurrence BIT;
    EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = @UserID, @EventID = @EventID,
         @OriginalStart = @OriginalStart, @ValidateScope = 1, @Valid = @ValidOccurrence OUTPUT;
    IF COALESCE(@ValidOccurrence, 0) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'محدودهٔ وقوع معتبر نیست یا دسترسی مجاز نیست.' AS Message; RETURN; END;

    DECLARE @Creator INT, @Owner INT, @Unit INT;
    SELECT @Creator = CreatedByUserID, @Owner = OwnerUserID, @Unit = OrganizationalUnitID FROM dbo.CalendarEvents WHERE EventID = @EventID AND IsActive = 1;
    IF @Creator IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'رویداد یافت نشد.' AS Message; RETURN; END
    IF @UserID IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID = @UserID AND IsActive = 1 AND IsLocked = 0)
       OR NOT (EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_EDIT')) OR EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_CREATE')))
       OR (@UserID <> @Creator AND (@Owner IS NULL OR @UserID <> @Owner)
       AND NOT (@Unit IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.fn_UserActiveUnits(@UserID) uu WHERE uu.UnitID = @Unit)
                AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_UNIT_MANAGE'))))
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'فقط ایجادکننده یا مالکِ رویداد می‌تواند این کار را انجام دهد.' AS Message; RETURN; END
    UPDATE dbo.CalendarEventAttachments
    SET Description = NULLIF(LTRIM(RTRIM(@Description)), N''), Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE CalendarEventAttachmentID = @CalendarEventAttachmentID AND EventID = @EventID AND IsActive = 1 AND (OriginalStart = @OriginalStart OR (OriginalStart IS NULL AND @OriginalStart IS NULL));
    IF @@ROWCOUNT = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'ضمیمه یافت نشد.' AS Message; RETURN; END
    SELECT CAST(1 AS BIT) AS Success, N'توضیحِ ضمیمه ثبت شد.' AS Message;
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
    DECLARE @ValidOccurrence BIT;
    EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = @UserID, @EventID = @EventID,
         @OriginalStart = @OriginalStart, @ValidateScope = 1, @Valid = @ValidOccurrence OUTPUT;
    IF COALESCE(@ValidOccurrence, 0) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'محدودهٔ وقوع معتبر نیست یا دسترسی مجاز نیست.' AS Message; RETURN; END;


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

CREATE OR ALTER PROCEDURE dbo.sp_Calendar_DeleteEventComment
    @CommentID BIGINT,
    @EventID BIGINT,
    @UserID INT,
    @OriginalStart DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ValidOccurrence BIT;
    EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = @UserID, @EventID = @EventID,
         @OriginalStart = @OriginalStart, @ValidateScope = 1, @RequiredPermission = N'CALENDAR_COMMENT_EDIT', @Valid = @ValidOccurrence OUTPUT;
    IF COALESCE(@ValidOccurrence, 0) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'محدودهٔ وقوع معتبر نیست یا دسترسی مجاز نیست.' AS Message; RETURN; END;

    UPDATE dbo.CalendarEventComments
    SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE CommentID = @CommentID AND EventID = @EventID AND IsActive = 1
      AND (OriginalStart = @OriginalStart OR (OriginalStart IS NULL AND @OriginalStart IS NULL));
    IF @@ROWCOUNT = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'توضیح در این وقوع یافت نشد.' AS Message; RETURN; END;
    SELECT CAST(1 AS BIT) AS Success, N'توضیح حذف شد.' AS Message;
END
GO
