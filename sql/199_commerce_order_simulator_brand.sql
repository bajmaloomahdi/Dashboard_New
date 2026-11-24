-- Requires patch 192.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceOrderSimulationLookups
 @Actor int,@ProductSearch nvarchar(150)=NULL,@PartySearch nvarchar(150)=NULL,@Selected nvarchar(max)=N'[]',@BrandID int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
 SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM dbo.CommerceProducts p WHERE p.IsActive=1
 AND (@BrandID IS NULL OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands b JOIN dbo.CrmBrands m ON m.BrandID=b.BrandID AND m.IsActive=1
 WHERE b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 AND b.BrandID=@BrandID))
 AND (@ProductSearch IS NULL OR CHARINDEX(@ProductSearch,p.Name)>0 OR CHARINDEX(@ProductSearch,p.ProductCode)>0)
 AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID
 WHERE l.ProductID=p.ProductID AND l.CanOrder=1 AND u.IsActive=1)
 ORDER BY p.Name,p.ProductID;
 SELECT TOP(50) PartyID,COALESCE(NULLIF(TradeName,N''),OfficialName) DisplayName FROM dbo.CrmParties
 WHERE IsActive=1 AND CooperationEndedAt IS NULL AND (@PartySearch IS NULL OR CHARINDEX(@PartySearch,OfficialName)>0 OR CHARINDEX(@PartySearch,TradeName)>0)
 ORDER BY DisplayName,PartyID;
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT l.ProductID,l.PackagingTypeID,u.Name FROM dbo.CommerceProductPackagingLevels l
 JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID AND p.IsActive=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 WHERE l.CanOrder=1 AND l.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 AND (@BrandID IS NULL OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands b JOIN dbo.CrmBrands m ON m.BrandID=b.BrandID AND m.IsActive=1
 WHERE b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 AND b.BrandID=@BrandID))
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
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 WHERE @BrandID IS NULL OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands b
 WHERE b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 AND b.BrandID=@BrandID);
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
