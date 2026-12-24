-- Patch 263: expose existing CRM titles in seven read procedures.
GO
ALTER PROCEDURE dbo.sp_Crm_GetPartyRelations
    @PartyID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.RelationID, r.PartyID, r.PersonID, r.PositionID, r.IsPrimaryContact, r.IsActive,
           r.Date_InsertFirst, r.UserID_InsertFirst, r.Date_LastUpdate, r.UserID_LastUpdate,
           per.FirstName AS PersonFirstName, per.LastName AS PersonLastName,
           LTRIM(per.FirstName + N' ' + per.LastName) AS PersonName,
           (
               SELECT STRING_AGG(pos.DisplayName, N'، ') WITHIN GROUP (ORDER BY CASE WHEN pos.SortOrder > 0 THEN pos.SortOrder ELSE CAST(pos.Code AS INT) END, CAST(pos.Code AS INT), pos.PositionID)
               FROM dbo.CrmPartyPersonRelationPositions rp
               JOIN dbo.CrmPositions pos ON pos.PositionID = rp.PositionID
               WHERE rp.RelationID = r.RelationID
           ) AS PositionName,
           (
               SELECT STRING_AGG(cr.DisplayName, N'، ') WITHIN GROUP (ORDER BY CASE WHEN cr.SortOrder > 0 THEN cr.SortOrder ELSE TRY_CONVERT(int,cr.Code) END, TRY_CONVERT(int,cr.Code), cr.ContactRoleID)
               FROM dbo.CrmPartyPersonRelationRoles rr
               JOIN dbo.CrmContactRoles cr ON cr.ContactRoleID = rr.RoleID
               WHERE rr.RelationID = r.RelationID
           ) AS RoleNames,
           ph.ContactValue AS PrimaryPhone, ph.Extension AS PrimaryPhoneExtension, ph.TypeName AS PrimaryPhoneType,
           ti.DisplayName AS PersonTitleName
    FROM dbo.CrmPartyPersonRelations r
    JOIN dbo.CrmPersons per ON per.PersonID = r.PersonID
    LEFT JOIN dbo.CrmTitles ti ON ti.TitleID = per.TitleID
    -- شمارهٔ تماسِ اصلیِ مخاطب: موبایل/تلفنِ فعالِ خودِ شخص یا تماس‌هایِ همین طرف‌حساب که به او مرتبط شده‌اند؛
    -- اولویت با «تماسِ اصلی»، بعد شمارهٔ خودِ شخص، بعد موبایل.
    OUTER APPLY (
        SELECT TOP 1 c.ContactValue, c.Extension, LTRIM(RTRIM(t.DisplayName)) AS TypeName
        FROM dbo.CrmContacts c
        JOIN dbo.CrmContactTypes t ON t.ContactTypeID = c.ContactTypeID AND LTRIM(RTRIM(t.DisplayName)) IN (N'موبایل', N'تلفن')
        WHERE c.IsActive = 1
          AND (c.PersonID = r.PersonID OR (c.PartyID = r.PartyID AND c.RelatedPersonID = r.PersonID))
        ORDER BY c.IsPrimary DESC, CASE WHEN c.PersonID = r.PersonID THEN 0 ELSE 1 END,
                 CASE WHEN LTRIM(RTRIM(t.DisplayName)) = N'موبایل' THEN 0 ELSE 1 END, c.ContactID
    ) ph
    WHERE r.PartyID = @PartyID
    ORDER BY r.IsPrimaryContact DESC, r.RelationID;
END
GO
ALTER PROCEDURE dbo.sp_Crm_GetInteractions
    @PartyID            INT           = NULL,
    @PersonID           INT           = NULL,
    @Type                NVARCHAR(20)  = NULL,
    @InteractionTypeID  INT           = NULL,
    @Status              NVARCHAR(20)  = NULL,
    @ProjectID           BIGINT        = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.InteractionID, i.InteractionType, i.InteractionTypeID, it.DisplayName AS InteractionTypeDisplayName,
           i.PartyID, i.PersonID, i.ProjectID, proj.ProjectTitle AS ProjectTitle,
           i.Subject, i.Description, i.Outcome,
           i.InteractionDate, i.Status, i.FollowUpOfID, i.OwnerUserID, i.IsActive,
           i.Date_InsertFirst, i.UserID_InsertFirst, i.Date_LastUpdate, i.UserID_LastUpdate,
           LTRIM(per.FirstName + N' ' + per.LastName) AS PersonName,
           (u.FirstName + N' ' + u.LastName)     AS OwnerName,
           (cu.FirstName + N' ' + cu.LastName)   AS CreatedByName,
           p.OfficialName                        AS PartyName,
           fo.Subject                            AS FollowUpOfSubject,
           ti.DisplayName AS PersonTitleName
    FROM dbo.CrmInteractions i
    LEFT JOIN dbo.CrmParties p ON p.PartyID = i.PartyID -- تعاملِ مستقیمِ مخاطب طرف‌حساب ندارد
    JOIN dbo.CrmInteractionTypes it ON it.InteractionTypeID = i.InteractionTypeID
    LEFT JOIN dbo.CrmPersons per ON per.PersonID = i.PersonID
    LEFT JOIN dbo.CrmTitles ti ON ti.TitleID = per.TitleID
    LEFT JOIN dbo.Users u ON u.UserID = i.OwnerUserID
    LEFT JOIN dbo.Users cu ON cu.UserID = i.UserID_InsertFirst
    LEFT JOIN dbo.CrmInteractions fo ON fo.InteractionID = i.FollowUpOfID
    LEFT JOIN dbo.Projects proj ON proj.ProjectID = i.ProjectID
    WHERE (@PartyID  IS NULL OR i.PartyID  = @PartyID)
      AND (@PersonID IS NULL OR i.PersonID = @PersonID)
      AND (@Type     IS NULL OR i.InteractionType = @Type)
      AND (@InteractionTypeID IS NULL OR i.InteractionTypeID = @InteractionTypeID)
      AND (@Status   IS NULL OR i.Status = @Status)
      AND (@ProjectID IS NULL OR i.ProjectID = @ProjectID)
    ORDER BY i.InteractionDate DESC, i.InteractionID DESC;
END
GO
ALTER PROCEDURE dbo.sp_Crm_GetContacts
    @PartyID  INT = NULL,
    @PersonID INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT c.ContactID, c.PartyID, c.PersonID, c.ContactTypeID, c.ContactValue, c.Extension, c.Description,
           c.IsPrimary, c.IsActive, c.RelatedPersonID,
           c.Date_InsertFirst, c.UserID_InsertFirst, c.Date_LastUpdate, c.UserID_LastUpdate,
           ct.DisplayName AS ContactTypeName,
           LTRIM(rp.FirstName + N' ' + rp.LastName) AS RelatedPersonName,
           ti.DisplayName AS RelatedPersonTitleName
    FROM dbo.CrmContacts c
    JOIN dbo.CrmContactTypes ct ON ct.ContactTypeID = c.ContactTypeID
    LEFT JOIN dbo.CrmPersons rp ON rp.PersonID = c.RelatedPersonID
    LEFT JOIN dbo.CrmTitles ti ON ti.TitleID = rp.TitleID
    WHERE (@PartyID IS NOT NULL AND c.PartyID = @PartyID)
       OR (@PersonID IS NOT NULL AND c.PersonID = @PersonID)
    ORDER BY c.IsPrimary DESC, c.ContactID;
END
GO
ALTER PROCEDURE dbo.sp_Calendar_GetEventLinks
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
           END AS DisplayName,
           ti.DisplayName AS PersonTitleName
    FROM dbo.CalendarEventLinks l
    LEFT JOIN dbo.CrmParties pa ON l.LinkType = 'PARTY' AND pa.PartyID = l.EntityID
    LEFT JOIN dbo.CrmPersons pe ON l.LinkType = 'PERSON' AND pe.PersonID = l.EntityID
    LEFT JOIN dbo.CrmTitles ti ON ti.TitleID = pe.TitleID
    LEFT JOIN dbo.Projects pr ON l.LinkType = 'PROJECT' AND pr.ProjectID = l.EntityID
    LEFT JOIN dbo.Messages m ON l.LinkType = 'MESSAGE' AND m.MessageID = l.EntityID
    LEFT JOIN dbo.CrmInteractions i ON i.InteractionID = l.CrmInteractionID
    WHERE l.IsActive = 1 AND (l.EventID = @EventID OR (l.CrmInteractionID = @CrmInteractionID))
    ORDER BY CASE l.LinkType WHEN 'PROJECT' THEN 1 WHEN 'MESSAGE' THEN 2 WHEN 'PARTY' THEN 3 ELSE 4 END, l.CalendarEventLinkID;
END
GO
ALTER PROCEDURE dbo.sp_Calendar_GetEventLinksBatch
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
           END AS DisplayName,
           ti.DisplayName AS PersonTitleName
    FROM dbo.CalendarEventLinks l
    LEFT JOIN dbo.CrmParties pa ON l.LinkType = 'PARTY' AND pa.PartyID = l.EntityID
    LEFT JOIN dbo.CrmPersons pe ON l.LinkType = 'PERSON' AND pe.PersonID = l.EntityID
    LEFT JOIN dbo.CrmTitles ti ON ti.TitleID = pe.TitleID
    LEFT JOIN dbo.Projects pr ON l.LinkType = 'PROJECT' AND pr.ProjectID = l.EntityID
    LEFT JOIN dbo.Messages m ON l.LinkType = 'MESSAGE' AND m.MessageID = l.EntityID
    LEFT JOIN dbo.CrmInteractions i ON i.InteractionID = l.CrmInteractionID
    WHERE l.EventID IN (SELECT TRY_CONVERT(bigint, [value]) FROM OPENJSON(@Ids)) AND l.IsActive = 1
    ORDER BY CASE l.LinkType WHEN 'PROJECT' THEN 1 WHEN 'MESSAGE' THEN 2 WHEN 'PARTY' THEN 3 ELSE 4 END, l.CalendarEventLinkID;
END
GO
ALTER PROCEDURE dbo.sp_Gs_Search
    @UserID    INT,
    @Group     NVARCHAR(20),
    @Query     NVARCHAR(100),        -- normalized by PersianNormalizer (not escaped)
    @QueryLike NVARCHAR(400),        -- normalized + LIKE-escaped
    @T1 NVARCHAR(400) = NULL, @T2 NVARCHAR(400) = NULL, @T3 NVARCHAR(400) = NULL,
    @T4 NVARCHAR(400) = NULL, @T5 NVARCHAR(400) = NULL, @T6 NVARCHAR(400) = NULL,   -- LIKE-escaped tokens (AND)
    @Digits    NVARCHAR(50) = NULL,  -- digits-only query (>= 4 digits) for phone matching
    @Top       INT = 5
AS
BEGIN
    SET NOCOUNT ON;
    SET LOCK_TIMEOUT 2000;

    -- PRIVACY (audit finding 2): the search text must not be kept as a sniffed ParameterCompiledValue
    -- in the plan cache or Query Store. Parameters are copied once into local variables (plain scalar
    -- assignments), only the locals are used below, and the search statement is compiled with
    -- OPTIMIZE FOR UNKNOWN so that not even a statement-level recompile sniffs their values.
    DECLARE @vUserID INT = @UserID, @vGroup NVARCHAR(20) = @Group,
            @vQuery NVARCHAR(100) = @Query, @vQueryLike NVARCHAR(400) = @QueryLike,
            @vT1 NVARCHAR(400) = @T1, @vT2 NVARCHAR(400) = @T2, @vT3 NVARCHAR(400) = @T3,
            @vT4 NVARCHAR(400) = @T4, @vT5 NVARCHAR(400) = @T5, @vT6 NVARCHAR(400) = @T6,
            @vDigits NVARCHAR(50) = @Digits, @vTop INT = @Top;
    DECLARE @vValid BIT = CASE WHEN @vQuery IS NOT NULL AND LEN(@vQuery) >= 1 AND @vQueryLike IS NOT NULL THEN 1 ELSE 0 END;

    IF @vTop IS NULL OR @vTop < 1 SET @vTop = 1;
    IF @vTop > 50 SET @vTop = 50;

    DECLARE @allowed BIT = 0;

    IF @vValid = 1 AND @vGroup = N'crm'
       AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID = @vUserID AND u.IsActive = 1)
       AND EXISTS (SELECT 1
                   FROM dbo.RolePermissions rp
                   JOIN dbo.Permissions p ON p.PermissionID = rp.PermissionID
                   JOIN dbo.UserRoles ur  ON ur.RoleID = rp.RoleID
                   JOIN dbo.Roles r       ON r.RoleID = ur.RoleID
                   WHERE ur.UserID = @vUserID AND p.PermissionCode = N'CRM_VIEW'
                     AND p.IsActive = 1 AND rp.IsActive = 1 AND rp.CanAccess = 1 AND ur.IsActive = 1 AND r.IsActive = 1)
        SET @allowed = 1;

    ;WITH cand AS (
        /* ---- parties ---- */
        SELECT N'party' AS ItemType, p.PartyID AS ItemID,
               COALESCE(NULLIF(p.OfficialName, N''), p.TradeName, N'') AS Title,
               p.TradeName AS Sub1, p.PartyNature AS Sub2,
               N'party' AS TargetType, p.PartyID AS TargetID,
               CAST(CASE WHEN p.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsInactive,
               COALESCE(p.Date_LastUpdate, p.Date_InsertFirst) AS SortDate,
               dbo.fn_Gs_Normalize(p.OfficialName) AS N1, dbo.fn_Gs_Normalize(p.TradeName) AS N2,
               dbo.fn_Gs_Normalize(p.IdentifierNumber) AS C1, dbo.fn_Gs_Normalize(p.RegistrationNumber) AS C2,
               dbo.fn_Gs_Normalize(p.EconomicCode) AS C3, CAST(NULL AS NVARCHAR(400)) AS Dg, 1 AS TypeOrder
        FROM dbo.CrmParties p
        WHERE @allowed = 1
        UNION ALL
        /* ---- persons ---- */
        SELECT N'person', pe.PersonID, LTRIM(RTRIM(pe.FirstName + N' ' + pe.LastName)), NULL, NULL,
               N'person', pe.PersonID, CAST(CASE WHEN pe.IsActive = 0 THEN 1 ELSE 0 END AS BIT),
               COALESCE(pe.Date_LastUpdate, pe.Date_InsertFirst),
               dbo.fn_Gs_Normalize(pe.FirstName + N' ' + pe.LastName), NULL,
               dbo.fn_Gs_Normalize(pe.IdentifierNumber), NULL, NULL, NULL, 2
        FROM dbo.CrmPersons pe
        WHERE @allowed = 1
        UNION ALL
        /* ---- brands ---- */
        SELECT N'brand', b.BrandID, b.Name, NULL, NULL,
               N'brand', b.BrandID, CAST(CASE WHEN b.IsActive = 0 THEN 1 ELSE 0 END AS BIT),
               COALESCE(b.Date_LastUpdate, b.Date_InsertFirst),
               dbo.fn_Gs_Normalize(b.Name), NULL, NULL, NULL, NULL, NULL, 3
        FROM dbo.CrmBrands b
        WHERE @allowed = 1
        UNION ALL
        /* ---- addresses (title = owner). v1.2: besides the address text and postal code, the names of the
                province / county / city / municipal zone / neighbourhood the address points to are searchable
                (N2) and shown in the subtitle. Same rows and same CRM_VIEW gate as before - no new visibility. ---- */
        SELECT N'address', a.AddressID,
               COALESCE(NULLIF(op.OfficialName, N''), op.TradeName, LTRIM(RTRIM(ope.FirstName + N' ' + ope.LastName)), N''),
               at.DisplayName,
               LEFT(CONCAT_WS(NCHAR(0x060C) + N' ',
                    CASE WHEN gp.DisplayName <> ISNULL(gc.DisplayName, N'') THEN NULLIF(gp.DisplayName, N'') END,
                    CASE WHEN gk.DisplayName <> ISNULL(gc.DisplayName, N'') THEN NULLIF(gk.DisplayName, N'') END,
                    NULLIF(gc.DisplayName, N''),
                    NULLIF(a.AddressText, N'')), 90),
               CASE WHEN a.PartyID IS NOT NULL THEN N'party' ELSE N'person' END, COALESCE(a.PartyID, a.PersonID),
               CAST(CASE WHEN a.IsActive = 0 OR op.IsActive = 0 OR ope.IsActive = 0 THEN 1 ELSE 0 END AS BIT),
               COALESCE(a.Date_LastUpdate, a.Date_InsertFirst),
               dbo.fn_Gs_Normalize(a.AddressText),
               dbo.fn_Gs_Normalize(CONCAT_WS(N' ', gp.DisplayName, gk.DisplayName, gc.DisplayName, gz.DisplayName, gn.DisplayName)),
               dbo.fn_Gs_Normalize(a.PostalCode), NULL, NULL, NULL, 4
        FROM dbo.CrmAddresses a
        LEFT JOIN dbo.CrmParties op ON op.PartyID = a.PartyID
        LEFT JOIN dbo.CrmPersons ope ON ope.PersonID = a.PersonID
        LEFT JOIN dbo.CrmAddressTitles at ON at.AddressTitleID = a.AddressTitleID
        LEFT JOIN dbo.CrmProvinces gp ON gp.ProvinceID = a.ProvinceID
        LEFT JOIN dbo.CrmCounties gk ON gk.CountyID = a.CountyID
        LEFT JOIN dbo.CrmCities gc ON gc.CityID = a.CityID
        LEFT JOIN dbo.CrmMunicipalZones gz ON gz.MunicipalZoneID = a.MunicipalZoneID
        LEFT JOIN dbo.CrmNeighborhoods gn ON gn.NeighborhoodID = a.NeighborhoodID
        WHERE @allowed = 1
        UNION ALL
        /* ---- contacts (title = owner) ---- */
        SELECT N'contact', c.ContactID,
               COALESCE(NULLIF(op.OfficialName, N''), op.TradeName, LTRIM(RTRIM(ope.FirstName + N' ' + ope.LastName)), N''),
               ct.DisplayName, c.ContactValue,
               CASE WHEN c.PartyID IS NOT NULL THEN N'party' ELSE N'person' END, COALESCE(c.PartyID, c.PersonID),
               CAST(CASE WHEN c.IsActive = 0 OR op.IsActive = 0 OR ope.IsActive = 0 THEN 1 ELSE 0 END AS BIT),
               COALESCE(c.Date_LastUpdate, c.Date_InsertFirst),
               dbo.fn_Gs_Normalize(c.ContactValue), NULL, dbo.fn_Gs_Normalize(c.ContactValue), NULL, NULL,
               REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(dbo.fn_Gs_Normalize(c.ContactValue),
                   N' ', N''), N'-', N''), N'(', N''), N')', N''), N'.', N''), N'+', N''), N'/', N''), 5
        FROM dbo.CrmContacts c
        LEFT JOIN dbo.CrmParties op ON op.PartyID = c.PartyID
        LEFT JOIN dbo.CrmPersons ope ON ope.PersonID = c.PersonID
        LEFT JOIN dbo.CrmContactTypes ct ON ct.ContactTypeID = c.ContactTypeID
        WHERE @allowed = 1
        UNION ALL
        /* ---- interactions (target = party, or the person when it has no party; project data deliberately NOT read) ---- */
        SELECT N'interaction', i.InteractionID, i.Subject,
               COALESCE(NULLIF(op.OfficialName, N''), op.TradeName, LTRIM(RTRIM(ope.FirstName + N' ' + ope.LastName)), N''), CONVERT(NVARCHAR(10), i.InteractionDate, 120),
               CASE WHEN i.PartyID IS NOT NULL THEN N'party' ELSE N'person' END, COALESCE(i.PartyID, i.PersonID),
               CAST(CASE WHEN i.IsActive = 0 OR op.IsActive = 0 OR ope.IsActive = 0 THEN 1 ELSE 0 END AS BIT),
               i.InteractionDate,
               dbo.fn_Gs_Normalize(i.Subject), NULL, NULL, NULL, NULL, NULL, 6
        FROM dbo.CrmInteractions i
        LEFT JOIN dbo.CrmParties op ON op.PartyID = i.PartyID
        LEFT JOIN dbo.CrmPersons ope ON i.PartyID IS NULL AND ope.PersonID = i.PersonID
        WHERE @allowed = 1
    ),
    hay AS (
        SELECT cand.*,
               ISNULL(N1, N'') + N' ' + ISNULL(N2, N'') + N' ' + ISNULL(C1, N'') + N' ' + ISNULL(C2, N'') + N' ' + ISNULL(C3, N'') AS H
        FROM cand
    ),
    matched AS (
        SELECT hay.*,
               CASE
                   WHEN C1 = @vQuery OR C2 = @vQuery OR C3 = @vQuery
                        OR (@vDigits IS NOT NULL AND Dg = @vDigits)                                     THEN 1000
                   WHEN N1 = @vQuery OR N2 = @vQuery                                                      THEN 500
                   WHEN N1 LIKE @vQueryLike + N'%' OR N2 LIKE @vQueryLike + N'%'                          THEN 400
                   WHEN N1 LIKE N'% ' + @vQueryLike + N'%' OR N2 LIKE N'% ' + @vQueryLike + N'%'          THEN 300
                   WHEN N1 LIKE N'%' + @vQueryLike + N'%' OR N2 LIKE N'%' + @vQueryLike + N'%'            THEN 200
                   ELSE 100
               END AS Score
        FROM hay
        WHERE (
                  (@vT1 IS NULL OR H LIKE N'%' + @vT1 + N'%')
              AND (@vT2 IS NULL OR H LIKE N'%' + @vT2 + N'%')
              AND (@vT3 IS NULL OR H LIKE N'%' + @vT3 + N'%')
              AND (@vT4 IS NULL OR H LIKE N'%' + @vT4 + N'%')
              AND (@vT5 IS NULL OR H LIKE N'%' + @vT5 + N'%')
              AND (@vT6 IS NULL OR H LIKE N'%' + @vT6 + N'%')
              AND (@vT1 IS NOT NULL OR H LIKE N'%' + @vQueryLike + N'%')
              )
           OR (@vDigits IS NOT NULL AND Dg LIKE N'%' + @vDigits + N'%')
    ), ranked AS (
        SELECT TOP (@vTop + 1)
               ItemType, ItemID, Title, Sub1, Sub2, TargetType, TargetID, IsInactive, Score, TypeOrder, SortDate
        FROM matched
        ORDER BY Score DESC, IsInactive ASC, TypeOrder ASC, SortDate DESC, LEN(Title) ASC, ItemID ASC
    )
    -- The title is presentation metadata for the final bounded result set.
    SELECT r.ItemType, r.ItemID, r.Title, r.Sub1, r.Sub2, r.TargetType, r.TargetID, r.IsInactive, r.Score,
           ti.DisplayName AS PersonTitleName
    FROM ranked r
    LEFT JOIN dbo.CrmPersons pe ON r.TargetType=N'person' AND pe.PersonID=r.TargetID
    LEFT JOIN dbo.CrmTitles ti ON ti.TitleID=pe.TitleID
    ORDER BY r.Score DESC, r.IsInactive ASC, r.TypeOrder ASC, r.SortDate DESC, LEN(r.Title) ASC, r.ItemID ASC
    OPTION (OPTIMIZE FOR UNKNOWN);
END
GO
ALTER PROCEDURE dbo.sp_Crm_GetParties
    @SearchText      NVARCHAR(200) = NULL,
    @IsActive        BIT           = NULL,
    @DepartmentID    INT           = NULL,
    @PartyNature     NVARCHAR(20)  = NULL,
    @CooperationEnded BIT          = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.PartyID, p.PartyNature, p.CommercialRole, p.OfficialName, p.TradeName, p.RegistrationNumber, p.EconomicCode,
           p.IdentifierNumber, p.IdentifierDate, p.Description,
           p.DepartmentID, p.PartyTypeID, p.ActivityID, p.IsActive, p.CooperationEndedAt, -- پچِ ۱۱۹
           p.Identifier1, p.Identifier2, -- پچِ ۱۲۴
           p.Date_InsertFirst, p.UserID_InsertFirst, p.Date_LastUpdate, p.UserID_LastUpdate,
           NULLIF(LTRIM(RTRIM(CONCAT(creator.FirstName, N' ', creator.LastName))), N'') AS CreatedByName,
           ISNULL(p.OfficialName, N'') AS DisplayName,
           d.DisplayName AS DepartmentName,
           pt.DisplayName AS PartyTypeName,
           a.DisplayName AS ActivityName,
           -- پچِ ۱۱۵: همهٔ نوع‌ها و فعالیت‌هایِ طبقه‌بندی‌هایِ فعالِ طرف‌حساب (به ترتیبِ ثبت) برایِ ستون‌هایِ جدایِ گرید
           (SELECT N'[' + STRING_AGG(N'"' + STRING_ESCAPE(x.n, 'json') + N'"', N',') WITHIN GROUP (ORDER BY x.o) + N']'
              FROM (SELECT LTRIM(RTRIM(t.DisplayName)) AS n, MIN(c.ClassificationID) AS o
                      FROM dbo.CrmPartyClassifications c JOIN dbo.CrmPartyTypes t ON t.PartyTypeID = c.PartyTypeID
                     WHERE c.PartyID = p.PartyID AND c.IsActive = 1 GROUP BY LTRIM(RTRIM(t.DisplayName))) x) AS PartyTypeNames,
           (SELECT N'[' + STRING_AGG(N'"' + STRING_ESCAPE(x.n, 'json') + N'"', N',') WITHIN GROUP (ORDER BY x.o) + N']'
              FROM (SELECT LTRIM(RTRIM(t.DisplayName)) AS n, MIN(c.ClassificationID) AS o
                      FROM dbo.CrmPartyClassifications c JOIN dbo.CrmActivities t ON t.ActivityID = c.ActivityID
                     WHERE c.PartyID = p.PartyID AND c.IsActive = 1 GROUP BY LTRIM(RTRIM(t.DisplayName))) x) AS ActivityNames,
           (SELECT COUNT(DISTINCT pb.BrandID) FROM dbo.CrmPartyBrands pb
              WHERE pb.PartyID=p.PartyID AND ((pb.CommercialRelationship IN ('CUSTOMER','CRM_ONLY') AND pb.IsActive=1) OR
              ((pb.CommercialRelationship IS NULL OR pb.CommercialRelationship NOT IN ('CUSTOMER','CRM_ONLY')) AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories pbc WHERE pbc.PartyBrandID=pb.PartyBrandID AND pbc.IsActive=1)))) AS ActiveBrandCount,
           (SELECT N'['+STRING_AGG(CONVERT(nvarchar(max),N'"'+STRING_ESCAPE(b.Name,'json')+N'"'),N',')+N']'
              FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID WHERE pb.PartyID=p.PartyID AND (pb.IsActive=1 OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories d WHERE d.PartyBrandID=pb.PartyBrandID AND d.IsActive=1))) AS MarketBrandNames,
           (SELECT N'['+STRING_AGG(CONVERT(nvarchar(max),N'"'+STRING_ESCAPE(c.DisplayName,'json')+N'"'),N',')+N']'
              FROM dbo.CrmPartyProductCategories pc JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=pc.ProductCategoryID WHERE pc.PartyID=p.PartyID) AS MarketCategoryNames,
           (SELECT COUNT(*) FROM dbo.CrmAddresses ad WHERE ad.PartyID = p.PartyID AND ad.IsActive = 1) AS ActiveAddressCount,
           (SELECT COUNT(*) FROM dbo.CrmContacts c WHERE c.PartyID = p.PartyID AND c.IsActive = 1) AS ActiveContactCount,
           (SELECT COUNT(*) FROM dbo.CrmPartyClassifications pc WHERE pc.PartyID = p.PartyID AND pc.IsActive = 1) AS ClassificationCount,
           pc1.ContactValue AS PrimaryContactValue, pc1.Extension AS PrimaryContactExtension, pc1.TypeName AS PrimaryContactType, mobile.ContactValue AS PrimaryMobile,
           LTRIM(RTRIM(ISNULL(pcti.DisplayName + N' ', N'') + LTRIM(pcper.FirstName + N' ' + pcper.LastName))) AS PrimaryContactPersonName,
           pa1.ProvinceName AS PrimaryAddressProvince, pa1.CountyName AS PrimaryAddressCounty, pa1.CityName AS PrimaryAddressCity,
           NULLIF(pa1.AddressText, N'') AS PrimaryAddressText, pa1.TitleName AS PrimaryAddressTitle,
           pcti.DisplayName AS PrimaryContactTitleName,
           LTRIM(RTRIM(pcper.FirstName + N' ' + pcper.LastName)) AS PrimaryContactBareName
    FROM dbo.CrmParties p
    LEFT JOIN dbo.Users creator ON creator.UserID = p.UserID_InsertFirst
    LEFT JOIN dbo.CrmDepartments d ON d.DepartmentID = p.DepartmentID
    LEFT JOIN dbo.CrmPartyTypes pt ON pt.PartyTypeID = p.PartyTypeID
    LEFT JOIN dbo.CrmActivities a ON a.ActivityID = p.ActivityID
    -- تماسِ اصلی برایِ کارتِ فهرست: «تماسِ اصلی»ِ فعال، وگرنه موبایل، تلفن، ایمیل و بعد بقیه
    OUTER APPLY (
        SELECT TOP 1 c.ContactValue, c.Extension, LTRIM(RTRIM(t.DisplayName)) AS TypeName, c.RelatedPersonID
        FROM dbo.CrmContacts c
        JOIN dbo.CrmContactTypes t ON t.ContactTypeID = c.ContactTypeID
        WHERE c.PartyID = p.PartyID AND c.IsActive = 1
        ORDER BY c.IsPrimary DESC, CASE LTRIM(RTRIM(t.DisplayName)) WHEN N'موبایل' THEN 0 WHEN N'تلفن' THEN 1 WHEN N'ایمیل' THEN 2 ELSE 3 END, c.ContactID
    ) pc1
    OUTER APPLY (
        SELECT TOP (1) c.ContactValue
        FROM dbo.CrmContacts c
        JOIN dbo.CrmContactTypes t ON t.ContactTypeID = c.ContactTypeID
        WHERE c.IsActive = 1 AND c.PartyID = p.PartyID AND LTRIM(RTRIM(t.DisplayName)) = N'موبایل'
        ORDER BY c.IsPrimary DESC, c.ContactID
    ) mobile
    -- نامِ مخاطب بالایِ تماسِ اصلی: مخاطبی که همین تماس به او مرتبط است، وگرنه «مخاطبِ اصلی»ِ فعالِ طرف‌حساب
    OUTER APPLY (
        SELECT TOP 1 x.PersonID
        FROM (
            SELECT pc1.RelatedPersonID AS PersonID, 0 AS Ord WHERE pc1.RelatedPersonID IS NOT NULL
            UNION ALL
            SELECT r.PersonID, 1 FROM dbo.CrmPartyPersonRelations r
            WHERE r.PartyID = p.PartyID AND r.IsActive = 1 AND r.IsPrimaryContact = 1
        ) x
        ORDER BY x.Ord
    ) pcx
    LEFT JOIN dbo.CrmPersons pcper ON pcper.PersonID = pcx.PersonID
    LEFT JOIN dbo.CrmTitles pcti ON pcti.TitleID = pcper.TitleID
    -- آدرسِ اصلی برایِ نمایِ جدولی: اولین آدرسِ فعال (به ترتیبِ ثبت)
    OUTER APPLY (
        SELECT TOP 1 gp.DisplayName AS ProvinceName, gco.DisplayName AS CountyName, gc.DisplayName AS CityName, ad.AddressText, adt.DisplayName AS TitleName
        FROM dbo.CrmAddresses ad
        LEFT JOIN dbo.CrmProvinces gp ON gp.ProvinceID = ad.ProvinceID
        LEFT JOIN dbo.CrmCounties gco ON gco.CountyID = ad.CountyID -- پچِ ۱۱۸
        LEFT JOIN dbo.CrmCities gc ON gc.CityID = ad.CityID
        LEFT JOIN dbo.CrmAddressTitles adt ON adt.AddressTitleID = ad.AddressTitleID
        WHERE ad.PartyID = p.PartyID AND ad.IsActive = 1
        ORDER BY ad.AddressID
    ) pa1
    WHERE (@SearchText IS NULL OR @SearchText = N''
           OR p.OfficialName LIKE N'%' + @SearchText + N'%'
           OR p.TradeName LIKE N'%' + @SearchText + N'%'
           OR p.IdentifierNumber LIKE N'%' + @SearchText + N'%')
      AND (@IsActive IS NULL OR p.IsActive = @IsActive)
      AND (@DepartmentID IS NULL OR p.DepartmentID = @DepartmentID)
      AND (@PartyNature IS NULL OR p.PartyNature = @PartyNature)
      AND (@CooperationEnded IS NULL
           OR (@CooperationEnded = 1 AND p.CooperationEndedAt IS NOT NULL)
           OR (@CooperationEnded = 0 AND p.CooperationEndedAt IS NULL))
    ORDER BY p.Date_InsertFirst DESC;
END
GO
