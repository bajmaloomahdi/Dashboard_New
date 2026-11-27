-- Requires the CRM order-customer rules (186) and existing product packaging.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutGroups
 @Actor int, @Items nvarchar(max), @PartyID int=NULL, @Channel varchar(8)='SHOP'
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
  LineID int PRIMARY KEY, ProductID int, UnitID int, Quantity int, BrandID int, SupplierPartyID int,
  ProductName nvarchar(200), UnitName nvarchar(200), BrandName nvarchar(200), SupplierName nvarchar(500)
 );
 INSERT @Lines
 SELECT CONVERT(int,j.[key])+1,p.ProductID,u.PackagingTypeID,x.Quantity,b.BrandID,p.SupplierPartyID,
  p.Name,u.Name,b.Name,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName)
 FROM OPENJSON(@Items) j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity') x
 JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
 JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.PackagingTypeID=x.UnitID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID AND s.IsActive=1 AND s.CooperationEndedAt IS NULL
 WHERE x.Quantity>0;
 IF (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
  THROW 51331,'A product, brand, supplier, or packaging is unavailable.',1;
 IF EXISTS(SELECT 1 FROM @Lines GROUP BY BrandID HAVING COUNT(DISTINCT SupplierPartyID)>1)
  THROW 51332,'A brand has multiple suppliers in the cart.',1;

 IF @Channel='MARKETER'
 BEGIN
  DECLARE @Brand int;
  DECLARE @Allowed table(PartyID int,DisplayName nvarchar(500));
  DECLARE brands CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT BrandID FROM @Lines ORDER BY BrandID;
  OPEN brands;
  FETCH NEXT FROM brands INTO @Brand;
  WHILE @@FETCH_STATUS=0
  BEGIN
   DELETE FROM @Allowed;
   INSERT @Allowed EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@Brand,@PartyID=@PartyID,@Search=NULL;
   IF NOT EXISTS(SELECT 1 FROM @Allowed WHERE PartyID=@PartyID)
    THROW 51330,'The customer is outside the marketer scope for a brand.',1;
   FETCH NEXT FROM brands INTO @Brand;
  END;
  CLOSE brands;
  DEALLOCATE brands;
 END;

 SELECT q.BrandID,q.BrandName,q.SupplierPartyID,q.SupplierName,@PartyID CustomerPartyID,
  p.PersonID MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(p.FirstName,N' ',p.LastName)),N''),q.SupplierName) ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 ORDER BY q.BrandName,q.BrandID;
 SELECT LineID,BrandID,ProductID,UnitID,Quantity,ProductName,UnitName FROM @Lines ORDER BY LineID;
END;
GO
