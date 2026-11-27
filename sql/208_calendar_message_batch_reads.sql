CREATE OR ALTER PROCEDURE dbo.sp_GetCalendarEventAttendeesBatch
    @Ids nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        a.CalendarEventAttendeeID,
        a.EventID,
        a.UserID,
        dbo.fn_GetUserFullName(u.FirstName, u.LastName, u.UserName) AS FullName,
        a.RelationType,
        a.ResponseStatus,
        a.ResponseDate,
        a.PreviousResponseStatus,
        a.PreviousResponseDate,
        a.InviteIsUpdate,
        rem.OffsetMinutes AS ReminderOffsetMinutes
    FROM dbo.CalendarEventAttendees a
    LEFT JOIN dbo.Users u ON u.UserID = a.UserID
    LEFT JOIN dbo.Reminders rem
        ON rem.EntityType = N'CALENDAR_EVENT' AND rem.EntityID = a.EventID
       AND rem.UserID = a.UserID AND rem.IsActive = 1
    WHERE a.EventID IN (SELECT TRY_CONVERT(bigint, [value]) FROM OPENJSON(@Ids)) AND a.IsActive = 1
    ORDER BY CASE a.RelationType WHEN N'ORGANIZER' THEN 0 ELSE 1 END, FullName;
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
               WHEN 'MESSAGE' THEN CONCAT(m.MessageNumber, CASE WHEN m.Subject IS NOT NULL THEN N' — ' + m.Subject END)
           END AS DisplayName
    FROM dbo.CalendarEventLinks l
    LEFT JOIN dbo.CrmParties pa ON l.LinkType = 'PARTY' AND pa.PartyID = l.EntityID
    LEFT JOIN dbo.CrmPersons pe ON l.LinkType = 'PERSON' AND pe.PersonID = l.EntityID
    LEFT JOIN dbo.Projects pr ON l.LinkType = 'PROJECT' AND pr.ProjectID = l.EntityID
    LEFT JOIN dbo.Messages m ON l.LinkType = 'MESSAGE' AND m.MessageID = l.EntityID
    WHERE l.EventID IN (SELECT TRY_CONVERT(bigint, [value]) FROM OPENJSON(@Ids)) AND l.IsActive = 1
    ORDER BY CASE l.LinkType WHEN 'PROJECT' THEN 1 WHEN 'MESSAGE' THEN 2 WHEN 'PARTY' THEN 3 ELSE 4 END, l.CalendarEventLinkID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetMessageCommentAttachmentsBatch
    @Ids nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        MCA.MessageCommentAttachmentID,
        MCA.MessageCommentID,
        MCA.FileName,
        MCA.FileExtension,
        MCA.FileSize,
        MCA.FilePath,
        MCA.CreateDate,
        MCA.CreateUser,
        LTRIM(CONCAT(U.FirstName, N' ', U.LastName)) AS CreateUserName
    FROM dbo.MessageCommentAttachments MCA
    LEFT JOIN dbo.Users U ON U.UserID = MCA.CreateUser
    WHERE MCA.MessageCommentID IN (SELECT TRY_CONVERT(int, [value]) FROM OPENJSON(@Ids))
    ORDER BY MCA.MessageCommentAttachmentID;
END
GO
