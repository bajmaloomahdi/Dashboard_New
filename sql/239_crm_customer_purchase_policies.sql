-- Requires 238: customer brand relations. Existing purchase behavior remains unrestricted.
IF OBJECT_ID(N'dbo.CrmPartyProductCategories',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.CrmPartyProductCategories (
        PartyID int NOT NULL REFERENCES dbo.CrmParties(PartyID),
        ProductCategoryID int NOT NULL REFERENCES dbo.CrmProductCategories(ProductCategoryID),
        CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
        CreatedBy int NULL REFERENCES dbo.Users(UserID),
        CONSTRAINT PK_CrmPartyProductCategories PRIMARY KEY(PartyID,ProductCategoryID));
    INSERT dbo.CrmPartyProductCategories(PartyID,ProductCategoryID)
    SELECT DISTINCT pb.PartyID,pc.ProductCategoryID
    FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
    JOIN dbo.CrmParties p ON p.PartyID=pb.PartyID
    WHERE p.CommercialRole='CUSTOMER' AND pc.IsActive=1 AND pc.ProductCategoryID IS NOT NULL;
END;
IF OBJECT_ID(N'dbo.CrmCustomerPurchasePolicies',N'U') IS NULL
    CREATE TABLE dbo.CrmCustomerPurchasePolicies (
        PartyID int NOT NULL PRIMARY KEY REFERENCES dbo.CrmParties(PartyID),
        RestrictBrands bit NOT NULL DEFAULT 0,
        RestrictCategories bit NOT NULL DEFAULT 0,
        PolicyVersion rowversion NOT NULL,
        UpdatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
        UpdatedBy int NOT NULL REFERENCES dbo.Users(UserID));
IF OBJECT_ID(N'dbo.CrmCustomerPurchaseAllowedBrands',N'U') IS NULL
    CREATE TABLE dbo.CrmCustomerPurchaseAllowedBrands (
        PartyID int NOT NULL REFERENCES dbo.CrmCustomerPurchasePolicies(PartyID),
        BrandID int NOT NULL REFERENCES dbo.CrmBrands(BrandID),
        CONSTRAINT PK_CrmCustomerPurchaseAllowedBrands PRIMARY KEY(PartyID,BrandID));
IF OBJECT_ID(N'dbo.CrmCustomerPurchaseAllowedCategories',N'U') IS NULL
    CREATE TABLE dbo.CrmCustomerPurchaseAllowedCategories (
        PartyID int NOT NULL REFERENCES dbo.CrmCustomerPurchasePolicies(PartyID),
        ProductCategoryID int NOT NULL REFERENCES dbo.CrmProductCategories(ProductCategoryID),
        CONSTRAINT PK_CrmCustomerPurchaseAllowedCategories PRIMARY KEY(PartyID,ProductCategoryID));
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCustomerMarketAssociations @PartyID int
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER') RETURN;
 SELECT COALESCE((SELECT BrandID AS id FROM dbo.CrmPartyBrands WHERE PartyID=@PartyID AND IsActive=1 ORDER BY BrandID FOR JSON PATH),N'[]') AS Brands,
        COALESCE((SELECT ProductCategoryID AS id FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID ORDER BY ProductCategoryID FOR JSON PATH),N'[]') AS Categories;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCustomerMarketAssociations
 @PartyID int,@Actor int,@Brands nvarchar(max),@Categories nvarchar(max),@ExpectedBrands nvarchar(max),@ExpectedCategories nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF ISNULL(ISJSON(@Brands,ARRAY),0)<>1 OR ISNULL(ISJSON(@Categories,ARRAY),0)<>1
 OR ISNULL(ISJSON(@ExpectedBrands,ARRAY),0)<>1 OR ISNULL(ISJSON(@ExpectedCategories,ARRAY),0)<>1
 OR EXISTS(SELECT 1 FROM OPENJSON(@Brands) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@Categories) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@ExpectedBrands) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@ExpectedCategories) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
  THROW 51024,N'فهرست برند یا دسته‌بندی نامعتبر است.',1;
 DECLARE @B table(ID int PRIMARY KEY); DECLARE @C table(ID int PRIMARY KEY); DECLARE @EB table(ID int PRIMARY KEY); DECLARE @EC table(ID int PRIMARY KEY);
 INSERT @B SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@Brands);
 INSERT @C SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@Categories);
 INSERT @EB SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@ExpectedBrands);
 INSERT @EC SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@ExpectedCategories);
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255)=N'CrmPartyBrandCategory:'+CONVERT(nvarchar(20),@PartyID);
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION CustomerMarket;
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER' AND IsActive=1)
   THROW 51024,N'طرف‌حساب مشتری فعال یافت نشد.',1;
  IF EXISTS(SELECT BrandID FROM dbo.CrmPartyBrands WHERE PartyID=@PartyID AND IsActive=1 EXCEPT SELECT ID FROM @EB)
  OR EXISTS(SELECT ID FROM @EB EXCEPT SELECT BrandID FROM dbo.CrmPartyBrands WHERE PartyID=@PartyID AND IsActive=1)
  OR EXISTS(SELECT ProductCategoryID FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID EXCEPT SELECT ID FROM @EC)
  OR EXISTS(SELECT ID FROM @EC EXCEPT SELECT ProductCategoryID FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID)
   THROW 51026,N'اطلاعات هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.',1;
  IF EXISTS(SELECT 1 FROM @B x WHERE NOT EXISTS(SELECT 1 FROM @EB WHERE ID=x.ID) AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=x.ID AND IsActive=1))
  OR EXISTS(SELECT 1 FROM @C x WHERE NOT EXISTS(SELECT 1 FROM @EC WHERE ID=x.ID) AND NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID=x.ID AND IsActive=1))
   THROW 51024,N'برند یا دسته‌بندی انتخاب‌شده فعال نیست.',1;
  -- Do not alter a legacy relation that is still in use as a supplier.
  IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.CommercialRelationship IS NULL
    AND ((pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID)) OR (pb.IsActive=0 AND EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID)))
    AND (EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.PartyBrandID=pb.PartyBrandID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE o.SupplierPartyID=@PartyID AND o.BrandID=pb.BrandID)
        OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrandSalesAreas a WHERE a.PartyBrandID=pb.PartyBrandID)))
   THROW 51028,N'ارتباط قدیمی دارای وابستگی تجاری است و قابل تغییر نیست.',1;
  UPDATE pb SET IsActive=0,CommercialRelationship='CUSTOMER',Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.IsActive=1 AND NOT EXISTS(SELECT 1 FROM @B WHERE ID=pb.BrandID);
  UPDATE pb SET IsActive=1,CommercialRelationship='CUSTOMER',Date_LastUpdate=SYSDATETIME(),UserID_LastUpdate=@Actor
  FROM dbo.CrmPartyBrands pb JOIN @B b ON b.ID=pb.BrandID WHERE pb.PartyID=@PartyID AND pb.IsActive=0;
  INSERT dbo.CrmPartyBrands(PartyID,BrandID,IsActive,CommercialRelationship,DirectSalesEnabled,Date_InsertFirst,UserID_InsertFirst)
  SELECT @PartyID,b.ID,1,'CUSTOMER',0,SYSDATETIME(),@Actor FROM @B b
  WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=b.ID);
  DELETE FROM dbo.CrmPartyProductCategories WHERE PartyID=@PartyID AND NOT EXISTS(SELECT 1 FROM @C WHERE ID=ProductCategoryID);
  INSERT dbo.CrmPartyProductCategories(PartyID,ProductCategoryID,CreatedBy)
  SELECT @PartyID,c.ID,@Actor FROM @C c WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyProductCategories x WHERE x.PartyID=@PartyID AND x.ProductCategoryID=c.ID);
  IF @Own=1 COMMIT;
  SELECT 1 AS Success,N'اطلاعات تحلیلی ذخیره شد.' AS Message;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION CustomerMarket;
  THROW;
 END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCustomerPurchasePolicy @PartyID int
AS
BEGIN
 SET NOCOUNT ON;
 SELECT COALESCE(p.RestrictBrands,0) RestrictBrands,COALESCE(p.RestrictCategories,0) RestrictCategories,
        CONVERT(varchar(18),CONVERT(binary(8),p.PolicyVersion),1) PolicyVersion,
        COALESCE((SELECT BrandID AS id FROM dbo.CrmCustomerPurchaseAllowedBrands WHERE PartyID=c.PartyID ORDER BY BrandID FOR JSON PATH),N'[]') Brands,
        COALESCE((SELECT ProductCategoryID AS id FROM dbo.CrmCustomerPurchaseAllowedCategories WHERE PartyID=c.PartyID ORDER BY ProductCategoryID FOR JSON PATH),N'[]') Categories
 FROM dbo.CrmParties c LEFT JOIN dbo.CrmCustomerPurchasePolicies p ON p.PartyID=c.PartyID
 WHERE c.PartyID=@PartyID AND c.CommercialRole='CUSTOMER';
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCustomerPurchasePolicy
 @PartyID int,@Actor int,@RestrictBrands bit,@RestrictCategories bit,@Brands nvarchar(max),@Categories nvarchar(max),@ExpectedVersion binary(8)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @RestrictBrands IS NULL OR @RestrictCategories IS NULL OR ISNULL(ISJSON(@Brands,ARRAY),0)<>1 OR ISNULL(ISJSON(@Categories,ARRAY),0)<>1
 OR EXISTS(SELECT 1 FROM OPENJSON(@Brands) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
 OR EXISTS(SELECT 1 FROM OPENJSON(@Categories) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<1)
  THROW 51024,N'تنظیمات محدودیت خرید نامعتبر است.',1;
 DECLARE @B table(ID int PRIMARY KEY); DECLARE @C table(ID int PRIMARY KEY);
 INSERT @B SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@Brands);
 INSERT @C SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@Categories);
 IF (@RestrictBrands=1 AND NOT EXISTS(SELECT 1 FROM @B)) OR (@RestrictCategories=1 AND NOT EXISTS(SELECT 1 FROM @C))
  THROW 51024,N'برای هر محدودیت فعال حداقل یک گزینه انتخاب کنید.',1;
 IF @RestrictBrands=0 DELETE FROM @B;
 IF @RestrictCategories=0 DELETE FROM @C;
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Version binary(8),@Resource nvarchar(255)=N'CrmCustomerPurchasePolicy:'+CONVERT(nvarchar(20),@PartyID);
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION CustomerPurchasePolicy;
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole='CUSTOMER' AND IsActive=1)
   THROW 51024,N'طرف‌حساب مشتری فعال یافت نشد.',1;
  SELECT @Version=PolicyVersion FROM dbo.CrmCustomerPurchasePolicies WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
  IF (@Version IS NULL AND @ExpectedVersion IS NOT NULL) OR (@Version IS NOT NULL AND (@ExpectedVersion IS NULL OR @Version<>@ExpectedVersion))
   THROW 51026,N'محدودیت‌ها هم‌زمان تغییر کرده‌اند؛ صفحه را تازه‌سازی کنید.',1;
  IF EXISTS(SELECT 1 FROM @B x WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=x.ID AND IsActive=1))
  OR EXISTS(SELECT 1 FROM @C x WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID=x.ID AND IsActive=1))
   THROW 51024,N'برند یا دسته‌بندی مجاز باید فعال باشد.',1;
  IF @Version IS NULL INSERT dbo.CrmCustomerPurchasePolicies(PartyID,RestrictBrands,RestrictCategories,UpdatedBy) VALUES(@PartyID,@RestrictBrands,@RestrictCategories,@Actor);
  ELSE UPDATE dbo.CrmCustomerPurchasePolicies SET RestrictBrands=@RestrictBrands,RestrictCategories=@RestrictCategories,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE PartyID=@PartyID;
  DELETE FROM dbo.CrmCustomerPurchaseAllowedBrands WHERE PartyID=@PartyID;
  DELETE FROM dbo.CrmCustomerPurchaseAllowedCategories WHERE PartyID=@PartyID;
  INSERT dbo.CrmCustomerPurchaseAllowedBrands(PartyID,BrandID) SELECT @PartyID,ID FROM @B;
  INSERT dbo.CrmCustomerPurchaseAllowedCategories(PartyID,ProductCategoryID) SELECT @PartyID,ID FROM @C;
  IF @Own=1 COMMIT;
  SELECT 1 AS Success,N'محدودیت‌های خرید ذخیره شد.' AS Message;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION CustomerPurchasePolicy;
  THROW;
 END CATCH;
END;
GO
CREATE OR ALTER FUNCTION dbo.fn_CrmCustomerPurchaseProductAllowed(@PartyID int,@ProductID int)
RETURNS TABLE AS RETURN
(
 WITH Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CommerceProducts p
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1 WHERE p.ProductID=@ProductID
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 )
 SELECT p.ProductID FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmCustomerPurchasePolicies policy ON policy.PartyID=@PartyID
   AND EXISTS(SELECT 1 FROM dbo.CrmParties c WHERE c.PartyID=@PartyID AND c.CommercialRole='CUSTOMER')
 WHERE p.ProductID=@ProductID
 AND (ISNULL(policy.RestrictBrands,0)=0 OR EXISTS(
    SELECT 1 FROM dbo.CrmCustomerPurchaseAllowedBrands allowed
    JOIN dbo.CrmPartyBrands pb ON pb.BrandID=allowed.BrandID AND pb.PartyBrandID=p.PartyBrandID AND pb.IsActive=1
    JOIN dbo.CrmBrands b ON b.BrandID=allowed.BrandID AND b.IsActive=1
    WHERE allowed.PartyID=@PartyID))
 AND (ISNULL(policy.RestrictCategories,0)=0 OR EXISTS(
    SELECT 1 FROM dbo.CrmCustomerPurchaseAllowedCategories allowed JOIN Ancestors a ON a.ProductCategoryID=allowed.ProductCategoryID
    WHERE allowed.PartyID=@PartyID))
);
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_CheckCustomerPurchaseProduct @Actor int,@ProductID int
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @PartyID int=(SELECT PartyID FROM dbo.fn_VisitorCustomerScope(@Actor));
 SELECT ProductID FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@PartyID,@ProductID);
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceShopCatalog
 @Search nvarchar(150)=NULL,@Brands nvarchar(max)=N'[]',@Categories nvarchar(max)=N'[]',
 @Page int=1,@Size int=24,@Descending bit=0,@HomeSection varchar(8)=NULL,@Actor int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 IF (@HomeSection IS NOT NULL AND @HomeSection NOT IN ('FEATURED','RECENT')) OR @Page<1 OR @Size NOT BETWEEN 1 AND 100 OR ISNULL(ISJSON(@Brands,ARRAY),0)<>1
 OR ISNULL(ISJSON(@Categories,ARRAY),0)<>1 THROW 51293,'Invalid catalog filters.',1;

 DECLARE @CustomerPartyID int=(SELECT PartyID FROM dbo.fn_VisitorCustomerScope(@Actor));
 DECLARE @SelectedCategories TABLE(ID int PRIMARY KEY);
 ;WITH CategoryTree AS (
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c
  WHERE c.IsActive=1 AND c.ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Categories))
  UNION ALL
  SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN CategoryTree p ON p.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 INSERT @SelectedCategories SELECT DISTINCT ProductCategoryID FROM CategoryTree OPTION(MAXRECURSION 32767);

 SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.CreatedAt,b.Name BrandName,c.DisplayName CategoryName INTO #Matches
 FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.IsActive=1
 LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
 WHERE p.IsActive=1
 AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@CustomerPartyID,p.ProductID))
 AND (@HomeSection IS NULL OR (@HomeSection='FEATURED' AND p.ShowInShopFeatured=1) OR (@HomeSection='RECENT' AND p.ShowInShopRecent=1))
 AND (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
 OR CHARINDEX(@Search,p.Barcode)>0 OR CHARINDEX(@Search,b.Name)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands)) OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories)) OR EXISTS(SELECT 1 FROM @SelectedCategories t WHERE t.ID=c.ProductCategoryID));
 SELECT COUNT(*) Total FROM #Matches;

 SELECT * INTO #Page FROM #Matches
 ORDER BY CASE WHEN @HomeSection='RECENT' THEN CreatedAt END DESC, CASE WHEN @Descending=0 THEN Name END, CASE WHEN @Descending=1 THEN Name END DESC,ProductID
 OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
 DECLARE @Today date=CONVERT(date,SYSDATETIME());
 SELECT p.*,f.FileID ImageID,CONVERT(varchar(19),price.Amount) BaseSaleAmount FROM #Page p
 OUTER APPLY(SELECT TOP(1) FileID FROM dbo.CommerceProductFiles f WHERE f.ProductID=p.ProductID AND f.IsImage=1
 ORDER BY f.IsPrimary DESC,f.SortOrder,f.FileID) f
 OUTER APPLY (
  SELECT TOP(1) i.Amount
  FROM dbo.CommercePricingDocumentItems i
  JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
  WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
    AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
  ORDER BY d.DocumentID DESC
 ) price
 ORDER BY CASE WHEN @HomeSection='RECENT' THEN p.CreatedAt END DESC, CASE WHEN @Descending=0 THEN p.Name END,CASE WHEN @Descending=1 THEN p.Name END DESC,p.ProductID;

 SELECT l.ProductID,l.PackagingTypeID,u.Name FROM #Page p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name,BrandID;
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories WHERE IsActive=1 ORDER BY SortOrder,DisplayName,ProductCategoryID;
END;

GO

CREATE OR ALTER FUNCTION dbo.fn_VisitorOperatorProducts(@Actor int,@Channel varchar(8),@Brand int,@Party int)
RETURNS TABLE
AS RETURN
(
    SELECT p.ProductID
    FROM dbo.fn_CrmCommercialSalesProducts(@Actor) p
    WHERE @Channel='MARKETER' AND p.BrandID=@Brand
        AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,@Party))
        AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@Party,p.ProductID))
    UNION ALL
    SELECT p.ProductID
    FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
    JOIN dbo.CommerceProducts p ON p.PartyBrandID=scope.PartyBrandID
        AND p.SupplierPartyID=scope.SupplierPartyID AND p.IsActive=1
    WHERE @Channel='PURCHASE' AND scope.BrandID=@Brand AND scope.BuyerPartyID=@Party
        AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@Party,p.ProductID))
);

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
  IF @OwnParty IS NULL
   SELECT @OwnParty=PartyID FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1;
  IF @OwnParty IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@OwnParty)
   THROW 51330,'Checkout requires the account linked to the signed-in user.',1;
  SET @PartyID=@OwnParty;
 END
 ELSE IF @Channel='PURCHASE'
 BEGIN
  DECLARE @Buyer int;
  SELECT @Buyer=MIN(BuyerPartyID) FROM dbo.fn_VisitorPurchaseBrands(@Actor);
  IF @Buyer IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@Buyer)
   THROW 51330,'Checkout requires the authorized representative account.',1;
  SET @PartyID=@Buyer;
 END
 ELSE IF @Channel<>'MARKETER' OR @Channel IS NULL OR @Person IS NULL
  THROW 51330,'Checkout requires an authorized CRM person.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
  THROW 51330,'Customer account is unavailable.',1;
 IF @@TRANCOUNT>0
 BEGIN
  DECLARE @PolicyLock int,@PolicyResource nvarchar(255)=N'CrmCustomerPurchasePolicy:'+CONVERT(nvarchar(20),@PartyID);
  EXEC @PolicyLock=sys.sp_getapplock @Resource=@PolicyResource,@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @PolicyLock<0 THROW 51335,'Customer purchase policy is being edited. Recalculate checkout.',1;
 END;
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
 IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@PartyID,l.ProductID)))
  THROW 51335,'Customer purchase restrictions prohibit a product in the order.',1;
 IF EXISTS(SELECT 1 FROM @Lines GROUP BY BrandID HAVING COUNT(DISTINCT SupplierPartyID)>1)
  THROW 51332,'A brand has multiple suppliers in the cart.',1;

 IF @Channel='MARKETER'
 BEGIN
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
      SELECT 1 FROM dbo.fn_CrmCommercialSalesProducts(@Actor) available WHERE available.ProductID=l.ProductID
          AND available.BrandID=l.BrandID AND available.SupplierPartyID=l.SupplierPartyID))
   THROW 51335,'A brand or supplier is outside the order entry scope.',1;
  IF EXISTS (SELECT 1 FROM (SELECT DISTINCT BrandID FROM @Lines) requested
      WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,requested.BrandID,@PartyID)))
   THROW 51330,'The customer is outside the commercial seller scope for a brand.',1;
 END;

 IF @Channel='PURCHASE' AND EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
  SELECT 1 FROM dbo.fn_VisitorOperatorProducts(@Actor,'PURCHASE',l.BrandID,@PartyID) p WHERE p.ProductID=l.ProductID))
  THROW 51335,'A brand or supplier is outside the purchase scope.',1;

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
  CASE WHEN @Channel='MARKETER' THEN (SELECT MIN(SellerPartyID) FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE BrandID=q.BrandID) END AS OperationalSellerPartyID,
  CASE WHEN @Channel='MARKETER' THEN actor.PersonID ELSE p.PersonID END AS MarketerPersonID,
  COALESCE(NULLIF(TRIM(CASE WHEN @Channel='MARKETER' THEN CONCAT(actor.FirstName,N' ',actor.LastName)
      ELSE CONCAT(p.FirstName,N' ',p.LastName) END),N''),q.SupplierName) AS ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 LEFT JOIN dbo.CrmPersons actor ON actor.PersonID=@Person AND @Channel='MARKETER'
 ORDER BY q.BrandName,q.BrandID;
 SELECT LineID,BrandID,Position,ProductID,UnitID,Quantity,ProductName,UnitName FROM @Lines ORDER BY LineID;
END;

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
              WHERE pb.PartyID=p.PartyID AND ((pb.CommercialRelationship='CUSTOMER' AND pb.IsActive=1) OR
              ((pb.CommercialRelationship IS NULL OR pb.CommercialRelationship<>'CUSTOMER') AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories pbc WHERE pbc.PartyBrandID=pb.PartyBrandID AND pbc.IsActive=1)))) AS ActiveBrandCount,
           (SELECT N'['+STRING_AGG(CONVERT(nvarchar(max),N'"'+STRING_ESCAPE(b.Name,'json')+N'"'),N',')+N']'
              FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID WHERE pb.PartyID=p.PartyID AND pb.IsActive=1) AS MarketBrandNames,
           (SELECT N'['+STRING_AGG(CONVERT(nvarchar(max),N'"'+STRING_ESCAPE(c.DisplayName,'json')+N'"'),N',')+N']'
              FROM dbo.CrmPartyProductCategories pc JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=pc.ProductCategoryID WHERE pc.PartyID=p.PartyID) AS MarketCategoryNames,
           (SELECT COUNT(*) FROM dbo.CrmAddresses ad WHERE ad.PartyID = p.PartyID AND ad.IsActive = 1) AS ActiveAddressCount,
           (SELECT COUNT(*) FROM dbo.CrmContacts c WHERE c.PartyID = p.PartyID AND c.IsActive = 1) AS ActiveContactCount,
           (SELECT COUNT(*) FROM dbo.CrmPartyClassifications pc WHERE pc.PartyID = p.PartyID AND pc.IsActive = 1) AS ClassificationCount,
           pc1.ContactValue AS PrimaryContactValue, pc1.Extension AS PrimaryContactExtension, pc1.TypeName AS PrimaryContactType, mobile.ContactValue AS PrimaryMobile,
           LTRIM(RTRIM(ISNULL(pcti.DisplayName + N' ', N'') + LTRIM(pcper.FirstName + N' ' + pcper.LastName))) AS PrimaryContactPersonName,
           pa1.ProvinceName AS PrimaryAddressProvince, pa1.CountyName AS PrimaryAddressCounty, pa1.CityName AS PrimaryAddressCity,
           NULLIF(pa1.AddressText, N'') AS PrimaryAddressText, pa1.TitleName AS PrimaryAddressTitle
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetBrands
    @SearchText NVARCHAR(200) = NULL,
    @IsActive   BIT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.BrandID, b.Name, b.Name AS DisplayName, b.Description, b.IsActive,
           b.LogoPath, b.LogoMimeType,
           b.Date_InsertFirst, b.UserID_InsertFirst, b.Date_LastUpdate, b.UserID_LastUpdate,
           (SELECT COUNT(DISTINCT pb.PartyID) FROM dbo.CrmPartyBrands pb
              WHERE pb.BrandID=b.BrandID AND ((pb.CommercialRelationship='CUSTOMER' AND pb.IsActive=1) OR
              ((pb.CommercialRelationship IS NULL OR pb.CommercialRelationship<>'CUSTOMER') AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrandCategories pbc WHERE pbc.PartyBrandID=pb.PartyBrandID AND pbc.IsActive=1)))) AS ActivePartyCount
    FROM dbo.CrmBrands b
    WHERE (@SearchText IS NULL OR @SearchText = N''
           OR b.Name LIKE N'%' + @SearchText + N'%'
           OR b.Description LIKE N'%' + @SearchText + N'%')
      AND (@IsActive IS NULL OR b.IsActive = @IsActive)
    ORDER BY b.Name;
END

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetBrandParties
    @BrandID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.PartyID, ISNULL(p.OfficialName, N'') AS PartyDisplayName, p.PartyNature, p.IsActive AS PartyIsActive,
           COUNT(*) AS ActiveRowCount
    FROM dbo.CrmPartyBrands pb
    LEFT JOIN dbo.CrmPartyBrandCategories pbc ON pb.PartyBrandID = pbc.PartyBrandID AND pbc.IsActive=1
    JOIN dbo.CrmParties p ON p.PartyID = pb.PartyID
    WHERE pb.BrandID=@BrandID AND ((pb.CommercialRelationship='CUSTOMER' AND pb.IsActive=1) OR
        ((pb.CommercialRelationship IS NULL OR pb.CommercialRelationship<>'CUSTOMER') AND pbc.PartyBrandCategoryID IS NOT NULL))
    GROUP BY p.PartyID, p.OfficialName, p.PartyNature, p.IsActive
    ORDER BY p.OfficialName;
END

GO
