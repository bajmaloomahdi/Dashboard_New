-- Requires patches 179, 223, 234, 238, 241, 245 and 246. Does not update existing rows during installation.

CREATE OR ALTER FUNCTION dbo.fn_CommerceProductOrderability(@ProductID int)
RETURNS TABLE AS RETURN
(
 SELECT p.ProductID,flags.*, IIF(flags.ProductInactive=0 AND flags.SupplierInactive=0 AND flags.BrandInactive=0
   AND flags.LegacyRelationship=0 AND flags.InvalidRelationship=0 AND flags.PackagingMissing=0,CONVERT(bit,1),CONVERT(bit,0)) CatalogEligible,
  CASE WHEN flags.ProductInactive=1 THEN 'PRODUCT_INACTIVE'
       WHEN flags.SupplierInactive=1 THEN 'SUPPLIER_INACTIVE'
       WHEN flags.BrandInactive=1 THEN 'BRAND_INACTIVE'
       WHEN flags.LegacyRelationship=1 THEN 'LEGACY_RELATIONSHIP'
       WHEN flags.InvalidRelationship=1 THEN 'INVALID_RELATIONSHIP'
       WHEN flags.PackagingMissing=1 THEN 'PACKAGING_MISSING'
       WHEN flags.BasePriceMissing=1 THEN 'BASE_PRICE_MISSING' ELSE 'READY' END OrderabilityStatus
 FROM dbo.CommerceProducts p LEFT JOIN dbo.CrmParties supplier ON supplier.PartyID=p.SupplierPartyID
 LEFT JOIN dbo.CrmPartyBrands link ON link.PartyBrandID=p.PartyBrandID LEFT JOIN dbo.CrmBrands b ON b.BrandID=link.BrandID
 CROSS APPLY(SELECT
  CONVERT(bit,IIF(p.IsActive=1,0,1)) ProductInactive,
  CONVERT(bit,IIF(supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL,0,1)) SupplierInactive,
  CONVERT(bit,IIF(b.BrandID IS NOT NULL AND b.IsActive=0,1,0)) BrandInactive,
  CONVERT(bit,IIF(link.PartyBrandID IS NOT NULL AND link.PartyID=p.SupplierPartyID AND link.CommercialRelationship IS NULL,1,0)) LegacyRelationship,
  CONVERT(bit,IIF(link.PartyBrandID IS NULL OR link.PartyID<>p.SupplierPartyID OR link.IsActive=0 OR b.BrandID IS NULL OR link.CommercialRelationship NOT IN ('SUPPLIER'),1,0)) InvalidRelationship,
  CONVERT(bit,IIF(EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1),0,1)) PackagingMissing,
  CONVERT(bit,IIF(EXISTS(SELECT 1 FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED' AND d.EffectiveFrom<=CONVERT(date,SYSDATETIME()) AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=CONVERT(date,SYSDATETIME()))),0,1)) BasePriceMissing
 ) flags
 WHERE p.ProductID=@ProductID
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL,@Actor int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Actor IS NOT NULL AND dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_VIEW')=0 THROW 51177,'Product permission denied.',1;
    SELECT TOP (30) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,OfficialName)>0 OR CHARINDEX(@Search,TradeName)>0)
      AND (CommercialRole IS NULL OR CommercialRole='SUPPLIER' OR EXISTS (
          SELECT 1 FROM dbo.CrmPartyBrands legacy WHERE legacy.PartyID=CrmParties.PartyID
              AND legacy.IsActive=1 AND legacy.CommercialRelationship IS NULL))
    ORDER BY label,PartyID;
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
    SELECT c.ProductCategoryID value,c.DisplayName label FROM dbo.CrmProductCategories c WHERE c.IsActive=1
      AND (@PartyBrand IS NULL OR EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
        WHERE pc.ProductCategoryID=c.ProductCategoryID AND pc.IsActive=1 AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND pb.PartyID=@Party AND pb.PartyBrandID=@PartyBrand))
    ORDER BY c.DisplayName;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProducts
    @Search nvarchar(200)=NULL,@Party int=NULL,@Brand int=NULL,@Category int=NULL,@Active bit=NULL,
    @Page int=1,@Size int=20,@Sort varchar(12)='name',@Descending bit=0,
    @GridFilters nvarchar(max)=NULL,@Actor int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Actor IS NOT NULL AND dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_VIEW')=0 THROW 51177,'Product permission denied.',1;
    DECLARE @StatusFilters TABLE(Code varchar(32) PRIMARY KEY);
    IF @Actor IS NOT NULL
      INSERT @StatusFilters SELECT DISTINCT CONVERT(varchar(32),value) FROM OPENJSON(@GridFilters,'$.orderability');
    DECLARE @Pattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Search,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    DECLARE @Code nvarchar(200)=NULLIF(TRIM(JSON_VALUE(@GridFilters,'$.code')),N'');
    DECLARE @Name nvarchar(200)=NULLIF(TRIM(JSON_VALUE(@GridFilters,'$.name')),N'');
    DECLARE @CodePattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Code,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    DECLARE @NamePattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Name,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    SELECT p.ProductID,p.ProductCode,p.Name,p.IsActive,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName,
        b.Name BrandName,c.DisplayName CategoryName INTO #Matches
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID
    LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID
    WHERE (@Search IS NULL OR p.Name LIKE @Pattern ESCAPE N'~' OR p.ProductCode LIKE @Pattern ESCAPE N'~')
      AND (@Party IS NULL OR p.SupplierPartyID=@Party) AND (@Brand IS NULL OR b.BrandID=@Brand)
      AND (@Category IS NULL OR p.ProductCategoryID=@Category) AND (@Active IS NULL OR p.IsActive=@Active)
      AND (@Code IS NULL OR p.ProductCode LIKE @CodePattern ESCAPE N'~')
      AND (@Name IS NULL OR p.Name LIKE @NamePattern ESCAPE N'~')
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.party'))
           OR p.SupplierPartyID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@GridFilters,'$.party')))
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.brand'))
           OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@GridFilters,'$.brand')))
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.category'))
           OR p.ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@GridFilters,'$.category')))
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.active'))
           OR p.IsActive IN (SELECT TRY_CONVERT(bit,value) FROM OPENJSON(@GridFilters,'$.active')));
    DECLARE @HasStatusFilter bit=IIF(EXISTS(SELECT 1 FROM @StatusFilters),1,0);
    DECLARE @Orderability TABLE(ProductID int PRIMARY KEY, ProductInactive bit,SupplierInactive bit,BrandInactive bit,LegacyRelationship bit,
      InvalidRelationship bit,PackagingMissing bit,BasePriceMissing bit,CatalogEligible bit,OrderabilityStatus varchar(32));
    IF @HasStatusFilter=1
    BEGIN
      INSERT @Orderability SELECT f.* FROM #Matches m CROSS APPLY dbo.fn_CommerceProductOrderability(m.ProductID) f;
      DELETE m FROM #Matches m JOIN @Orderability f ON f.ProductID=m.ProductID
      WHERE NOT EXISTS(SELECT 1 FROM @StatusFilters s WHERE
        (s.Code=f.OrderabilityStatus AND s.Code='READY') OR (s.Code='PRODUCT_INACTIVE' AND f.ProductInactive=1)
        OR (s.Code='SUPPLIER_INACTIVE' AND f.SupplierInactive=1) OR (s.Code='BRAND_INACTIVE' AND f.BrandInactive=1)
        OR (s.Code='LEGACY_RELATIONSHIP' AND f.LegacyRelationship=1) OR (s.Code='INVALID_RELATIONSHIP' AND f.InvalidRelationship=1)
        OR (s.Code='PACKAGING_MISSING' AND f.PackagingMissing=1) OR (s.Code='BASE_PRICE_MISSING' AND f.BasePriceMissing=1));
    END;
    SELECT COUNT(*) Total FROM #Matches;
    IF @Actor IS NULL
    BEGIN
      SELECT * FROM #Matches
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             ProductID
    OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
    END
    ELSE IF @HasStatusFilter=1
    BEGIN
      ;WITH Page AS (SELECT * FROM #Matches
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             ProductID
    OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY)
      SELECT p.*,f.OrderabilityStatus,f.CatalogEligible,f.ProductInactive,f.SupplierInactive,f.BrandInactive,f.LegacyRelationship,f.InvalidRelationship,f.PackagingMissing,f.BasePriceMissing
      FROM Page p JOIN @Orderability f ON f.ProductID=p.ProductID
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             p.ProductID;
    END
    ELSE
    BEGIN
      ;WITH Page AS (SELECT * FROM #Matches
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             ProductID
    OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY)
      SELECT p.*,f.OrderabilityStatus,f.CatalogEligible,f.ProductInactive,f.SupplierInactive,f.BrandInactive,f.LegacyRelationship,f.InvalidRelationship,f.PackagingMissing,f.BasePriceMissing
      FROM Page p CROSS APPLY dbo.fn_CommerceProductOrderability(p.ProductID) f
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             p.ProductID;
    END;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProduct @ProductID int,@Actor int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Actor IS NOT NULL AND dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_VIEW')=0 THROW 51177,'Product permission denied.',1;
    SELECT p.*,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName,
        NULLIF(TRIM(CONCAT(c.FirstName,N' ',c.LastName)),N'') CreatedByName,
        NULLIF(TRIM(CONCAT(e.FirstName,N' ',e.LastName)),N'') UpdatedByName
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    LEFT JOIN dbo.Users c ON c.UserID=p.CreatedBy LEFT JOIN dbo.Users e ON e.UserID=p.UpdatedBy
    WHERE p.ProductID=@ProductID;
    SELECT l.Position,l.PackagingTypeID,t.Name,l.Factor,l.CanOrder
    FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes t ON t.PackagingTypeID=l.PackagingTypeID
    WHERE l.ProductID=@ProductID ORDER BY l.Position DESC;
    IF @Actor IS NOT NULL SELECT * FROM dbo.fn_CommerceProductOrderability(@ProductID);
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialBrand
    @PartyID int,
    @BrandID int,
    @Relationship varchar(100),
    @Actor int,
    @ExpectedVersion binary(8) = NULL,
    @DirectSales bit = 0,
    @Areas nvarchar(max) = N'[]',
    @Active bit = NULL,
    @ResolveLegacyOnly bit = 0,
    @ExpectedPartyBrandID int = NULL,
    @SuppressResolutionResult bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;
    IF @ResolveLegacyOnly=1 AND (@ExpectedPartyBrandID IS NULL OR @ExpectedVersion IS NULL OR @Active IS NOT NULL OR @DirectSales<>0 OR @Areas<>N'[]')
        THROW 51024,N'در تعیین تکلیف، فقط نوع ارتباط مجاز به تغییر است.',1;

    IF @Relationship IS NULL OR @Relationship COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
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

    IF @Relationship='CUSTOMER' AND EXISTS (SELECT 1 FROM @Scope)
        THROW 51024, N'تعریف محدوده فروش برای مشتری مجاز نیست.', 1;

    DECLARE @OwnTransaction bit = CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @OwnTransaction=1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION CrmCommercialBrand;
        DECLARE @Resource nvarchar(255)=N'CrmPartyBrandCategory:'+CONVERT(nvarchar(20),@PartyID), @Lock int;
        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
        THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;

        DECLARE @Role varchar(11), @Link int, @Version binary(8), @SavedRelationship varchar(11), @CurrentActive bit;
        SELECT @Role = CommercialRole FROM dbo.CrmParties WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID = @PartyID AND (IsActive = 1 OR @Active=0) AND (@ResolveLegacyOnly=0 OR CooperationEndedAt IS NULL);
        IF @Role IS NULL OR @Role <> @Relationship
            THROW 51024, N'نقش تجاری طرف‌حساب با نوع رابطه سازگار نیست.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmBrands WITH (UPDLOCK,HOLDLOCK) WHERE BrandID=@BrandID AND (IsActive=1 OR @Active=0))
            THROW 51025, N'برند فعال یافت نشد.', 1;

        SELECT @Link = PartyBrandID, @Version = CommercialVersion, @SavedRelationship=CommercialRelationship,@CurrentActive=IsActive
        FROM dbo.CrmPartyBrands WITH (UPDLOCK,HOLDLOCK)
        WHERE PartyID=@PartyID AND BrandID=@BrandID AND (@ResolveLegacyOnly=0 OR PartyBrandID=@ExpectedPartyBrandID);
        IF (@Link IS NULL AND @ExpectedVersion IS NOT NULL)
            OR (@Link IS NOT NULL AND (@ExpectedVersion IS NULL OR @ExpectedVersion <> @Version))
            THROW 51026, N'رابطه تغییر کرده است. اطلاعات را تازه‌سازی کنید.', 1;

        IF @ResolveLegacyOnly=1 AND (@Link IS NULL OR @SavedRelationship IS NOT NULL OR EXISTS(
            SELECT 1 FROM dbo.CrmPartyBrands other WHERE other.PartyID=@PartyID AND other.BrandID=@BrandID AND other.PartyBrandID<>@Link))
            THROW 51026,N'ارتباط قدیمی دیگر قابل تعیین تکلیف نیست یا ارتباط تکراری وجود دارد.',1;

        -- Status-only writes keep the sales areas, direct-sales flag and commercial identity intact.
        IF @Active IS NOT NULL
        BEGIN
            IF @Link IS NULL OR @SavedRelationship IS NULL OR @SavedRelationship<>@Relationship
                THROW 51024,N'ارتباط تجاری تعیین‌شده برای تغییر وضعیت یافت نشد.',1;
            IF @CurrentActive<>@Active
                UPDATE dbo.CrmPartyBrands SET IsActive=@Active,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
                WHERE PartyBrandID=@Link;
            -- Preserve the existing customer-only behavior for legacy analytical category rows.
            IF @Relationship='CUSTOMER' AND @Active=0
                UPDATE dbo.CrmPartyBrandCategories SET IsActive=0,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
                WHERE PartyBrandID=@Link AND IsActive=1;
            SELECT @Version=CommercialVersion FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link;
            IF @OwnTransaction=1 COMMIT TRANSACTION;
            SELECT @Link AS PartyBrandID,CONVERT(varchar(18),@Version,1) AS CommercialVersion;
            RETURN;
        END;

        IF @Relationship='SUPPLIER' AND EXISTS (
            SELECT 1 FROM dbo.CrmPartyBrands
            WHERE BrandID=@BrandID AND CommercialRelationship='SUPPLIER' AND PartyID<>@PartyID)
            THROW 51027, N'برای این برند قبلاً تأمین‌کننده تعیین شده است.', 1;

        IF @Relationship IN ('SALES_AGENT','CUSTOMER') AND ISNULL(@SavedRelationship,'')<>@Relationship AND (
            EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH (HOLDLOCK) WHERE PartyBrandID=@Link)
            OR EXISTS (SELECT 1 FROM dbo.CommerceOrders WITH (HOLDLOCK) WHERE BrandID=@BrandID AND SupplierPartyID=@PartyID))
            THROW 51028, N'این ارتباط به کالا یا سفارش تأمین‌کننده وابسته است و نمی‌تواند به نمایندگی یا ارتباط مشتری تبدیل شود.', 1;

        IF @ResolveLegacyOnly=1
        BEGIN
            IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link AND DirectSalesEnabled=1 AND @Relationship<>'SUPPLIER')
                OR (@Relationship='CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=@Link))
                THROW 51024,N'تنظیمات موجود با نقش تجاری سازگار نیست و باید جداگانه بررسی شوند.',1;
            UPDATE dbo.CrmPartyBrands SET CommercialRelationship=@Relationship,Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
            WHERE PartyBrandID=@Link AND CommercialRelationship IS NULL AND CommercialVersion=@ExpectedVersion;
            IF @@ROWCOUNT<>1 THROW 51026,N'ارتباط تغییر کرده است. اطلاعات را تازه‌سازی کنید.',1;
            SELECT @Version=CommercialVersion FROM dbo.CrmPartyBrands WHERE PartyBrandID=@Link;
            IF @OwnTransaction=1 COMMIT TRANSACTION;
            IF @SuppressResolutionResult=0 SELECT @Link AS PartyBrandID,CONVERT(varchar(18),@Version,1) AS CommercialVersion;
            RETURN;
        END;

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
                IsActive=CASE WHEN @Relationship='CUSTOMER' THEN 1 ELSE IsActive END,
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_ResolveLegacyCommercialBrands
 @Actor int,@PartyID int,@Selection nvarchar(max),@Mode varchar(8)='PREVIEW',@ExpectedRole varchar(11)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
    OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES'))
    THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
 IF @Mode IS NULL OR @Mode NOT IN ('PREVIEW','APPLY') OR ISNULL(ISJSON(@Selection,ARRAY),0)<>1
    OR (SELECT COUNT(*) FROM OPENJSON(@Selection)) NOT BETWEEN 1 AND 500
    THROW 51024,N'فهرست ارتباط‌های انتخاب‌شده معتبر نیست.',1;
 DECLARE @Selected TABLE(PartyBrandID int PRIMARY KEY,ExpectedVersion binary(8));
 IF EXISTS(SELECT 1 FROM OPENJSON(@Selection) j OUTER APPLY OPENJSON(j.value) WITH(PartyBrandID int '$.partyBrandId',Version varchar(100) '$.version') x
           WHERE x.PartyBrandID IS NULL OR x.PartyBrandID<=0 OR LEN(x.Version)<>18 OR TRY_CONVERT(binary(8),x.Version,1) IS NULL)
    OR EXISTS(SELECT 1 FROM OPENJSON(@Selection) WITH(PartyBrandID int '$.partyBrandId') GROUP BY PartyBrandID HAVING COUNT(*)>1)
    THROW 51024,N'شناسه یا نسخه ارتباط معتبر نیست.',1;
 INSERT @Selected SELECT PartyBrandID,CONVERT(binary(8),Version,1) FROM OPENJSON(@Selection) WITH(PartyBrandID int '$.partyBrandId',Version varchar(18) '$.version');
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID),@Role varchar(11),@PartyActive bit;
 BEGIN TRY
  IF @Mode='APPLY'
  BEGIN
   IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION LegacyBrandResolution;
   EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
   IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
   EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
   IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
   IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THROW 51031,N'شما دسترسی لازم برای این عملیات را ندارید.',1;
   SELECT @Role=CommercialRole,@PartyActive=IIF(IsActive=1 AND CooperationEndedAt IS NULL,1,0) FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
   IF @Role IS NULL OR @ExpectedRole IS NULL OR @Role<>@ExpectedRole THROW 51026,N'نقش تجاری تغییر کرده است. پیش‌نمایش را دوباره دریافت کنید.',1;
  END
  ELSE SELECT @Role=CommercialRole,@PartyActive=IIF(IsActive=1 AND CooperationEndedAt IS NULL,1,0) FROM dbo.CrmParties WHERE PartyID=@PartyID;
  DECLARE @Results TABLE(PartyBrandID int PRIMARY KEY,BrandID int NULL,BrandName nvarchar(200) NULL,CommercialVersion varchar(18) NULL,
    ProposedRelationship varchar(11) NULL,IsActive bit NULL,DirectSalesEnabled bit NULL,SalesAreaCount int NULL,ReasonCode varchar(32),Reason nvarchar(300));
  INSERT @Results
  SELECT chosen.PartyBrandID,pb.BrandID,b.Name,CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1),@Role,pb.IsActive,pb.DirectSalesEnabled,
    (SELECT COUNT(*) FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=pb.PartyBrandID),checks.Code,
    CASE checks.Code WHEN 'MISSING' THEN N'ارتباط برای این طرف‌حساب یافت نشد.' WHEN 'VERSION' THEN N'ارتباط تغییر کرده است. فهرست را تازه‌سازی کنید.'
     WHEN 'ALREADY_TYPED' THEN N'نوع رابطه قبلاً تعیین شده است.' WHEN 'PARTY' THEN N'طرف‌حساب یا نقش تجاری معتبر و فعال نیست.'
     WHEN 'BRAND' THEN N'برند فعال نیست.' WHEN 'DUPLICATE' THEN N'ارتباط دیگری برای همین برند و طرف‌حساب وجود دارد.'
     WHEN 'SUPPLIER_CONFLICT' THEN N'برای این برند قبلاً تأمین‌کننده تعیین شده است.' WHEN 'DEPENDENCY' THEN N'ارتباط به کالا یا سفارش تأمین‌کننده وابسته است.'
     WHEN 'SETTINGS' THEN N'تنظیمات فروش موجود با نقش پیشنهادی ناسازگار است و نیاز به بررسی جداگانه دارد.' ELSE N'قابل تعیین تکلیف' END
  FROM @Selected chosen LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=chosen.PartyBrandID AND pb.PartyID=@PartyID LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
  CROSS APPLY(SELECT CASE WHEN pb.PartyBrandID IS NULL THEN 'MISSING' WHEN pb.CommercialVersion<>chosen.ExpectedVersion THEN 'VERSION'
    WHEN pb.CommercialRelationship IS NOT NULL THEN 'ALREADY_TYPED' WHEN ISNULL(@PartyActive,0)=0 OR @Role IS NULL OR @Role NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER') THEN 'PARTY'
    WHEN b.IsActive<>1 OR b.BrandID IS NULL THEN 'BRAND' WHEN EXISTS(SELECT 1 FROM dbo.CrmPartyBrands other WHERE other.PartyID=@PartyID AND other.BrandID=pb.BrandID AND other.PartyBrandID<>pb.PartyBrandID) THEN 'DUPLICATE'
    WHEN @Role='SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands supply WHERE supply.BrandID=pb.BrandID AND supply.CommercialRelationship='SUPPLIER' AND supply.PartyID<>@PartyID) THEN 'SUPPLIER_CONFLICT'
    WHEN @Role IN ('SALES_AGENT','CUSTOMER') AND (EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.PartyBrandID=pb.PartyBrandID) OR EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE o.SupplierPartyID=@PartyID AND o.BrandID=pb.BrandID)) THEN 'DEPENDENCY'
    WHEN (pb.DirectSalesEnabled=1 AND @Role<>'SUPPLIER') OR (@Role='CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=pb.PartyBrandID)) THEN 'SETTINGS'
    ELSE 'READY' END Code) checks;
  IF @Mode='PREVIEW'
  BEGIN
   SELECT *,CONVERT(bit,IIF(ReasonCode='READY',1,0)) Allowed FROM @Results ORDER BY BrandName,PartyBrandID;
   RETURN;
  END;
  IF EXISTS(SELECT 1 FROM @Results WHERE ReasonCode<>'READY') THROW 51026,N'یکی از ارتباط‌ها دیگر قابل تعیین تکلیف نیست. پیش‌نمایش را دوباره دریافت کنید.',1;
  DECLARE @Applied TABLE(PartyBrandID int,CommercialVersion varchar(18));
  DECLARE @BrandID int,@LinkID int,@Version binary(8);
  DECLARE selected_links CURSOR LOCAL FAST_FORWARD FOR SELECT r.BrandID,r.PartyBrandID,s.ExpectedVersion FROM @Results r JOIN @Selected s ON s.PartyBrandID=r.PartyBrandID ORDER BY r.BrandID,r.PartyBrandID;
  OPEN selected_links;
  FETCH NEXT FROM selected_links INTO @BrandID,@LinkID,@Version;
  WHILE @@FETCH_STATUS=0
  BEGIN
   EXEC dbo.sp_Crm_SaveCommercialBrand @PartyID=@PartyID,@BrandID=@BrandID,@Relationship=@Role,@Actor=@Actor,@ExpectedVersion=@Version,@ResolveLegacyOnly=1,@ExpectedPartyBrandID=@LinkID,@SuppressResolutionResult=1;
   INSERT @Applied SELECT PartyBrandID,CONVERT(varchar(18),CONVERT(binary(8),CommercialVersion),1) FROM dbo.CrmPartyBrands WHERE PartyBrandID=@LinkID;
   FETCH NEXT FROM selected_links INTO @BrandID,@LinkID,@Version;
  END;
  CLOSE selected_links; DEALLOCATE selected_links;
  IF @Own=1 COMMIT;
  SELECT * FROM @Applied ORDER BY PartyBrandID;
 END TRY BEGIN CATCH
  IF @Mode='APPLY'
  BEGIN
   IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
   ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION LegacyBrandResolution;
  END;
  THROW;
 END CATCH;
END;
GO
