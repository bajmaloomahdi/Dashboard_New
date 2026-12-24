-- Patch 262: supplier product category policy, independent of brand and ordering visibility.
GO
IF OBJECT_ID(N'dbo.CrmSupplierCategoryPolicies',N'U') IS NULL
    CREATE TABLE dbo.CrmSupplierCategoryPolicies (
        PartyID int NOT NULL CONSTRAINT PK_CrmSupplierCategoryPolicies PRIMARY KEY,
        PolicyVersion rowversion NOT NULL,
        UpdatedAt datetime2(7) NOT NULL,
        UpdatedBy int NOT NULL,
        CONSTRAINT FK_CrmSupplierCategoryPolicies_Party FOREIGN KEY (PartyID) REFERENCES dbo.CrmParties(PartyID),
        CONSTRAINT FK_CrmSupplierCategoryPolicies_User FOREIGN KEY (UpdatedBy) REFERENCES dbo.Users(UserID)
    );
IF OBJECT_ID(N'dbo.CrmSupplierAllowedCategories',N'U') IS NULL
    CREATE TABLE dbo.CrmSupplierAllowedCategories (
        PartyID int NOT NULL,
        ProductCategoryID int NOT NULL,
        CONSTRAINT PK_CrmSupplierAllowedCategories PRIMARY KEY (PartyID,ProductCategoryID),
        CONSTRAINT FK_CrmSupplierAllowedCategories_Policy FOREIGN KEY (PartyID) REFERENCES dbo.CrmSupplierCategoryPolicies(PartyID),
        CONSTRAINT FK_CrmSupplierAllowedCategories_Category FOREIGN KEY (ProductCategoryID) REFERENCES dbo.CrmProductCategories(ProductCategoryID)
    );
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.CrmSupplierAllowedCategories')
               AND name=N'IX_CrmSupplierAllowedCategories_Category_Party')
    CREATE INDEX IX_CrmSupplierAllowedCategories_Category_Party
        ON dbo.CrmSupplierAllowedCategories(ProductCategoryID,PartyID);
GO
CREATE OR ALTER FUNCTION dbo.fn_CrmSupplierProductCategoryScope(@PartyID int,@ProposedCategoryIDs nvarchar(max))
RETURNS TABLE AS RETURN
(
    WITH Selected AS (
        SELECT a.ProductCategoryID
        FROM dbo.CrmSupplierAllowedCategories a
        JOIN dbo.CrmParties p ON p.PartyID=a.PartyID AND p.CommercialRole='SUPPLIER'
        WHERE a.PartyID=@PartyID AND @ProposedCategoryIDs IS NULL
        UNION ALL
        SELECT TRY_CONVERT(int,value) FROM OPENJSON(@ProposedCategoryIDs)
        WHERE TRY_CONVERT(int,value)>0
    ), Descendants AS (
        SELECT c.ProductCategoryID
        FROM dbo.CrmProductCategories c
        JOIN (SELECT DISTINCT ProductCategoryID FROM Selected) s ON s.ProductCategoryID=c.ProductCategoryID
        UNION ALL
        SELECT c.ProductCategoryID
        FROM dbo.CrmProductCategories c JOIN Descendants d ON d.ProductCategoryID=c.ParentCategoryID
    )
    SELECT c.ProductCategoryID
    FROM dbo.CrmProductCategories c WITH(HOLDLOCK)
    WHERE c.IsActive=1
      AND (NOT EXISTS (SELECT 1 FROM Selected) OR EXISTS (
        SELECT 1 FROM Descendants d WHERE d.ProductCategoryID=c.ProductCategoryID))
);
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetSupplierCategoryPolicy
    @Actor int,@PartyID int,@PreviewCategoryIDs nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
       OR NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW'))
        THROW 51031,N'مجوز مشاهده طرف‌حساب لازم است.',1;
    IF @PreviewCategoryIDs IS NOT NULL AND ISNULL(ISJSON(@PreviewCategoryIDs,ARRAY),0)<>1
        THROW 51024,N'فهرست دسته‌بندی‌ها نامعتبر است.',1;
    IF @PreviewCategoryIDs IS NOT NULL AND (
        (SELECT COUNT(*) FROM OPENJSON(@PreviewCategoryIDs))>500
        OR EXISTS(SELECT 1 FROM OPENJSON(@PreviewCategoryIDs) j
                 WHERE j.type<>2 OR NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories c
                    WHERE c.ProductCategoryID=TRY_CONVERT(int,j.value) AND c.IsActive=1))
        OR EXISTS(SELECT 1 FROM OPENJSON(@PreviewCategoryIDs) GROUP BY TRY_CONVERT(int,value) HAVING COUNT(*)>1))
        THROW 51024,N'دسته‌بندی‌های انتخاب‌شده باید فعال، معتبر و یکتا باشند.',1;
    BEGIN TRAN;
    DECLARE @Lock int,@Resource nvarchar(255)=CONCAT(N'Raga360:SupplierCategory:',@PartyID);
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
    IF @Lock<0
    BEGIN COMMIT; THROW 51026,N'تنظیمات تأمین‌کننده در حال ذخیره است.',1; END;
    DECLARE @Conflicts nvarchar(max)=N'[]',@ConflictCount int=0;
    IF @PreviewCategoryIDs IS NOT NULL AND EXISTS (SELECT 1 FROM OPENJSON(@PreviewCategoryIDs))
    BEGIN
        DECLARE @Invalid TABLE(ProductID int PRIMARY KEY,ProductCode nvarchar(80) NOT NULL);
        INSERT @Invalid
        SELECT p.ProductID,p.ProductCode FROM dbo.CommerceProducts p
        WHERE p.SupplierPartyID=@PartyID AND p.IsActive=1 AND p.ProductCategoryID IS NOT NULL
          AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmSupplierProductCategoryScope(@PartyID,@PreviewCategoryIDs) scope
                         WHERE scope.ProductCategoryID=p.ProductCategoryID)
        OPTION(MAXRECURSION 32767);
        SELECT @ConflictCount=COUNT(*) FROM @Invalid;
        SELECT @Conflicts=(SELECT ProductID,ProductCode FROM @Invalid ORDER BY ProductCode,ProductID FOR JSON PATH);
    END;
    SELECT CONVERT(varchar(18),CONVERT(binary(8),cfg.PolicyVersion),1) AS PolicyVersion,
           (SELECT ProductCategoryID AS id FROM dbo.CrmSupplierAllowedCategories
              WHERE PartyID=p.PartyID ORDER BY ProductCategoryID FOR JSON PATH) AS Categories,
           @ConflictCount AS ConflictCount,@Conflicts AS Conflicts
    FROM dbo.CrmParties p LEFT JOIN dbo.CrmSupplierCategoryPolicies cfg ON cfg.PartyID=p.PartyID
    WHERE p.PartyID=@PartyID AND p.CommercialRole='SUPPLIER';
    COMMIT;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveSupplierCategoryPolicy
    @Actor int,@PartyID int,@CategoryIDs nvarchar(max),@ExpectedVersion varchar(18)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;
    DECLARE @Requested binary(8)=TRY_CONVERT(binary(8),@ExpectedVersion,1);
    IF @ExpectedVersion IS NOT NULL AND (@Requested IS NULL OR DATALENGTH(@ExpectedVersion)<>18)
        THROW 51026,N'نسخه تنظیمات نامعتبر است.',1;
    IF ISNULL(ISJSON(@CategoryIDs,ARRAY),0)<>1
        THROW 51024,N'فهرست دسته‌بندی‌ها نامعتبر است.',1;
    IF (SELECT COUNT(*) FROM OPENJSON(@CategoryIDs))>500
       OR EXISTS(SELECT 1 FROM OPENJSON(@CategoryIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)
       OR EXISTS(SELECT 1 FROM OPENJSON(@CategoryIDs) GROUP BY TRY_CONVERT(int,value) HAVING COUNT(*)>1)
        THROW 51024,N'دسته‌بندی‌های انتخاب‌شده باید معتبر و یکتا باشند.',1;
    DECLARE @Selected TABLE(ID int PRIMARY KEY);
    INSERT @Selected SELECT CONVERT(int,value) FROM OPENJSON(@CategoryIDs);
    DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Version binary(8),
        @Resource nvarchar(255)=CONCAT(N'Raga360:SupplierCategory:',@PartyID);
    BEGIN TRY
        IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION SupplierCategories;
        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
           OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
            THROW 51031,N'مجوز مدیریت طرف‌حساب لازم است.',1;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole='SUPPLIER')
            THROW 51024,N'طرف‌حساب تأمین‌کننده یافت نشد.',1;
        SELECT @Version=PolicyVersion FROM dbo.CrmSupplierCategoryPolicies WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
        IF (@Version IS NULL AND @Requested IS NOT NULL) OR (@Version IS NOT NULL AND (@Requested IS NULL OR @Version<>@Requested))
            THROW 51026,N'تنظیمات هم‌زمان تغییر کرده‌اند؛ صفحه را تازه‌سازی کنید.',1;
        IF EXISTS(SELECT 1 FROM @Selected s WHERE NOT EXISTS(
            SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=s.ID AND IsActive=1))
            THROW 51024,N'دسته‌بندی انتخاب‌شده نامعتبر یا غیرفعال است.',1;

        IF EXISTS(SELECT 1 FROM @Selected)
        BEGIN
            DECLARE @Invalid TABLE(ProductID int PRIMARY KEY,ProductCode nvarchar(80) NOT NULL);
            INSERT @Invalid
            SELECT p.ProductID,p.ProductCode FROM dbo.CommerceProducts p
            WHERE p.SupplierPartyID=@PartyID AND p.IsActive=1 AND p.ProductCategoryID IS NOT NULL
              AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmSupplierProductCategoryScope(@PartyID,@CategoryIDs) scope
                             WHERE scope.ProductCategoryID=p.ProductCategoryID)
            OPTION(MAXRECURSION 32767);
            IF EXISTS(SELECT 1 FROM @Invalid)
            BEGIN
                IF @Own=1 COMMIT;
                SELECT 0 AS Success,N'دسته‌بندی برخی کالاهای فعال با محدودیت جدید سازگار نیست.' AS Message,
                       (SELECT COUNT(*) FROM @Invalid) AS ConflictCount,
                       (SELECT ProductID,ProductCode FROM @Invalid ORDER BY ProductCode,ProductID FOR JSON PATH) AS Conflicts;
                RETURN;
            END;
        END;

        IF @Version IS NULL
            INSERT dbo.CrmSupplierCategoryPolicies(PartyID,UpdatedAt,UpdatedBy) VALUES(@PartyID,SYSDATETIME(),@Actor);
        ELSE UPDATE dbo.CrmSupplierCategoryPolicies SET UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE PartyID=@PartyID;
        DELETE dbo.CrmSupplierAllowedCategories WHERE PartyID=@PartyID;
        INSERT dbo.CrmSupplierAllowedCategories(PartyID,ProductCategoryID) SELECT @PartyID,ID FROM @Selected;
        SELECT @Version=PolicyVersion FROM dbo.CrmSupplierCategoryPolicies WHERE PartyID=@PartyID;
        IF @Own=1 COMMIT;
        SELECT 1 AS Success,N'دسته‌بندی‌های مجاز تأمین‌کننده ذخیره شد.' AS Message,
               CONVERT(varchar(18),@Version,1) AS PolicyVersion;
    END TRY
    BEGIN CATCH
        IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
        ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION SupplierCategories;
        THROW;
    END CATCH;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL,@Actor int=NULL,@SuppliersOnly bit=0,@PartySize int=30,@IncludeCategoryPolicy bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @Actor IS NOT NULL AND dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_VIEW')=0 THROW 51177,'Product permission denied.',1;
    IF @PartySize IS NULL OR @PartySize NOT BETWEEN 1 AND 50 THROW 51293,'Invalid party search size.',1;
    DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
    SELECT TOP (@PartySize) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),PartyID))>0)
      AND (CommercialRole IS NULL OR CommercialRole='SUPPLIER' OR EXISTS (
          SELECT 1 FROM dbo.CrmPartyBrands legacy WHERE legacy.PartyID=CrmParties.PartyID
              AND legacy.IsActive=1 AND (legacy.CommercialRelationship IS NULL OR (CrmParties.CommercialRole='SALES_AGENT' AND legacy.CommercialRelationship='SUPPLIER'))))
    ORDER BY label,PartyID;
    IF @SuppliersOnly=1 RETURN;
    IF @Actor IS NULL
    BEGIN
    SELECT pb.PartyBrandID value,b.Name label FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1 ORDER BY b.Name;
    END
    ELSE
    BEGIN
      SELECT pb.PartyBrandID value,b.Name label,pb.BrandID,pb.CommercialRelationship,pb.IsActive LinkActive,b.IsActive BrandActive,
        party.CommercialRole,party.IsActive SupplierActive,party.CooperationEndedAt,
        CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1) CommercialVersion,
        CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THEN 0 ELSE 1 END) CanManageRelationship,
        CONVERT(bit,CASE WHEN pb.IsActive=1 AND b.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER') THEN 1 ELSE 0 END) Selectable
      FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID JOIN dbo.CrmParties party ON party.PartyID=pb.PartyID
      WHERE pb.PartyID=@Party AND ((pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER') AND b.IsActive=1) OR pb.PartyBrandID=@PartyBrand)
      ORDER BY b.Name,pb.PartyBrandID;
    END;
    IF @IncludeCategoryPolicy=1 AND @Party IS NOT NULL
    BEGIN
        BEGIN TRAN;
        DECLARE @ScopeLock int,@ScopeResource nvarchar(255)=CONCAT(N'Raga360:SupplierCategory:',@Party);
        EXEC @ScopeLock=sys.sp_getapplock @Resource=@ScopeResource,@LockMode='Shared',
            @LockOwner='Transaction',@LockTimeout=10000;
        IF @ScopeLock<0
        BEGIN COMMIT; THROW 51026,N'تنظیمات تأمین‌کننده در حال ذخیره است.',1; END;
    END;
    SELECT c.ProductCategoryID value,c.DisplayName label,c.ParentCategoryID
    FROM dbo.fn_CrmSupplierProductCategoryScope(@Party,NULL) scope
    JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=scope.ProductCategoryID
    ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID OPTION (MAXRECURSION 32767);
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
    IF @IncludeCategoryPolicy=1
        SELECT CONVERT(bit,CASE WHEN EXISTS(
            SELECT 1 FROM dbo.CrmSupplierAllowedCategories a
            JOIN dbo.CrmParties p ON p.PartyID=a.PartyID AND p.CommercialRole='SUPPLIER'
            WHERE a.PartyID=@Party
        ) THEN 1 ELSE 0 END) AS RequiresCategory;
    IF @IncludeCategoryPolicy=1 AND @Party IS NOT NULL COMMIT;
END
GO
ALTER PROCEDURE dbo.sp_SaveCommerceProduct
    @ProductID int,@Party int,@Code nvarchar(80),@Name nvarchar(200),@ShortName nvarchar(100),@Barcode nvarchar(100),
    @Description nvarchar(2000),@PartyBrand int,@Category int,@Active bit,@Actor int,@MinimumPurchaseQuantity int=NULL,@SetMinimum bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @PermissionCode nvarchar(100) = CASE WHEN @ProductID IS NULL THEN N'COMMERCE_PRODUCT_CREATE' ELSE N'COMMERCE_PRODUCT_EDIT' END;
    DECLARE @AccessLock int;
    EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
        @LockOwner='Transaction', @LockTimeout=10000;
    IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
    IF dbo.fn_CommerceProductHasAccess(@Actor,@PermissionCode)=0
        THROW 51177,'Commerce product permission denied.',1;
    DECLARE @CategoryLock int,@CategoryResource nvarchar(255)=CONCAT(N'Raga360:SupplierCategory:',@Party);
    EXEC @CategoryLock=sys.sp_getapplock @Resource=@CategoryResource,@LockMode='Shared',
        @LockOwner='Transaction',@LockTimeout=10000;
    IF @CategoryLock<0 THROW 51026,N'تنظیمات تأمین‌کننده در حال ذخیره است.',1;
    SET @Code=TRIM(@Code);
    SET @Name=TRIM(@Name);
    IF NULLIF(@Code,N'') IS NULL OR NULLIF(@Name,N'') IS NULL THROW 51170,'Required fields.',1;
    IF @MinimumPurchaseQuantity<=0 THROW 51170,'Invalid minimum purchase quantity.',1;
    IF @ProductID IS NULL AND @PartyBrand IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND CommercialRole='SALES_AGENT')
        BEGIN
            COMMIT;
            SELECT 0 AS Success, N'نماینده فروش نمی‌تواند تأمین‌کننده کالای بدون برند باشد.' AS Message;
            RETURN;
        END;
    IF @ProductID IS NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmParties s WITH(HOLDLOCK) WHERE s.PartyID=@Party AND s.IsActive=1
          AND (s.CommercialRole IS NULL OR s.CommercialRole='SUPPLIER' OR EXISTS (
              SELECT 1 FROM dbo.CrmPartyBrands legacy WITH(HOLDLOCK)
              WHERE legacy.PartyID=s.PartyID AND legacy.IsActive=1
                AND (legacy.CommercialRelationship IS NULL OR
                     (s.CommercialRole='SALES_AGENT' AND legacy.CommercialRelationship='SUPPLIER'))))
    )
        THROW 51171,'Invalid supplier.',1;
    DECLARE @PreviousCategory int,@PreviouslyActive bit;
    IF @ProductID IS NOT NULL
    BEGIN
        SELECT @PreviousCategory=ProductCategoryID,@PreviouslyActive=IsActive
        FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party;
        IF @PreviouslyActive IS NULL THROW 51171,'Supplier cannot be changed.',1;
    END;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1)
        THROW 51172,'Invalid brand.',1;
    DECLARE @Activating bit=IIF(@PreviouslyActive=0 AND @Active=1,1,0);
    DECLARE @Restricted bit=IIF(EXISTS (
        SELECT 1 FROM dbo.CrmSupplierAllowedCategories a
        JOIN dbo.CrmParties p WITH(HOLDLOCK) ON p.PartyID=a.PartyID AND p.CommercialRole='SUPPLIER'
        WHERE a.PartyID=@Party
    ),1,0);
    IF @Restricted=1 AND @Category IS NULL
       AND (@ProductID IS NULL OR @Activating=1 OR @PreviousCategory IS NOT NULL)
        THROW 51176,N'انتخاب دسته‌بندی مجاز برای این تأمین‌کننده الزامی است.',1;
    DECLARE @CategoryAllowed bit=0;
    IF @Category IS NOT NULL
        SELECT @CategoryAllowed=1 FROM dbo.fn_CrmSupplierProductCategoryScope(@Party,NULL)
        WHERE ProductCategoryID=@Category OPTION (MAXRECURSION 32767);
    IF @Category IS NOT NULL AND @CategoryAllowed=0
       AND (@Restricted=1 OR @ProductID IS NULL OR @PreviousCategory IS NULL OR @PreviousCategory<>@Category OR @Activating=1)
    BEGIN
        THROW 51176,N'دسته‌بندی در دامنه مجاز این تأمین‌کننده نیست.',1;
    END;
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
ALTER PROCEDURE dbo.sp_Crm_DeleteRecord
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
        (NULL, N'CrmSupplierCategoryPolicies', N'تنظیمات دسته‌بندی تأمین‌کننده'),
        (NULL, N'CrmSupplierAllowedCategories', N'دسته‌بندی‌های مجاز تأمین‌کننده'),
        (NULL, N'CrmCommercialAgentCategoryPolicies', N'تنظیمات گروه نماینده'),
        (NULL, N'CrmCommercialAgentAllowedCategories', N'گروه‌های مجاز نماینده'),
        (NULL, N'CrmCommercialOperatorAllowedCategories', N'گروه‌های مجاز ویزیتور'),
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
    DECLARE @OrphanPartyBrand NVARCHAR(400) = N'(t.CommercialRelationship IS NULL OR t.CommercialRelationship=''CRM_ONLY'') AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = t.PartyBrandID)';
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmPartyRoles', N'PartyID', NULL), (N'CrmPartyPositions', N'PartyID', NULL),
                                  (N'CrmPartySupplementaryInfo', N'PartyID', NULL), (N'CrmPartyBrands', N'PartyID', @OrphanPartyBrand);
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmCommercialAgentCategoryPolicies',N'PartyID',N'NOT EXISTS (SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories x WHERE x.PartyID=t.PartyID)');
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmSupplierCategoryPolicies',N'PartyID',
            N'NOT EXISTS (SELECT 1 FROM dbo.CrmSupplierAllowedCategories x WHERE x.PartyID=t.PartyID)');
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
        IF @EntityCode=N'PARTY'
        BEGIN
            DECLARE @SupplierCategoryLock int,@SupplierCategoryResource nvarchar(255)=CONCAT(N'Raga360:SupplierCategory:',@RecordID);
            EXEC @SupplierCategoryLock=sys.sp_getapplock @Resource=@SupplierCategoryResource,@LockMode='Exclusive',
                @LockOwner='Transaction',@LockTimeout=10000;
            IF @SupplierCategoryLock<0
            BEGIN COMMIT; SELECT 0 AS Success,N'تنظیمات دسته‌بندی طرف‌حساب در حال تغییر است.' AS Message; RETURN; END;
            IF EXISTS (SELECT 1 FROM dbo.CrmSupplierAllowedCategories WHERE PartyID=@RecordID)
            BEGIN COMMIT; SELECT 0 AS Success,N'ابتدا محدودیت دسته‌بندی این تأمین‌کننده را پاک کنید.' AS Message; RETURN; END;
        END;
        IF @EntityCode=N'PARTY_BRAND_CATEGORY' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories d JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=d.PartyBrandID JOIN dbo.CrmParties p WITH(UPDLOCK,HOLDLOCK) ON p.PartyID=pb.PartyID WHERE d.PartyBrandCategoryID=@RecordID AND p.CommercialRole IS NULL)
        BEGIN COMMIT TRAN; SELECT 0 AS Success,N'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.' AS Message; RETURN; END;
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
            WHERE PartyBrandID = @ParentPartyBrandID AND CommercialRelationship='CRM_ONLY'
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
