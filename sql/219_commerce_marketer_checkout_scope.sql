-- Scope internal order entry to the signed-in person's supplier relationships and CRM customer rules.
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
 JOIN dbo.CrmPartyBrands pb ON pb.PartyID=supplier.PartyID AND pb.IsActive=1
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 WHERE u.UserID=@Actor AND u.IsActive=1
);
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetAuthorizedOrderCustomers
    @Actor int,@BrandID int,@PartyID int=NULL,@Search nvarchar(150)=NULL,@RequireSupplierScope bit=0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @PersonID int;
    SELECT @PersonID=p.PersonID FROM dbo.Users u JOIN dbo.CrmPersons p ON p.PersonID=u.CrmPersonID
    WHERE u.UserID=@Actor AND u.IsActive=1 AND p.IsActive=1 AND p.CooperationEndedAt IS NULL;
    SELECT TOP(50) p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName
    FROM dbo.CrmParties p
    WHERE p.IsActive=1 AND p.CooperationEndedAt IS NULL AND (@PartyID IS NULL OR p.PartyID=@PartyID)
      AND (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
      AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WHERE r.CrmPersonID=@PersonID AND (@BrandID IS NULL OR r.BrandID=@BrandID) AND r.IsActive=1 AND r.DeletedAt IS NULL
        AND EXISTS(SELECT 1 FROM dbo.CrmBrands b WHERE b.BrandID=r.BrandID AND b.IsActive=1)
        AND ((@RequireSupplierScope=0 AND @BrandID IS NOT NULL)
             OR EXISTS(SELECT 1 FROM dbo.fn_CommerceMarketerBrands(@Actor) scope WHERE scope.BrandID=r.BrandID))
        AND (r.AccessMode='SELECTED' OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=p.PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1)) AND (
        r.AccessMode='ALL' OR (r.AccessMode='SELECTED' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleParties x WHERE x.RuleID=r.RuleID AND x.PartyID=p.PartyID AND x.IsActive=1 AND x.DeletedAt IS NULL))
        OR (r.AccessMode='CLASSIFIED'
           AND (NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes t WHERE t.RuleID=r.RuleID)
             OR EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=t.PartyTypeID
                        JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID AND ct.IsActive=1 WHERE t.RuleID=r.RuleID AND t.IsActive=1 AND t.DeletedAt IS NULL AND c.PartyID=p.PartyID AND c.IsActive=1))
           AND (NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities a WHERE a.RuleID=r.RuleID)
             OR EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmPartyClassifications c ON c.ActivityID=a.ActivityID
                        JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID AND ca.IsActive=1 JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=ca.PartyTypeID AND ct.IsActive=1
                        WHERE a.RuleID=r.RuleID AND a.IsActive=1 AND a.DeletedAt IS NULL AND c.PartyID=p.PartyID AND c.IsActive=1)))))
    ORDER BY DisplayName,p.PartyID;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceMarketerCheckoutOptions
 @Actor int,@BrandID int=NULL,@CustomerSearch nvarchar(150)=NULL,@ProductSearch nvarchar(150)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Scope table(PartyBrandID int PRIMARY KEY,BrandID int,SupplierPartyID int,BrandName nvarchar(200));
 INSERT @Scope SELECT PartyBrandID,BrandID,SupplierPartyID,BrandName FROM dbo.fn_CommerceMarketerBrands(@Actor);
 IF @BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM @Scope WHERE BrandID=@BrandID)
  THROW 51335,'A brand is outside the order entry scope.',1;

 SELECT DISTINCT BrandID,BrandName FROM @Scope ORDER BY BrandName,BrandID;
 EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@BrandID,@Search=@CustomerSearch,@RequireSupplierScope=1;

 DECLARE @Products table(ProductID int PRIMARY KEY,ProductCode nvarchar(100),Name nvarchar(250),BrandName nvarchar(200));
 INSERT @Products SELECT TOP(50) p.ProductID,p.ProductCode,p.Name,s.BrandName
 FROM dbo.CommerceProducts p JOIN @Scope s ON s.PartyBrandID=p.PartyBrandID AND s.SupplierPartyID=p.SupplierPartyID
 WHERE p.IsActive=1 AND (@BrandID IS NULL OR s.BrandID=@BrandID)
 AND (@ProductSearch IS NULL OR CHARINDEX(@ProductSearch,p.Name)>0 OR CHARINDEX(@ProductSearch,p.ProductCode)>0)
 AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l
            JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
            WHERE l.ProductID=p.ProductID AND l.CanOrder=1)
 ORDER BY p.Name,p.ProductID;
 SELECT ProductID,ProductCode,Name,BrandName FROM @Products ORDER BY Name,ProductID;
 SELECT l.ProductID,u.PackagingTypeID,u.Name
 FROM @Products p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 ORDER BY l.ProductID,l.Position;
END;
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
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
    SELECT 1 FROM dbo.fn_CommerceMarketerBrands(@Actor) scope
    WHERE scope.BrandID=l.BrandID AND scope.SupplierPartyID=l.SupplierPartyID))
   THROW 51335,'A brand or supplier is outside the order entry scope.',1;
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
