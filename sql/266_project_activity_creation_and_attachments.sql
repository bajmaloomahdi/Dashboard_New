-- Patch 266: project event creation details and project-scoped interaction attachments.
GO
-- پچِ ۱۳۸: رویدادهایِ مرتبط با یک پروژه برایِ تبِ «رویدادها» (همان ستون‌هایِ sp_GetCalendarEvents برایِ بسطِ تکرار).
-- برنامه فقط برایِ سازنده/عضوِ پروژه صدا می‌زند؛ رویدادِ خصوصی برایِ غیرِ شرکت‌کننده «مشغول» است.
ALTER PROCEDURE dbo.sp_Calendar_GetProjectEvents
    @ProjectID BIGINT,
    @FromDate  DATETIME2(0),
    @ToDate    DATETIME2(0),
    @ViewerID  INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        e.EventID,
        CASE WHEN vp.HideDetails = 1 THEN N'مشغول' ELSE e.Title END AS Title,
        CASE WHEN vp.HideDetails = 1 THEN NULL ELSE e.Description END AS Description,
        e.StartDateTime, e.EndDateTime, e.IsAllDay, e.Color, e.Status,
        e.RecurrenceType, e.RecurrenceInterval, e.RecurrenceWeekDays, e.RecurrenceEndDate,
        CASE WHEN vp.HideDetails = 1 THEN NULL ELSE e.CreatedByUserID END AS CreatedByUserID,
        CASE WHEN vp.HideDetails = 1 THEN NULL ELSE e.OwnerUserID END AS OwnerUserID,
        CASE WHEN vp.HideDetails = 1 THEN NULL ELSE e.OrganizationalUnitID END AS OrganizationalUnitID, e.IsPrivate,
        vp.IsParticipant AS ViewerIsParticipant,
        CAST(vp.HideDetails AS BIT) AS IsBusyOnly,
        CASE WHEN vp.HideDetails = 1 THEN NULL ELSE dbo.fn_GetUserFullName(cu.FirstName, cu.LastName, cu.UserName) END AS CreatorName,
        CASE WHEN vp.HideDetails = 1 THEN NULL ELSE dbo.fn_GetUserFullName(ou.FirstName, ou.LastName, ou.UserName) END AS OwnerName,
        CAST(CASE WHEN e.CreatedByUserID = @ViewerID OR e.OwnerUserID = @ViewerID THEN 1 ELSE 0 END AS BIT) AS CanManage,
        CASE
            WHEN e.CreatedByUserID = @ViewerID THEN N'CREATOR'
            WHEN e.OwnerUserID = @ViewerID THEN N'OWNER'
            WHEN att.CalendarEventAttendeeID IS NOT NULL THEN N'ATTENDEE'
            ELSE N'NONE'
        END AS MyRelation,
        att.ResponseStatus AS MyResponseStatus,
        rem.OffsetMinutes  AS MyReminderOffsetMinutes,
        CASE WHEN vp.HideDetails = 0 THEN e.Date_InsertFirst END AS Date_InsertFirst,
        CASE WHEN vp.HideDetails = 0 THEN NULLIF(TRIM(CONCAT_WS(N' ',
            NULLIF(TRIM(cu.FirstName), N''), NULLIF(TRIM(cu.LastName), N''))), N'') END AS CreatedByFullName
    FROM dbo.CalendarEvents e
    INNER JOIN dbo.CalendarEventLinks l ON l.EventID = e.EventID AND l.LinkType = 'PROJECT' AND l.EntityID = @ProjectID AND l.IsActive = 1
    LEFT JOIN dbo.Users cu ON cu.UserID = e.CreatedByUserID
    LEFT JOIN dbo.Users ou ON ou.UserID = e.OwnerUserID
    LEFT JOIN dbo.CalendarEventAttendees att ON att.EventID = e.EventID AND att.UserID = @ViewerID AND att.IsActive = 1
    LEFT JOIN dbo.Reminders rem ON rem.EntityType = N'CALENDAR_EVENT' AND rem.EntityID = e.EventID AND rem.UserID = @ViewerID AND rem.IsActive = 1
    CROSS APPLY (SELECT CAST(CASE WHEN e.CreatedByUserID = @ViewerID OR e.OwnerUserID = @ViewerID OR att.CalendarEventAttendeeID IS NOT NULL
                    THEN 1 ELSE 0 END AS BIT) AS IsParticipant) vpp
    CROSS APPLY (SELECT vpp.IsParticipant, CAST(CASE WHEN e.IsPrivate = 1 AND vpp.IsParticipant = 0 THEN 1 ELSE 0 END AS BIT) AS HideDetails) vp
    WHERE e.IsActive = 1
      AND (
            (e.RecurrenceType = N'NONE' AND e.StartDateTime <= @ToDate AND e.EndDateTime >= @FromDate)
            OR
            (e.RecurrenceType <> N'NONE' AND e.StartDateTime <= @ToDate
             AND (e.RecurrenceEndDate IS NULL OR e.RecurrenceEndDate >= CAST(@FromDate AS DATE)))
          )
    ORDER BY e.StartDateTime;
END
GO
ALTER PROCEDURE dbo.sp_Crm_GetInteractionAttachments
    @InteractionID           INT = NULL,
    @PartyID                 INT = NULL,
    @PersonID                INT = NULL,
    @InteractionAttachmentID INT = NULL,
    @ProjectID               BIGINT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT a.InteractionAttachmentID, a.InteractionID, a.FileName, a.FileExtension, a.FileSize, a.FilePath, a.Description,
           a.Date_InsertFirst, a.UserID_InsertFirst,
           (u.FirstName + N' ' + u.LastName) AS CreatedByName,
           CONVERT(varchar(19), a.Date_LastUpdate, 120) AS EditedAt,
           dbo.fn_GetUserFullName(editor.FirstName, editor.LastName, editor.UserName) AS EditedByName
    FROM dbo.CrmInteractionAttachments a
    JOIN dbo.CrmInteractions i ON i.InteractionID = a.InteractionID
    LEFT JOIN dbo.Users u ON u.UserID = a.UserID_InsertFirst
    LEFT JOIN dbo.Users editor ON editor.UserID = a.UserID_LastUpdate
    WHERE (@InteractionID           IS NULL OR a.InteractionID = @InteractionID)
      AND (@PartyID                 IS NULL OR i.PartyID = @PartyID)
      AND (@PersonID                IS NULL OR i.PersonID = @PersonID)
      AND (@ProjectID               IS NULL OR i.ProjectID = @ProjectID)
      AND (@InteractionAttachmentID IS NULL OR a.InteractionAttachmentID = @InteractionAttachmentID)
    ORDER BY a.InteractionID, a.InteractionAttachmentID;
END
GO
