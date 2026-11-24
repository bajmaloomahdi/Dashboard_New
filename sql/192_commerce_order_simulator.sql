-- Requires patches 182, 190 and 191.
CREATE OR ALTER PROCEDURE dbo.sp_RequireCommerceOrderSimulation @Actor int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_ORDER_SIMULATOR_VIEW';
 EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceOrderSimulationLookups
 @Actor int,@ProductSearch nvarchar(150)=NULL,@PartySearch nvarchar(150)=NULL,@Selected nvarchar(max)=N'[]'
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
 SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM dbo.CommerceProducts p WHERE p.IsActive=1
 AND (@ProductSearch IS NULL OR CHARINDEX(@ProductSearch,p.Name)>0 OR CHARINDEX(@ProductSearch,p.ProductCode)>0)
 AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID
 WHERE l.ProductID=p.ProductID AND l.CanOrder=1 AND u.IsActive=1)
 ORDER BY p.Name,p.ProductID;
 SELECT TOP(50) PartyID,COALESCE(NULLIF(TradeName,N''),OfficialName) DisplayName FROM dbo.CrmParties
 WHERE IsActive=1 AND CooperationEndedAt IS NULL AND (@PartySearch IS NULL OR CHARINDEX(@PartySearch,OfficialName)>0 OR CHARINDEX(@PartySearch,TradeName)>0)
 ORDER BY DisplayName,PartyID;
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT l.ProductID,l.PackagingTypeID,u.Name FROM dbo.CommerceProductPackagingLevels l
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 WHERE l.CanOrder=1 AND l.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 ORDER BY l.ProductID,l.Position;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_PrepareCommerceOrderSimulation
 @Actor int,@PartyID int,@BrandID int=NULL,@Items nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
 IF ISNULL(ISJSON(@Items,ARRAY),0)<>1
 OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@BrandID AND IsActive=1))
  THROW 51291,'Invalid simulation input.',1;

 DECLARE @Lines TABLE(LineID int PRIMARY KEY,ProductID int,UnitID int,Quantity int,Position int,ProductName nvarchar(200),UnitName nvarchar(200));
 INSERT @Lines
 SELECT CONVERT(int,j.[key])+1,x.ProductID,x.UnitID,x.Quantity,l.Position,p.Name,u.Name
 FROM OPENJSON(@Items) j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity') x
 JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
 JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.PackagingTypeID=x.UnitID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1;
 IF (SELECT COUNT(*) FROM @Lines) NOT BETWEEN 1 AND 500
 OR (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
 OR EXISTS(SELECT 1 FROM @Lines WHERE ISNULL(Quantity,0)<1)
  THROW 51291,'Invalid purchase lines.',1;

 SELECT * FROM @Lines ORDER BY LineID;
 SELECT p.ProductID,
 (SELECT l.Position position,CONVERT(varchar(20),SUM(CONVERT(bigint,l.Quantity))) quantity
  FROM @Lines l WHERE l.ProductID=p.ProductID GROUP BY l.Position ORDER BY l.Position FOR JSON PATH) Packages
 FROM (SELECT DISTINCT ProductID FROM @Lines) p ORDER BY p.ProductID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_DescribeCommerceOrderSimulation
 @Actor int,@GiftResults nvarchar(max),@DiscountResults nvarchar(max),@LineDiscount bigint=NULL,@OrderDiscount bigint=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
 SELECT r.RuleID,r.Priority,m.Title ModelTitle,v.VersionNumber
 FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID
 WHERE r.RuleID IN (SELECT RuleID FROM OPENJSON(@GiftResults) WITH(RuleID int '$.RuleID'));

 SELECT r.RuleID,r.Priority,m.Title ModelTitle,v.VersionNumber,x.TierID,
 CONVERT(varchar(40),t.DiscountValue) DefinedValue
 FROM OPENJSON(@DiscountResults) WITH(RuleID int '$.RuleID',TierID int '$.TierID') x
 JOIN dbo.CommerceDiscountRules r ON r.RuleID=x.RuleID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceDiscountModels m ON m.ModelID=v.ModelID
 JOIN dbo.CommerceDiscountModelTiers t ON t.TierID=x.TierID AND t.ModelVersionID=v.ModelVersionID;

 SELECT x.GiftProductID,x.GiftUnitID,MAX(x.GiftProductName) GiftProductName,MAX(x.GiftUnit) GiftUnit,
 CONVERT(varchar(40),SUM(x.GiftQuantity)) GiftQuantity
 FROM OPENJSON(@GiftResults) WITH(GiftProductID int '$.GiftProductID',GiftUnitID int '$.GiftUnitID',GiftProductName nvarchar(200) '$.GiftProductName',
 GiftUnit nvarchar(200) '$.GiftUnit',GiftQuantity decimal(38,0) '$.GiftQuantity') x
 GROUP BY x.GiftProductID,x.GiftUnitID ORDER BY GiftProductName,GiftUnit;
 SELECT CONVERT(varchar(20),@LineDiscount+@OrderDiscount) TotalDiscountRial;
END;
GO
IF NOT EXISTS(SELECT 1 FROM dbo.Permissions WHERE PermissionCode=N'COMMERCE_ORDER_SIMULATOR_VIEW')
 INSERT dbo.Permissions(PermissionCode,PermissionName,PermissionGroup)
 VALUES(N'COMMERCE_ORDER_SIMULATOR_VIEW',N'مشاهده شبیه‌ساز سفارش فروش',N'بازرگانی و فروش');
DECLARE @Parent int=(SELECT ParentID FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1);
IF @Parent IS NULL THROW 51291,'Commerce menu prerequisite is missing.',1;
IF NOT EXISTS(SELECT 1 FROM dbo.Menu WHERE Url=N'/commerce/order-simulator')
 EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'شبیه‌ساز سفارش فروش',@MenuKind=N'PAGE',
 @Url=N'/commerce/order-simulator',@Icon=N'CalculatorOutlined',@SortOrder=6;
DECLARE @Menu int=(SELECT MenuID FROM dbo.Menu WHERE ParentID=@Parent AND Url=N'/commerce/order-simulator' AND IsActive=1);
IF @Menu IS NULL THROW 51291,'Simulator menu unavailable.',1;
INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT r.RoleID,@Menu,1,1 FROM dbo.Roles r WHERE r.RoleID=1 AND r.IsActive=1
AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus x WHERE x.RoleID=r.RoleID AND x.MenuID=@Menu);
INSERT dbo.RolePermissions(RoleID,PermissionID,IsActive)
SELECT r.RoleID,p.PermissionID,1 FROM dbo.Roles r CROSS JOIN dbo.Permissions p
WHERE r.RoleID=1 AND r.IsActive=1 AND p.PermissionCode=N'COMMERCE_ORDER_SIMULATOR_VIEW'
AND NOT EXISTS(SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleID=r.RoleID AND x.PermissionID=p.PermissionID);
GO
