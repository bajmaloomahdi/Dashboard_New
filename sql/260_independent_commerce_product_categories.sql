-- Patch 260: orderable product category assignment is independent of CRM brand mappings.
GO
ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL,@Actor int=NULL,@SuppliersOnly bit=0,@PartySize int=30
AS
BEGIN
    SET NOCOUNT ON;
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
    SELECT c.ProductCategoryID value,c.DisplayName label,c.ParentCategoryID
    FROM dbo.CrmProductCategories c WHERE c.IsActive=1
    ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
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
    IF @ProductID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party)
        THROW 51171,'Supplier cannot be changed.',1;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1)
        THROW 51172,'Invalid brand.',1;
    IF @Category IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK)
                       WHERE ProductCategoryID=@Category AND IsActive=1)
       AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts
                       WHERE ProductID=@ProductID AND ProductCategoryID=@Category)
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
