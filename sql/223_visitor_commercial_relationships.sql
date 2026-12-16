-- Raga Visitor Phase 1. Depends on the enterprise CRM and Commerce schema through patch 222.
-- Existing brand links remain untyped. The CRM_VIEW and CRM_MANAGE_PARTIES grants are reused.
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;

IF OBJECT_ID(N'dbo.CrmParties',N'U') IS NULL OR OBJECT_ID(N'dbo.CrmPartyBrands',N'U') IS NULL
    OR OBJECT_ID(N'dbo.CrmProvinces',N'U') IS NULL OR OBJECT_ID(N'dbo.CrmCounties',N'U') IS NULL
    OR OBJECT_ID(N'dbo.CommerceProducts',N'U') IS NULL OR OBJECT_ID(N'dbo.CommerceOrders',N'U') IS NULL
    THROW 51000, 'Raga Visitor requires the enterprise CRM and Commerce schema.', 1;

IF COL_LENGTH(N'dbo.CrmParties',N'CommercialRole') IS NULL
    ALTER TABLE dbo.CrmParties ADD CommercialRole varchar(11) COLLATE Latin1_General_100_BIN2 NULL;

IF COL_LENGTH(N'dbo.CrmPartyBrands',N'CommercialRelationship') IS NULL
    ALTER TABLE dbo.CrmPartyBrands ADD CommercialRelationship varchar(11) COLLATE Latin1_General_100_BIN2 NULL;

IF COL_LENGTH(N'dbo.CrmPartyBrands',N'DirectSalesEnabled') IS NULL
    ALTER TABLE dbo.CrmPartyBrands ADD DirectSalesEnabled bit NOT NULL
        CONSTRAINT DF_CrmPartyBrands_DirectSalesEnabled DEFAULT (0);

IF COL_LENGTH(N'dbo.CrmPartyBrands',N'CommercialVersion') IS NULL
    ALTER TABLE dbo.CrmPartyBrands ADD CommercialVersion rowversion NOT NULL;
GO
IF OBJECT_ID(N'dbo.CK_CrmParties_CommercialRole',N'C') IS NULL
    ALTER TABLE dbo.CrmParties WITH CHECK ADD CONSTRAINT CK_CrmParties_CommercialRole CHECK (
        CommercialRole IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
        AND LEN(CommercialRole)=DATALENGTH(CommercialRole));

IF OBJECT_ID(N'dbo.UQ_CrmParties_Party_CommercialRole',N'UQ') IS NULL
    ALTER TABLE dbo.CrmParties ADD CONSTRAINT UQ_CrmParties_Party_CommercialRole UNIQUE (PartyID,CommercialRole);

IF OBJECT_ID(N'dbo.CK_CrmPartyBrands_CommercialRelationship',N'C') IS NULL
    ALTER TABLE dbo.CrmPartyBrands WITH CHECK ADD CONSTRAINT CK_CrmPartyBrands_CommercialRelationship CHECK (
        CommercialRelationship IN ('SUPPLIER','SALES_AGENT')
        AND LEN(CommercialRelationship)=DATALENGTH(CommercialRelationship));

IF OBJECT_ID(N'dbo.FK_CrmPartyBrands_Party_CommercialRole',N'F') IS NULL
    ALTER TABLE dbo.CrmPartyBrands WITH CHECK ADD CONSTRAINT FK_CrmPartyBrands_Party_CommercialRole
        FOREIGN KEY (PartyID,CommercialRelationship) REFERENCES dbo.CrmParties (PartyID,CommercialRole);

IF OBJECT_ID(N'dbo.CK_CrmPartyBrands_DirectSalesEnabled',N'C') IS NULL
    ALTER TABLE dbo.CrmPartyBrands WITH CHECK ADD CONSTRAINT CK_CrmPartyBrands_DirectSalesEnabled
        CHECK (DirectSalesEnabled=0 OR (CommercialRelationship IS NOT NULL AND CommercialRelationship='SUPPLIER'));

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.CrmPartyBrands') AND name=N'UX_CrmPartyBrands_CommercialSupplier')
    CREATE UNIQUE INDEX UX_CrmPartyBrands_CommercialSupplier ON dbo.CrmPartyBrands (BrandID)
        WHERE CommercialRelationship='SUPPLIER';

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.CrmPartyBrands') AND name=N'UX_CrmPartyBrands_TypedPartyBrand')
    CREATE UNIQUE INDEX UX_CrmPartyBrands_TypedPartyBrand ON dbo.CrmPartyBrands (PartyID,BrandID)
        WHERE CommercialRelationship IS NOT NULL;

IF OBJECT_ID(N'dbo.UQ_CrmCounties_Province_County',N'UQ') IS NULL
    ALTER TABLE dbo.CrmCounties ADD CONSTRAINT UQ_CrmCounties_Province_County UNIQUE (ProvinceID,CountyID);
GO
IF OBJECT_ID(N'dbo.CrmPartyBrandSalesAreas',N'U') IS NULL
    CREATE TABLE dbo.CrmPartyBrandSalesAreas (
        PartyBrandSalesAreaID int IDENTITY(1,1) PRIMARY KEY,
        PartyBrandID int NOT NULL REFERENCES dbo.CrmPartyBrands (PartyBrandID),
        ProvinceID int NOT NULL REFERENCES dbo.CrmProvinces (ProvinceID),
        CountyID int NULL,
        CONSTRAINT FK_CrmPartyBrandSalesAreas_ProvinceCounty
            FOREIGN KEY (ProvinceID,CountyID) REFERENCES dbo.CrmCounties (ProvinceID,CountyID),
        CONSTRAINT UQ_CrmPartyBrandSalesAreas_Area UNIQUE (PartyBrandID,ProvinceID,CountyID)
    );
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveParty
    @PartyID            INT           = NULL,
    @PartyNature        NVARCHAR(20),
    @OfficialName       NVARCHAR(200),
    @TradeName          NVARCHAR(200) = NULL,
    @RegistrationNumber NVARCHAR(50)  = NULL,
    @EconomicCode       NVARCHAR(50)  = NULL,
    @IdentifierNumber   NVARCHAR(20)  = NULL,
    @IdentifierDate     DATE          = NULL,
    @Description        NVARCHAR(MAX) = NULL,
    @DepartmentID       INT           = NULL,
    @PartyTypeID        INT           = NULL,
    @ActivityID         INT           = NULL,
    @UserID             INT,
    @AllowDuplicateName BIT           = 0, -- پچِ ۱۱۴: ۱ = کاربر هشدارِ نامِ تکراری را دیده و ثبت را تأیید کرده است
    -- پچِ ۱۱۹: قطعِ همکاری — NULL = بدونِ تغییر، ۱ = قطعِ همکاری در @CooperationEndedAt، ۰ = برقراریِ دوبارهٔ همکاری
    @CooperationEnded   BIT           = NULL,
    @CooperationEndedAt DATETIME2(0)  = NULL,
    -- پچِ ۱۲۴: شناسه ۱ و ۲ (متنی، اختیاری) — در فرم برایِ طرف‌حسابِ حقیقی
    @Identifier1        NVARCHAR(100) = NULL,
    @Identifier2        NVARCHAR(100) = NULL,
    @SetCommercialRole bit = 0,
    @CommercialRole varchar(100) = NULL,
    @ExpectedCommercialRole varchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @SetCommercialRole=1 AND @CommercialRole IS NOT NULL AND (
        @CommercialRole COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
        OR LEN(@CommercialRole)<>DATALENGTH(@CommercialRole))
    BEGIN SELECT 0 AS Success, N'نقش تجاری نامعتبر است.' AS Message; RETURN; END;

    IF @CooperationEnded = 1 AND @CooperationEndedAt IS NULL
    BEGIN SELECT 0 AS Success, N'تاریخ و ساعتِ قطعِ همکاری الزامی است.' AS Message; RETURN; END

    IF @PartyNature NOT IN (N'INDIVIDUAL', N'LEGAL')
    BEGIN SELECT 0 AS Success, N'ماهیتِ طرف‌حساب نامعتبر است.' AS Message; RETURN; END

    IF NULLIF(LTRIM(RTRIM(@OfficialName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نام الزامی است.' AS Message; RETURN; END

    IF @PartyNature = N'LEGAL' AND NULLIF(LTRIM(RTRIM(@IdentifierNumber)), N'') IS NOT NULL
       AND (LEN(LTRIM(RTRIM(@IdentifierNumber))) <> 11 OR LTRIM(RTRIM(@IdentifierNumber)) COLLATE Latin1_General_BIN LIKE N'%[^0-9]%')
    BEGIN SELECT 0 AS Success, N'شناسهٔ ملی باید دقیقاً ۱۱ رقم باشد.' AS Message; RETURN; END

    -- پچِ ۱۲۳: حقیقی هم می‌تواند کدِ ملی (اختیاری، ۱۰ رقم — بررسی در سرویس) در همین ستون داشته باشد
    SET @IdentifierNumber = NULLIF(LTRIM(RTRIM(@IdentifierNumber)), N'');

    IF @ActivityID IS NOT NULL AND @PartyTypeID IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmActivities WHERE ActivityID = @ActivityID AND PartyTypeID = @PartyTypeID)
    BEGIN SELECT 0 AS Success, N'فعالیتِ انتخاب‌شده متعلق به نوعِ انتخاب‌شده نیست.' AS Message; RETURN; END

    IF @IdentifierNumber IS NOT NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties
        WHERE IdentifierNumber = @IdentifierNumber
          AND (@PartyID IS NULL OR PartyID <> @PartyID)
    )
    BEGIN SELECT 0 AS Success, N'طرف‌حسابی با این شناسه از قبل ثبت شده است.' AS Message; RETURN; END

    -- نامِ تکراری (بینِ همهٔ طرف‌حساب‌ها، فعال و غیرفعال؛ پس از یکسان‌سازی): بدونِ تأییدِ کاربر ثبت نمی‌شود و
    -- هشدار + تعداد و تا ۵ موردِ مشابه برمی‌گردد؛ با @AllowDuplicateName = 1 ثبت/ویرایش انجام می‌شود (پچِ ۱۱۴)
    DECLARE @DupParty NVARCHAR(200), @DupPartyActive BIT;
    SELECT TOP 1 @DupParty = OfficialName, @DupPartyActive = IsActive
    FROM dbo.CrmParties
    WHERE (@PartyID IS NULL OR PartyID <> @PartyID)
      AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)
    ORDER BY IsActive DESC, PartyID;
    IF @DupParty IS NOT NULL AND ISNULL(@AllowDuplicateName, 0) = 0
       /* ویرایش بدونِ تغییرِ نام (مثلاً رکوردی که قبلاً با تأیید ثبت شده) دوباره هشدار نمی‌دهد */
       AND (@PartyID IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)))
    BEGIN
        SELECT 0 AS Success, N'DUPLICATE_NAME' AS ErrorCode,
               N'طرف‌حسابی با نامِ «' + @DupParty + N'» از قبل ثبت شده است' + CASE WHEN @DupPartyActive = 0 THEN N' (غیرفعال)' ELSE N'' END + N'. آیا با همین نام ثبت شود؟' AS Message,
               (SELECT COUNT(*) FROM dbo.CrmParties WHERE (@PartyID IS NULL OR PartyID <> @PartyID) AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)) AS DuplicateCount,
               (SELECT TOP 5 PartyID AS id, OfficialName AS name, CAST(IsActive AS BIT) AS isActive FROM dbo.CrmParties WHERE (@PartyID IS NULL OR PartyID <> @PartyID) AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName) ORDER BY IsActive DESC, PartyID FOR JSON PATH) AS Duplicates;
        RETURN;
    END

    IF @PartyID IS NULL
    BEGIN
        INSERT INTO dbo.CrmParties (
            PartyNature, OfficialName, TradeName, RegistrationNumber, EconomicCode, IdentifierNumber, IdentifierDate,
            Description, DepartmentID, PartyTypeID, ActivityID, IsActive,
            Date_InsertFirst, UserID_InsertFirst, CooperationEndedAt, Identifier1, Identifier2, CommercialRole
        )
        VALUES (
            @PartyNature, @OfficialName, @TradeName, @RegistrationNumber, @EconomicCode, @IdentifierNumber, @IdentifierDate,
            @Description, @DepartmentID, @PartyTypeID, @ActivityID, 1,
            SYSDATETIME(), @UserID, CASE WHEN @CooperationEnded = 1 THEN @CooperationEndedAt END, NULLIF(LTRIM(RTRIM(@Identifier1)), N''), NULLIF(LTRIM(RTRIM(@Identifier2)), N''), CASE WHEN @SetCommercialRole=1 THEN @CommercialRole END
        );

        SELECT 1 AS Success, N'طرف‌حساب ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
        BEGIN SELECT 0 AS Success, N'طرف‌حساب یافت نشد.' AS Message; RETURN; END

        UPDATE dbo.CrmParties
        SET CommercialRole = CASE WHEN @SetCommercialRole=1 THEN @CommercialRole ELSE CommercialRole END,
            PartyNature = @PartyNature, OfficialName = @OfficialName, TradeName = @TradeName, RegistrationNumber = @RegistrationNumber,
            EconomicCode = @EconomicCode, IdentifierNumber = @IdentifierNumber, IdentifierDate = @IdentifierDate,
            Description = @Description, DepartmentID = @DepartmentID, PartyTypeID = @PartyTypeID, ActivityID = @ActivityID,
            Identifier1 = NULLIF(LTRIM(RTRIM(@Identifier1)), N''), Identifier2 = NULLIF(LTRIM(RTRIM(@Identifier2)), N''), -- پچِ ۱۲۴
            CooperationEndedAt = CASE WHEN @CooperationEnded IS NULL THEN CooperationEndedAt WHEN @CooperationEnded = 1 THEN @CooperationEndedAt END,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID

        WHERE PartyID = @PartyID
          AND (@SetCommercialRole=0 OR CommercialRole=@ExpectedCommercialRole
                OR (CommercialRole IS NULL AND @ExpectedCommercialRole IS NULL))
          AND (@SetCommercialRole=0 OR NOT EXISTS (
              SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID
                AND pb.CommercialRelationship IS NOT NULL
                AND (@CommercialRole IS NULL OR pb.CommercialRelationship<>@CommercialRole)));
        IF @@ROWCOUNT=0
        BEGIN SELECT 0 AS Success, N'نقش تجاری تغییر کرده یا با ارتباط برند ناسازگار است.' AS Message; RETURN; END;

        SELECT 1 AS Success, N'طرف‌حساب ویرایش شد.' AS Message, @PartyID AS PartyID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetParty
    @PartyID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.PartyID, p.PartyNature, p.CommercialRole, p.OfficialName, p.TradeName, p.RegistrationNumber, p.EconomicCode,
           p.IdentifierNumber, p.IdentifierDate, p.Description,
           p.DepartmentID, p.PartyTypeID, p.ActivityID, p.IsActive, p.RowGuid, p.CooperationEndedAt, -- پچِ ۱۱۹
           p.Identifier1, p.Identifier2, -- پچِ ۱۲۴
           (SELECT TOP 1 lu.UserID FROM dbo.Users lu WHERE lu.CrmPartyID = p.PartyID) AS LinkedUserID, -- پچِ ۱۲۱
           (SELECT TOP 1 ISNULL(NULLIF(LTRIM(RTRIM(lu.FullName)), N''), lu.UserName) FROM dbo.Users lu WHERE lu.CrmPartyID = p.PartyID) AS LinkedUserName,
           p.Date_InsertFirst, p.UserID_InsertFirst, p.Date_LastUpdate, p.UserID_LastUpdate,
           ISNULL(p.OfficialName, N'') AS DisplayName,
           d.DisplayName AS DepartmentName,
           pt.DisplayName AS PartyTypeName,
           a.DisplayName AS ActivityName,
           cu.FirstName + N' ' + cu.LastName AS CreatedByName,
           mu.FirstName + N' ' + mu.LastName AS ModifiedByName,
           (SELECT COUNT(*) FROM dbo.CrmPartyClassifications pc WHERE pc.PartyID = p.PartyID AND pc.IsActive = 1) AS ClassificationCount
    FROM dbo.CrmParties p
    LEFT JOIN dbo.CrmDepartments d ON d.DepartmentID = p.DepartmentID
    LEFT JOIN dbo.CrmPartyTypes pt ON pt.PartyTypeID = p.PartyTypeID
    LEFT JOIN dbo.CrmActivities a ON a.ActivityID = p.ActivityID
    LEFT JOIN dbo.Users cu ON cu.UserID = p.UserID_InsertFirst
    LEFT JOIN dbo.Users mu ON mu.UserID = p.UserID_LastUpdate
    WHERE p.PartyID = @PartyID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetParties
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
              JOIN dbo.CrmPartyBrandCategories pbc ON pbc.PartyBrandID = pb.PartyBrandID
             WHERE pb.PartyID = p.PartyID AND pbc.IsActive = 1) AS ActiveBrandCount,
           (SELECT COUNT(*) FROM dbo.CrmAddresses ad WHERE ad.PartyID = p.PartyID AND ad.IsActive = 1) AS ActiveAddressCount,
           (SELECT COUNT(*) FROM dbo.CrmContacts c WHERE c.PartyID = p.PartyID AND c.IsActive = 1) AS ActiveContactCount,
           (SELECT COUNT(*) FROM dbo.CrmPartyClassifications pc WHERE pc.PartyID = p.PartyID AND pc.IsActive = 1) AS ClassificationCount,
           pc1.ContactValue AS PrimaryContactValue, pc1.Extension AS PrimaryContactExtension, pc1.TypeName AS PrimaryContactType, mobile.ContactValue AS PrimaryMobile,
           LTRIM(RTRIM(ISNULL(pcti.DisplayName + N' ', N'') + LTRIM(pcper.FirstName + N' ' + pcper.LastName))) AS PrimaryContactPersonName,
           pa1.ProvinceName AS PrimaryAddressProvince, pa1.CountyName AS PrimaryAddressCounty, pa1.CityName AS PrimaryAddressCity,
           NULLIF(pa1.AddressText, N'') AS PrimaryAddressText, pa1.TitleName AS PrimaryAddressTitle
    FROM dbo.CrmParties p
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialBrands @PartyID int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT pb.PartyBrandID, pb.BrandID, b.Name AS BrandName, pb.IsActive,
           pb.CommercialRelationship, pb.DirectSalesEnabled,
           CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1) AS CommercialVersion,
           (SELECT a.ProvinceID AS provinceId,a.CountyID AS countyId
            FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=pb.PartyBrandID
            ORDER BY a.ProvinceID,a.CountyID FOR JSON PATH, INCLUDE_NULL_VALUES) AS SalesAreas,
           (SELECT STRING_AGG(CONVERT(nvarchar(max),p.DisplayName+N' ـ '+COALESCE(c.DisplayName,N'تمام شهرستان‌ها')),N'، ')
            WITHIN GROUP (ORDER BY p.DisplayName,c.DisplayName)
            FROM dbo.CrmPartyBrandSalesAreas a
            JOIN dbo.CrmProvinces p ON p.ProvinceID=a.ProvinceID
            LEFT JOIN dbo.CrmCounties c ON c.CountyID=a.CountyID AND c.ProvinceID=a.ProvinceID
            WHERE a.PartyBrandID=pb.PartyBrandID) AS SalesAreaSummary
    FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@PartyID ORDER BY b.Name,pb.PartyBrandID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialBrand
    @PartyID int,
    @BrandID int,
    @Relationship varchar(100),
    @Actor int,
    @ExpectedVersion binary(8) = NULL,
    @DirectSales bit = 0,
    @Areas nvarchar(max) = N'[]'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @Relationship IS NULL OR @Relationship COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT')
        OR LEN(@Relationship) <> DATALENGTH(@Relationship)
        THROW 51020, N'نوع رابطه تجاری نامعتبر است.', 1;
    IF @DirectSales IS NULL OR (@DirectSales = 1 AND @Relationship <> 'SUPPLIER')
        THROW 51021, N'فروش مستقیم فقط برای تأمین‌کننده مجاز است.', 1;
    IF ISNULL(ISJSON(@Areas),0) <> 1 OR LEFT(LTRIM(@Areas),1) <> '['
        THROW 51022, N'فهرست محدوده‌های فروش نامعتبر است.', 1;

    DECLARE @Scope table (ProvinceID int NULL, CountyID int NULL);
    INSERT @Scope SELECT ProvinceID, CountyID
        FROM OPENJSON(@Areas) WITH (ProvinceID int 'strict $.provinceId', CountyID int '$.countyId');
    IF EXISTS (SELECT 1 FROM @Scope GROUP BY ProvinceID, CountyID HAVING COUNT(*) > 1)
        OR EXISTS (SELECT 1 FROM @Scope GROUP BY ProvinceID HAVING COUNT(*) > 1 AND COUNT(CountyID) < COUNT(*))
        THROW 51023, N'محدوده تکراری است یا تمام شهرستان‌ها همراه با شهرستان مشخص انتخاب شده است.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction=1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION CrmCommercialBrand;
        DECLARE @Role varchar(11), @Link int, @Version binary(8);
        SELECT @Role = CommercialRole FROM dbo.CrmParties WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID = @PartyID AND IsActive = 1;
        IF @Role IS NULL OR @Role <> @Relationship
            THROW 51024, N'نقش تجاری طرف‌حساب با نوع رابطه سازگار نیست.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WITH (UPDLOCK,HOLDLOCK) WHERE BrandID=@BrandID AND IsActive=1)
            THROW 51025, N'برند فعال یافت نشد.', 1;

        SELECT @Link = PartyBrandID, @Version = CommercialVersion
        FROM dbo.CrmPartyBrands WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID=@PartyID AND BrandID=@BrandID;
        IF (@Link IS NULL AND @ExpectedVersion IS NOT NULL)
            OR (@Link IS NOT NULL AND (@ExpectedVersion IS NULL OR @ExpectedVersion <> @Version))
            THROW 51026, N'رابطه تغییر کرده است. اطلاعات را تازه‌سازی کنید.', 1;

        IF @Relationship='SUPPLIER' AND EXISTS (
            SELECT 1 FROM dbo.CrmPartyBrands
            WHERE BrandID=@BrandID AND CommercialRelationship='SUPPLIER' AND PartyID<>@PartyID)
            THROW 51027, N'برای این برند قبلاً تأمین‌کننده تعیین شده است.', 1;

        IF @Relationship='SALES_AGENT' AND (
            EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH (HOLDLOCK) WHERE PartyBrandID=@Link)
            OR EXISTS (SELECT 1 FROM dbo.CommerceOrders WITH (HOLDLOCK) WHERE BrandID=@BrandID AND SupplierPartyID=@PartyID))
            THROW 51028, N'این ارتباط به کالا یا سفارش تأمین‌کننده وابسته است و نمی‌تواند به نمایندگی تبدیل شود.', 1;

        IF EXISTS (
            SELECT 1 FROM @Scope s
            LEFT JOIN dbo.CrmProvinces p WITH (HOLDLOCK) ON p.ProvinceID=s.ProvinceID
            LEFT JOIN dbo.CrmCounties c WITH (HOLDLOCK) ON c.CountyID=s.CountyID AND c.ProvinceID=s.ProvinceID
            WHERE p.ProvinceID IS NULL OR (s.CountyID IS NOT NULL AND c.CountyID IS NULL))
            THROW 51029, N'استان یا شهرستان انتخاب‌شده معتبر نیست.', 1;

        IF @Link IS NULL
        BEGIN
            INSERT dbo.CrmPartyBrands (PartyID, BrandID, IsActive, CommercialRelationship, DirectSalesEnabled,
                Date_InsertFirst, UserID_InsertFirst)
            VALUES (@PartyID,@BrandID,1,@Relationship,@DirectSales,SYSDATETIME(),@Actor);
            SET @Link=CONVERT(int,SCOPE_IDENTITY());
        END
        ELSE
            UPDATE dbo.CrmPartyBrands SET CommercialRelationship=@Relationship, DirectSalesEnabled=@DirectSales,
                Date_LastUpdate=SYSDATETIME(), UserID_LastUpdate=@Actor
            WHERE PartyBrandID=@Link;

        DELETE FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=@Link;
        INSERT dbo.CrmPartyBrandSalesAreas (PartyBrandID,ProvinceID,CountyID)
        SELECT @Link,ProvinceID,CountyID FROM @Scope;

        SELECT @Version=CommercialVersion FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link;
        IF @OwnTransaction=1 COMMIT TRANSACTION;
        SELECT @Link AS PartyBrandID, CONVERT(varchar(18),@Version,1) AS CommercialVersion;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        ELSE IF @OwnTransaction=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION CrmCommercialBrand;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER TRIGGER dbo.tr_CrmPartyBrands_RequireCommercialRelationship
ON dbo.CrmPartyBrands
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1
        FROM inserted AS i
        LEFT JOIN deleted AS d ON d.PartyBrandID = i.PartyBrandID
        WHERE i.CommercialRelationship IS NULL AND (
            d.PartyBrandID IS NULL OR d.CommercialRelationship IS NOT NULL
            OR i.PartyID <> d.PartyID OR i.BrandID <> d.BrandID)
    )
        THROW 51030, N'ابتدا نوع ارتباط تجاری برند و طرف‌حساب را در بخش ارتباط‌های تجاری ثبت کنید.', 1;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SavePartyBrandCategory
    @PartyBrandCategoryID INT          = NULL,
    @PartyID              INT          = NULL,
    @BrandID              INT          = NULL,
    @ProductCategoryID    INT          = NULL,
    @EntryDate            DATE         = NULL,
    @ExitDate             DATE         = NULL,
    @SharePercent         DECIMAL(5,2) = 0,
    @UserID               INT
AS
BEGIN
    SET NOCOUNT ON;

    SET @SharePercent = ISNULL(@SharePercent, 0);
    IF @BrandID IS NULL
    BEGIN SELECT 0 AS Success, N'برند الزامی است.' AS Message; RETURN; END
    IF @EntryDate IS NOT NULL AND @ExitDate IS NOT NULL AND @ExitDate < @EntryDate
    BEGIN SELECT 0 AS Success, N'تاریخِ خروج نمی‌تواند قبل از تاریخِ ورود باشد.' AS Message; RETURN; END
    IF @SharePercent < 0 OR @SharePercent > 100
    BEGIN SELECT 0 AS Success, N'درصد باید بین ۰ تا ۱۰۰ باشد.' AS Message; RETURN; END

    DECLARE @IsActive BIT = 1, @CurBrandID INT, @CurCategoryID INT, @Exists BIT = 0;

    IF @PartyBrandCategoryID IS NOT NULL
    BEGIN
        SELECT @Exists = 1, @PartyID = pb.PartyID, @CurBrandID = pb.BrandID, @CurCategoryID = pbc.ProductCategoryID, @IsActive = pbc.IsActive
        FROM dbo.CrmPartyBrandCategories pbc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID = pbc.PartyBrandID
        WHERE pbc.PartyBrandCategoryID = @PartyBrandCategoryID;
        IF @Exists = 0
        BEGIN SELECT 0 AS Success, N'ردیف یافت نشد.' AS Message; RETURN; END
    END
    ELSE IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
    BEGIN SELECT 0 AS Success, N'طرف‌حسابِ مربوطه یافت نشد.' AS Message; RETURN; END

    -- مقدارِ تازه (ایجاد یا تغییر در ویرایش) باید فعال باشد؛ مقدارِ فعلیِ بدون تغییر حتی اگر غیرفعال شده باشد مجاز است
    IF (@PartyBrandCategoryID IS NULL OR @BrandID <> @CurBrandID)
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WHERE BrandID = @BrandID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'برندِ انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END
    IF @ProductCategoryID IS NOT NULL
       AND (@PartyBrandCategoryID IS NULL OR ISNULL(@CurCategoryID, 0) <> @ProductCategoryID)
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID = @ProductCategoryID AND IsActive = 1)
    BEGIN SELECT 0 AS Success, N'دسته‌بندیِ انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END

    DECLARE @Resource NVARCHAR(255) = N'CrmPartyBrandCategory:' + CAST(@PartyID AS NVARCHAR(20));
    DECLARE @Msg NVARCHAR(400), @Lock INT, @PartyBrandID INT, @NewID INT;

    BEGIN TRY
        BEGIN TRAN;

        EXEC @Lock = sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @Lock < 0
        BEGIN
            COMMIT TRAN; -- هیچ نوشتنی انجام نشده؛ فقط قفل آزاد می‌شود (ROLLBACK تراکنشِ بیرونیِ فراخوان را هم برمی‌گرداند)
            SELECT 0 AS Success, N'سامانه مشغول است؛ لطفاً دوباره تلاش کنید.' AS Message; RETURN;
        END

        SELECT @PartyBrandID = PartyBrandID FROM dbo.CrmPartyBrands WHERE PartyID = @PartyID AND BrandID = @BrandID;

        -- ردیفِ غیرفعال در قواعد شمرده نمی‌شود؛ قواعد هنگامِ فعال‌سازیِ دوباره بررسی می‌شوند
        IF @IsActive = 1
        BEGIN
            EXEC dbo.sp_Crm_CheckPartyBrandCategoryRules @PartyID, @PartyBrandID, @ProductCategoryID, @EntryDate, @ExitDate, @SharePercent, @PartyBrandCategoryID, @Msg OUTPUT;
            IF @Msg IS NOT NULL
            BEGIN
                COMMIT TRAN; -- هیچ نوشتنی انجام نشده؛ فقط قفل آزاد می‌شود
                SELECT 0 AS Success, @Msg AS Message; RETURN;
            END
        END

        -- ارتباطِ داخلیِ Party↔Brand: اگر نبود ساخته، اگر غیرفعال بود (برایِ ردیفِ فعال) فعال می‌شود؛ ارتباطِ قبلی هرگز حذف نمی‌شود
        IF @PartyBrandID IS NULL
        BEGIN
            COMMIT TRAN;
            SELECT 0 AS Success, N'ابتدا نوع ارتباط تجاری این برند را در بخش ارتباط‌های تجاری ثبت کنید.' AS Message;
            RETURN;
        END
        ELSE IF @IsActive = 1
            UPDATE dbo.CrmPartyBrands SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
            WHERE PartyBrandID = @PartyBrandID AND IsActive = 0;

        IF @PartyBrandCategoryID IS NULL
        BEGIN
            INSERT INTO dbo.CrmPartyBrandCategories (PartyBrandID, ProductCategoryID, EntryDate, ExitDate, SharePercent, IsActive, Date_InsertFirst, UserID_InsertFirst)
            VALUES (@PartyBrandID, @ProductCategoryID, @EntryDate, @ExitDate, @SharePercent, 1, SYSDATETIME(), @UserID);
            SET @NewID = CAST(SCOPE_IDENTITY() AS INT);

            COMMIT TRAN;
            SELECT 1 AS Success, N'برند برایِ طرف‌حساب ثبت شد.' AS Message, @NewID AS PartyBrandCategoryID;
        END
        ELSE
        BEGIN
            UPDATE dbo.CrmPartyBrandCategories
            SET PartyBrandID = @PartyBrandID, ProductCategoryID = @ProductCategoryID,
                EntryDate = @EntryDate, ExitDate = @ExitDate, SharePercent = @SharePercent,
                Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
            WHERE PartyBrandCategoryID = @PartyBrandCategoryID;

            COMMIT TRAN;
            SELECT 1 AS Success, N'ردیف ویرایش شد.' AS Message, @PartyBrandCategoryID AS PartyBrandCategoryID;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SELECT 0 AS Success, N'خطا در ذخیره: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_DeleteRecord
    @EntityCode NVARCHAR(50),
    @RecordID   INT,
    @UserID     INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Map TABLE (Code NVARCHAR(50) NULL, TableName SYSNAME PRIMARY KEY, Label NVARCHAR(100));
    INSERT INTO @Map (Code, TableName, Label) VALUES
        (N'PARTY',                N'CrmParties',                      N'طرف‌حساب'),
        (N'PERSON',               N'CrmPersons',                      N'شخص'),
        (N'BRAND',                N'CrmBrands',                       N'برند'),
        (NULL,                   N'CrmPartyBrands',                  N'برندِ طرف‌حساب'),
        (N'PARTY_BRAND_CATEGORY', N'CrmPartyBrandCategories',         N'گروهِ کالاییِ برند'),
        (N'ADDRESS',              N'CrmAddresses',                    N'آدرس'),
        (N'CONTACT',              N'CrmContacts',                     N'اطلاعاتِ تماس'),
        (N'RELATION',             N'CrmPartyPersonRelations',         N'فرد مرتبط'),
        (N'CLASSIFICATION',       N'CrmPartyClassifications',         N'دسته‌بندیِ طرف‌حساب'),
        (N'INTERACTION',          N'CrmInteractions',                 N'تعامل'),
        (N'PRODUCT_CATEGORY',     N'CrmProductCategories',            N'گروهِ کالایی'),
        (N'DEPARTMENT',           N'CrmDepartments',                  N'دپارتمان'),
        (N'PARTY_TYPE',           N'CrmPartyTypes',                   N'نوع'),
        (N'ACTIVITY',             N'CrmActivities',                   N'فعالیت'),
        (N'TITLE',                N'CrmTitles',                       N'عنوان'),
        (N'POSITION',             N'CrmPositions',                    N'سمت'),
        (N'CONTACT_ROLE',         N'CrmContactRoles',                 N'نقش'),
        (N'CONTACT_TYPE',         N'CrmContactTypes',                 N'نوعِ تماس'),
        (N'ADDRESS_TITLE',        N'CrmAddressTitles',                N'عنوانِ آدرس'),
        (N'INTERACTION_TYPE',     N'CrmInteractionTypes',             N'نوعِ تعامل'),
        (N'OWNERSHIP_TYPE',       N'CrmOwnershipTypes',               N'نوعِ مالکیت'),
        (N'PROVINCE',             N'CrmProvinces',                    N'استان'),
        (N'COUNTY',               N'CrmCounties',                     N'شهرستان'),
        (N'CITY',                 N'CrmCities',                       N'شهر'),
        (N'NEIGHBORHOOD',         N'CrmNeighborhoods',                N'محله'),
        (N'MUNICIPAL_ZONE',       N'CrmMunicipalZones',               N'منطقهٔ شهرداری'),
        -- فقط برچسب (در پیامِ وابستگی‌ها)، از این مسیر حذف نمی‌شوند
        (NULL, N'CrmPartyImages',                  N'تصاویر'),
        (NULL, N'CrmPartyAttachments',             N'فایل‌هایِ پیوست'),
        (NULL, N'CrmInteractionAttachments',       N'پیوست‌هایِ تعامل'),
        (NULL, N'CrmPartyRoles',                   N'نقش‌هایِ طرف‌حساب'),
        (NULL, N'CrmPartyPositions',               N'سمت‌هایِ طرف‌حساب'),
        (NULL, N'CrmPartyPersonRelationRoles',     N'نقش‌هایِ فرد مرتبط'),
        (NULL, N'CrmPartyPersonRelationPositions', N'سمت‌هایِ فرد مرتبط'),
        (NULL, N'CrmPartySupplementaryInfo',       N'اطلاعاتِ تکمیلی'),
        (NULL, N'Projects',                        N'پروژه‌ها'),
        (NULL, N'ProjectContractors',              N'پیمانکارانِ پروژه');

    DECLARE @Table SYSNAME, @Label NVARCHAR(100);
    SELECT @Table = TableName, @Label = Label FROM @Map WHERE Code = @EntityCode;
    IF @Table IS NULL
    BEGIN SELECT 0 AS Success, N'نوعِ اطلاعاتِ انتخاب‌شده برایِ حذف معتبر نیست.' AS Message; RETURN; END

    DECLARE @TableID INT = OBJECT_ID(N'dbo.' + QUOTENAME(@Table));
    DECLARE @Pk SYSNAME = (
        SELECT TOP 1 c.name
        FROM sys.indexes i
        JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
        JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
        WHERE i.object_id = @TableID AND i.is_primary_key = 1
    );

    DECLARE @Sql NVARCHAR(MAX), @Cnt INT;
    SET @Sql = N'SELECT @c = COUNT(*) FROM dbo.' + QUOTENAME(@Table) + N' WHERE ' + QUOTENAME(@Pk) + N' = @id';
    EXEC sp_executesql @Sql, N'@c INT OUTPUT, @id INT', @c = @Cnt OUTPUT, @id = @RecordID;
    IF @Cnt = 0
    BEGIN SELECT 0 AS Success, N'«' + @Label + N'» یافت نشد.' AS Message; RETURN; END

    -- انتخاب‌هایِ متعلق به خودِ رکورد که همراهش حذف می‌شوند
    -- OwnedWhere (اختیاری، با alias ِ t): فقط ردیف‌هایِ منطبق متعلق‌اند و بقیه وابستگی حساب می‌شوند
    DECLARE @Owned TABLE (TableName SYSNAME, ColName SYSNAME, OwnedWhere NVARCHAR(400) NULL);
    DECLARE @OrphanPartyBrand NVARCHAR(400) = N't.CommercialRelationship IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = t.PartyBrandID)';
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmPartyRoles', N'PartyID', NULL), (N'CrmPartyPositions', N'PartyID', NULL),
                                  (N'CrmPartySupplementaryInfo', N'PartyID', NULL), (N'CrmPartyBrands', N'PartyID', @OrphanPartyBrand);
    IF @EntityCode = N'BRAND'
        INSERT INTO @Owned VALUES (N'CrmPartyBrands', N'BrandID', @OrphanPartyBrand);
    IF @EntityCode = N'RELATION'
        INSERT INTO @Owned VALUES (N'CrmPartyPersonRelationRoles', N'RelationID', NULL), (N'CrmPartyPersonRelationPositions', N'RelationID', NULL);

    -- ردیفِ «برندِ طرف‌حساب»: ارتباطِ داخلیِ Party↔Brand اگر بعد از حذف بی‌ردیف شود، همراهش حذف می‌شود
    DECLARE @ParentPartyBrandID INT = NULL;
    IF @EntityCode = N'PARTY_BRAND_CATEGORY'
        SELECT @ParentPartyBrandID = PartyBrandID FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID = @RecordID;

    -- وابستگی‌ها: همهٔ FKهایِ ارجاع‌دهنده به این جدول، به‌جز انتخاب‌هایِ متعلق
    DECLARE @Deps TABLE (TableName SYSNAME, Cnt INT);
    DECLARE @Child SYSNAME, @Col SYSNAME, @OwnedWhere NVARCHAR(400), @IsOwned BIT;
    DECLARE fk CURSOR LOCAL FAST_FORWARD FOR
        SELECT x.Child, x.Col, o.OwnedWhere, CASE WHEN o.TableName IS NULL THEN 0 ELSE 1 END
        FROM (
            SELECT DISTINCT OBJECT_NAME(fkc.parent_object_id) AS Child, COL_NAME(fkc.parent_object_id, fkc.parent_column_id) AS Col
            FROM sys.foreign_key_columns fkc
            WHERE fkc.referenced_object_id = @TableID
              AND COL_NAME(fkc.referenced_object_id,fkc.referenced_column_id) = @Pk
        ) x
        LEFT JOIN @Owned o ON o.TableName = x.Child AND o.ColName = x.Col
        WHERE o.TableName IS NULL OR o.OwnedWhere IS NOT NULL;
    OPEN fk;
    FETCH NEXT FROM fk INTO @Child, @Col, @OwnedWhere, @IsOwned;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Sql = N'SELECT @c = COUNT(*) FROM dbo.' + QUOTENAME(@Child) + N' t WHERE t.' + QUOTENAME(@Col) + N' = @id'
                 + CASE WHEN @IsOwned = 1 THEN N' AND NOT (' + @OwnedWhere + N')' ELSE N'' END;
        EXEC sp_executesql @Sql, N'@c INT OUTPUT, @id INT', @c = @Cnt OUTPUT, @id = @RecordID;
        IF @Cnt > 0
        BEGIN
            IF EXISTS (SELECT 1 FROM @Deps WHERE TableName = @Child)
                UPDATE @Deps SET Cnt = Cnt + @Cnt WHERE TableName = @Child;
            ELSE
                INSERT INTO @Deps (TableName, Cnt) VALUES (@Child, @Cnt);
        END
        FETCH NEXT FROM fk INTO @Child, @Col, @OwnedWhere, @IsOwned;
    END
    CLOSE fk;
    DEALLOCATE fk;

    IF EXISTS (SELECT 1 FROM @Deps)
    BEGIN
        DECLARE @List NVARCHAR(MAX) = (
            SELECT STRING_AGG(ISNULL(m.Label, d.TableName) + N' (' + CAST(d.Cnt AS NVARCHAR(10)) + N')', N'، ')
            FROM @Deps d LEFT JOIN @Map m ON m.TableName = d.TableName
        );
        SELECT 0 AS Success,
               N'این «' + @Label + N'» قابلِ حذف نیست چون در این بخش‌ها استفاده شده است: ' + @List
               + N'. ابتدا آن‌ها را حذف کنید یا به‌جایِ حذف، رکورد را غیرفعال کنید.' AS Message;
        RETURN;
    END

    DECLARE @PreviousDeleteActor sql_variant = SESSION_CONTEXT(N'CrmDeleteActor');
    BEGIN TRY
        BEGIN TRAN;
        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@UserID;

        DECLARE @OT SYSNAME, @OC SYSNAME, @OW NVARCHAR(400);
        DECLARE own CURSOR LOCAL FAST_FORWARD FOR SELECT TableName, ColName, OwnedWhere FROM @Owned;
        OPEN own;
        FETCH NEXT FROM own INTO @OT, @OC, @OW;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @Sql = N'DELETE t FROM dbo.' + QUOTENAME(@OT) + N' t WHERE t.' + QUOTENAME(@OC) + N' = @id'
                     + CASE WHEN @OW IS NOT NULL THEN N' AND (' + @OW + N')' ELSE N'' END;
            EXEC sp_executesql @Sql, N'@id INT', @id = @RecordID;
            FETCH NEXT FROM own INTO @OT, @OC, @OW;
        END
        CLOSE own;
        DEALLOCATE own;

        SET @Sql = N'DELETE FROM dbo.' + QUOTENAME(@Table) + N' WHERE ' + QUOTENAME(@Pk) + N' = @id';
        EXEC sp_executesql @Sql, N'@id INT', @id = @RecordID;

        IF @ParentPartyBrandID IS NOT NULL
            DELETE FROM dbo.CrmPartyBrands
            WHERE PartyBrandID = @ParentPartyBrandID AND CommercialRelationship IS NULL
              AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = @ParentPartyBrandID);

        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@PreviousDeleteActor;
        COMMIT TRAN;
        SELECT 1 AS Success, N'«' + @Label + N'» حذف شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@PreviousDeleteActor;
        SELECT 0 AS Success, N'خطا در حذفِ «' + @Label + N'»: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

CREATE OR ALTER FUNCTION dbo.fn_CommerceMarketerBrands(@Actor int)
RETURNS TABLE
AS
RETURN
(
 SELECT DISTINCT pb.PartyBrandID,pb.BrandID,pb.PartyID AS SupplierPartyID,b.Name AS BrandName
 FROM dbo.Users u
 JOIN dbo.CrmPersons person ON person.PersonID=u.CrmPersonID AND person.IsActive=1 AND person.CooperationEndedAt IS NULL
 JOIN dbo.CrmPartyPersonRelations relation ON relation.PersonID=person.PersonID AND relation.IsActive=1
 JOIN dbo.CrmParties supplier ON supplier.PartyID=relation.PartyID AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL
 JOIN dbo.CrmPartyBrands pb ON pb.PartyID=supplier.PartyID AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER')
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 WHERE u.UserID=@Actor AND u.IsActive=1
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (30) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,OfficialName)>0 OR CHARINDEX(@Search,TradeName)>0)
      AND (CommercialRole IS NULL OR CommercialRole<>'SALES_AGENT' OR EXISTS (
          SELECT 1 FROM dbo.CrmPartyBrands legacy WHERE legacy.PartyID=CrmParties.PartyID
              AND legacy.IsActive=1 AND legacy.CommercialRelationship IS NULL))
    ORDER BY label,PartyID;
    SELECT pb.PartyBrandID value,b.Name label FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1 ORDER BY b.Name;
    SELECT c.ProductCategoryID value,c.DisplayName label FROM dbo.CrmProductCategories c WHERE c.IsActive=1
      AND (@PartyBrand IS NULL OR EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
        WHERE pc.ProductCategoryID=c.ProductCategoryID AND pc.IsActive=1 AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND pb.PartyID=@Party AND pb.PartyBrandID=@PartyBrand))
    ORDER BY c.DisplayName;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceProduct
    @ProductID int,@Party int,@Code nvarchar(80),@Name nvarchar(200),@ShortName nvarchar(100),@Barcode nvarchar(100),
    @Description nvarchar(2000),@PartyBrand int,@Category int,@Active bit,@Actor int,@MinimumPurchaseQuantity int=NULL,@SetMinimum bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @Code=TRIM(@Code);
    SET @Name=TRIM(@Name);
    IF NULLIF(@Code,N'') IS NULL OR NULLIF(@Name,N'') IS NULL THROW 51170,'Required fields.',1;
    IF @MinimumPurchaseQuantity<=0 THROW 51170,'Invalid minimum purchase quantity.',1;
    BEGIN TRAN;
    IF @ProductID IS NULL AND @PartyBrand IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND CommercialRole='SALES_AGENT')
        BEGIN
            SELECT 0 AS Success, N'نماینده فروش نمی‌تواند تأمین‌کننده کالای بدون برند باشد.' AS Message;
            RETURN;
        END;
    IF @ProductID IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND IsActive=1)
        THROW 51171,'Invalid supplier.',1;
    IF @ProductID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party)
        THROW 51171,'Supplier cannot be changed.',1;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1)
        THROW 51172,'Invalid brand.',1;
    IF @Category IS NOT NULL AND (
        NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=@Category AND IsActive=1)
        OR (@PartyBrand IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories WITH(HOLDLOCK)
                    WHERE PartyBrandID=@PartyBrand AND ProductCategoryID=@Category AND IsActive=1)))
        THROW 51172,'Invalid category.',1;
    IF @ProductID IS NULL
    BEGIN
        INSERT dbo.CommerceProducts(SupplierPartyID,ProductCode,Name,ShortName,Barcode,Description,PartyBrandID,ProductCategoryID,IsActive,CreatedBy,CreatedAt,MinimumPurchaseQuantity)
        VALUES (@Party,@Code,@Name,@ShortName,@Barcode,@Description,@PartyBrand,@Category,@Active,@Actor,SYSDATETIME(),@MinimumPurchaseQuantity);
        SET @ProductID=CONVERT(int,SCOPE_IDENTITY());
        INSERT dbo.CommerceProductPackagingLevels(ProductID,Position,PackagingTypeID,Factor,CanOrder)
        SELECT @ProductID,0,PackagingTypeID,1,1 FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
        IF @@ROWCOUNT<>1 THROW 51173,'Base unit is missing.',1;
    END
    ELSE
        UPDATE dbo.CommerceProducts SET ProductCode=@Code,Name=@Name,ShortName=@ShortName,Barcode=@Barcode,Description=@Description,
            PartyBrandID=@PartyBrand,ProductCategoryID=@Category,IsActive=@Active,MinimumPurchaseQuantity=CASE WHEN @SetMinimum=1 THEN @MinimumPurchaseQuantity ELSE MinimumPurchaseQuantity END,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME()
        WHERE ProductID=@ProductID;
    COMMIT;
    SELECT @ProductID ProductID;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutGroups
 @Actor int, @Items nvarchar(max), @PartyID int=NULL, @Channel varchar(8)='SHOP', @RequiredBrand int=NULL, @RequiredProduct int=NULL, @ValidateOnly bit=0
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @OwnParty int,@Person int;
 SELECT @OwnParty=CrmPartyID,@Person=CrmPersonID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
 IF @Channel='SHOP'
 BEGIN
  IF @OwnParty IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@OwnParty)
   THROW 51330,'Checkout requires the account linked to the signed-in user.',1;
  SET @PartyID=@OwnParty;
 END
 ELSE IF @Channel<>'MARKETER' OR @Channel IS NULL OR @Person IS NULL
  THROW 51330,'Checkout requires an authorized CRM person.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
  THROW 51330,'Customer account is unavailable.',1;
 IF ISNULL(ISJSON(@Items,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Items)) NOT BETWEEN 1 AND 500
  THROW 51331,'Invalid checkout lines.',1;

 DECLARE @Lines table(
  LineID int PRIMARY KEY, Position int, ProductID int, UnitID int, Quantity int, BrandID int, SupplierPartyID int,
  ProductName nvarchar(200), UnitName nvarchar(200), BrandName nvarchar(200), SupplierName nvarchar(500)
 );
 INSERT @Lines
 SELECT CONVERT(int,j.[key])+1,l.Position,p.ProductID,u.PackagingTypeID,x.Quantity,b.BrandID,p.SupplierPartyID,
  p.Name,u.Name,b.Name,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName)
 FROM OPENJSON(@Items) j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity') x
 JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
 JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.PackagingTypeID=x.UnitID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER')
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID AND s.IsActive=1 AND s.CooperationEndedAt IS NULL
 WHERE x.Quantity>0;
 IF (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
  THROW 51331,'A product, brand, supplier, or packaging is unavailable.',1;
 IF EXISTS(SELECT 1 FROM @Lines GROUP BY BrandID HAVING COUNT(DISTINCT SupplierPartyID)>1)
  THROW 51332,'A brand has multiple suppliers in the cart.',1;

 IF @Channel='MARKETER'
 BEGIN
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
    SELECT 1 FROM dbo.fn_CommerceMarketerBrands(@Actor) scope
    WHERE scope.BrandID=l.BrandID AND scope.SupplierPartyID=l.SupplierPartyID))
   THROW 51335,'A brand or supplier is outside the order entry scope.',1;
  DECLARE @Brand int,@Supplier int;
  DECLARE @Allowed table(PartyID int,DisplayName nvarchar(500));
  DECLARE brands CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT BrandID,SupplierPartyID FROM @Lines ORDER BY BrandID;
  OPEN brands;
  FETCH NEXT FROM brands INTO @Brand,@Supplier;
  WHILE @@FETCH_STATUS=0
  BEGIN
   DELETE FROM @Allowed;
   INSERT @Allowed EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@Brand,@PartyID=@PartyID,@Search=NULL,@RequireSupplierScope=1,@SupplierID=@Supplier;
   IF NOT EXISTS(SELECT 1 FROM @Allowed WHERE PartyID=@PartyID)
    THROW 51330,'The customer is outside the marketer scope for a brand.',1;
   FETCH NEXT FROM brands INTO @Brand,@Supplier;
  END;
  CLOSE brands;
  DEALLOCATE brands;
 END;

 IF @RequiredBrand IS NOT NULL AND EXISTS(SELECT 1 FROM @Lines WHERE BrandID<>@RequiredBrand)
  THROW 51331,'The lines do not belong to the selected brand.',1;
 IF @RequiredProduct IS NOT NULL AND NOT EXISTS(SELECT 1 FROM @Lines WHERE ProductID=@RequiredProduct)
  THROW 51331,'The product is outside the approved cart.',1;
 IF @ValidateOnly=1
 BEGIN
 -- The limit applies to the product total across all of its package levels.
 DECLARE @Violation nvarchar(2048);
 ;WITH LimitedProducts AS (
  SELECT DISTINCT p.ProductID,p.Name,p.MinimumPurchaseQuantity FROM @Lines l
  JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID WHERE p.MinimumPurchaseQuantity IS NOT NULL
 ), Factors AS (
  SELECT ProductID,0 Position,CONVERT(decimal(38,0),1) Factor FROM LimitedProducts
  UNION ALL
  SELECT f.ProductID,l.Position,CONVERT(decimal(38,0),f.Factor*l.Factor) FROM Factors f
  JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=f.ProductID AND l.Position=f.Position+1
 ), Totals AS (
  SELECT l.ProductID,SUM(CONVERT(decimal(38,0),l.Quantity)*f.Factor) Quantity
  FROM @Lines l JOIN Factors f ON f.ProductID=l.ProductID AND f.Position=l.Position GROUP BY l.ProductID
 )
 SELECT TOP(1) @Violation=CONCAT(N'حداقل خرید «',p.Name,N'» ',p.MinimumPurchaseQuantity,N' عدد است. تعداد فعلی ',t.Quantity,N' عدد است.')
 FROM LimitedProducts p JOIN Totals t ON t.ProductID=p.ProductID
 WHERE t.Quantity<p.MinimumPurchaseQuantity ORDER BY p.ProductID;
 IF @Violation IS NOT NULL
 BEGIN
  SET @Violation=REPLACE(@Violation,N'%',N'%%');
  THROW 51295,@Violation,1;
 END;


  RETURN;
 END;

 SELECT q.BrandID,q.BrandName,q.SupplierPartyID,q.SupplierName,@PartyID CustomerPartyID,
  p.PersonID MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(p.FirstName,N' ',p.LastName)),N''),q.SupplierName) ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 ORDER BY q.BrandName,q.BrandID;
 SELECT LineID,BrandID,Position,ProductID,UnitID,Quantity,ProductName,UnitName FROM @Lines ORDER BY LineID;
END;
GO
