-- Requires patches 177 and 199.
IF COL_LENGTH('dbo.CommerceProducts','MinimumPurchaseQuantity') IS NULL
 ALTER TABLE dbo.CommerceProducts ADD MinimumPurchaseQuantity int NULL
 CONSTRAINT CK_CommerceProducts_MinimumPurchaseQuantity CHECK(MinimumPurchaseQuantity>0);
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
    IF @ProductID IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND IsActive=1)
        THROW 51171,'Invalid supplier.',1;
    IF @ProductID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party)
        THROW 51171,'Supplier cannot be changed.',1;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND b.IsActive=1)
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

 SELECT * FROM @Lines ORDER BY LineID;
 SELECT p.ProductID,
 (SELECT l.Position position,CONVERT(varchar(20),SUM(CONVERT(bigint,l.Quantity))) quantity
  FROM @Lines l WHERE l.ProductID=p.ProductID GROUP BY l.Position ORDER BY l.Position FOR JSON PATH) Packages
 FROM (SELECT DISTINCT ProductID FROM @Lines) p ORDER BY p.ProductID;
END;
GO
