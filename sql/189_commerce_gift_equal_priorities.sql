-- Requires patch 188.
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceGifts
 @Actor int,@PartyID int,@BrandID int=NULL,@OnDate date,@Items nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 IF @OnDate IS NULL OR ISNULL(ISJSON(@Items,ARRAY),0)<>1
 OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@BrandID AND IsActive=1))
  THROW 51271,'Invalid gift calculation input.',1;
 CREATE TABLE #Input(ProductID int,UnitID int,Quantity int);
 INSERT #Input SELECT ProductID,UnitID,Quantity FROM OPENJSON(@Items)
 WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity');
 IF (SELECT COUNT(*) FROM #Input) NOT BETWEEN 1 AND 500 OR EXISTS(SELECT 1 FROM #Input WHERE ISNULL(Quantity,0)<1)
  THROW 51271,'Invalid purchase quantities.',1;
 -- Match each purchased product to its active group and ancestors.
 ;WITH Ancestors AS (
  SELECT DISTINCT p.ProductID,c.ProductCategoryID,c.ParentCategoryID
  FROM #Input i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
  UNION ALL
  SELECT a.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 )
 SELECT DISTINCT ProductID,ProductCategoryID INTO #Categories FROM Ancestors OPTION(MAXRECURSION 32767);
 -- Capture candidates once and use a fixed order across all effective documents.
 SELECT r.* INTO #Rules FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
 AND (r.BrandID IS NULL OR r.BrandID=@BrandID)
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1
  JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
 AND (EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x JOIN #Input i ON i.ProductID=x.ProductID WHERE x.RuleID=r.RuleID)
  OR EXISTS(SELECT 1 FROM #Categories c WHERE c.ProductCategoryID=r.ProductCategoryID));

 SELECT r.RuleID,x.ProductID INTO #Matches FROM #Rules r JOIN dbo.CommerceGiftRuleProducts x ON x.RuleID=r.RuleID
 UNION
 SELECT r.RuleID,c.ProductID FROM #Rules r JOIN #Categories c ON c.ProductCategoryID=r.ProductCategoryID;

 ;WITH Products AS (SELECT ProductID FROM #Input UNION SELECT GiftProductID FROM #Rules),
 Conversion AS (
  SELECT p.ProductID,0 Position,u.PackagingTypeID,CONVERT(decimal(38,0),1) Multiplier
  FROM Products x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
  CROSS JOIN dbo.PackagingTypes u WHERE u.IsBase=1 AND u.IsActive=1
  UNION ALL
  SELECT c.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(38,0),c.Multiplier*l.Factor)
  FROM Conversion c JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=c.ProductID AND l.Position=c.Position+1
 )
 SELECT c.ProductID,c.PackagingTypeID,c.Multiplier INTO #Units
 FROM Conversion c JOIN dbo.PackagingTypes u ON u.PackagingTypeID=c.PackagingTypeID AND u.IsActive=1;
 IF EXISTS(SELECT 1 FROM #Input i LEFT JOIN #Units u ON u.ProductID=i.ProductID AND u.PackagingTypeID=i.UnitID WHERE u.ProductID IS NULL)
  THROW 51271,'Invalid purchase packaging.',1;
 SELECT i.ProductID,SUM(i.Quantity*u.Multiplier) PurchaseQuantity INTO #Purchase
 FROM #Input i JOIN #Units u ON u.ProductID=i.ProductID AND u.PackagingTypeID=i.UnitID GROUP BY i.ProductID;
 SELECT * INTO #Remaining FROM #Purchase;
 CREATE TABLE #Awards(RuleID int,DocumentID int,ModelVersionID int,TierID int,
  ParticipatingBaseQuantity decimal(38,0),GiftProductID int,GiftUnitID int,GiftQuantity decimal(38,0),GiftBaseQuantity decimal(38,0),PRIMARY KEY(RuleID,GiftProductID));
 CREATE TABLE #Participation(RuleID int,ProductID int,PurchaseQuantity decimal(38,0),PRIMARY KEY(RuleID,ProductID));
 DECLARE @Rule int,@Document int,@Version int,@PurchaseUnit int,@GiftProduct int,@GiftUnit int,@Scope varchar(6),@Brand int,@SameProduct int,@Priority int,@PreviousPriority int;
 DECLARE @Total decimal(38,0),@BuyFactor decimal(38,0),@GiftFactor decimal(38,0),@Gift decimal(38,0),
 @Threshold decimal(38,0),@Tier int,@Method varchar(10);
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT r.RuleID,r.DocumentID,r.ModelVersionID,r.PurchaseUnitID,COALESCE(r.GiftProductID,m.ProductID),r.GiftUnitID,r.Scope,r.BrandID,m.ProductID,r.Priority
 FROM #Rules r LEFT JOIN #Matches m ON m.RuleID=r.RuleID AND r.GiftProductID IS NULL
 ORDER BY r.Priority,r.RuleID,m.ProductID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand,@SameProduct,@Priority;
 WHILE @@FETCH_STATUS=0
 BEGIN
  -- All rules at one priority evaluate the same remaining purchase.
  IF @PreviousPriority<>@Priority
   DELETE remaining FROM #Remaining remaining
   WHERE EXISTS (
    SELECT 1 FROM #Participation p JOIN #Rules r ON r.RuleID=p.RuleID
    WHERE r.Priority=@PreviousPriority AND p.ProductID=remaining.ProductID
   );
  SET @PreviousPriority=@Priority;
  SET @Total=NULL;
  SET @BuyFactor=1;
  SET @GiftFactor=(SELECT Multiplier FROM #Units WHERE ProductID=@GiftProduct AND PackagingTypeID=@GiftUnit);
  SET @Tier=NULL;
  IF @Scope='SINGLE'
   SET @BuyFactor=(SELECT u.Multiplier FROM dbo.CommerceGiftRuleProducts x JOIN #Units u ON u.ProductID=x.ProductID
     AND u.PackagingTypeID=@PurchaseUnit WHERE x.RuleID=@Rule);
  IF @GiftFactor IS NOT NULL AND @BuyFactor IS NOT NULL
  BEGIN
   INSERT #Participation
   SELECT @Rule,r.ProductID,r.PurchaseQuantity FROM #Remaining r JOIN #Matches x
   ON x.RuleID=@Rule AND x.ProductID=r.ProductID
   WHERE (@SameProduct IS NULL OR r.ProductID=@SameProduct) AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
    WHERE p.ProductID=r.ProductID AND b.BrandID=@Brand AND b.IsActive=1));
   SELECT @Total=SUM(PurchaseQuantity) FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct);
   SELECT TOP(1) @Tier=t.TierID,@Threshold=t.MinQuantity*@BuyFactor,@Gift=t.GiftQuantity,@Method=v.Method
   FROM dbo.CommerceGiftModelTiers t JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=t.ModelVersionID
   WHERE t.ModelVersionID=@Version AND t.MinQuantity*@BuyFactor<=@Total ORDER BY t.MinQuantity DESC;
   IF @Tier IS NOT NULL
   BEGIN
    IF @Method='MULTIPLE' SET @Gift=@Gift*CONVERT(decimal(38,0),(@Total-@Total%@Threshold)/@Threshold);
    INSERT #Awards VALUES(@Rule,@Document,@Version,@Tier,@Total,@GiftProduct,@GiftUnit,@Gift,@Gift*@GiftFactor);
   END
   ELSE DELETE FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct);
  END;
  FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand,@SameProduct,@Priority;
 END;
 CLOSE rules_cursor;
 DEALLOCATE rules_cursor;
 SELECT a.*, p.Name GiftProductName,u.Name GiftUnit FROM #Awards a JOIN #Rules r ON r.RuleID=a.RuleID
 JOIN dbo.CommerceProducts p ON p.ProductID=a.GiftProductID JOIN dbo.PackagingTypes u ON u.PackagingTypeID=a.GiftUnitID ORDER BY r.Priority,a.RuleID,a.GiftProductID;
 SELECT * FROM #Participation ORDER BY RuleID,ProductID;
 ;WITH Delivery AS (
 SELECT ProductID,PurchaseQuantity,CONVERT(decimal(38,0),0) GiftQuantity FROM #Purchase
 UNION ALL SELECT GiftProductID,0,GiftBaseQuantity FROM #Awards
 )
 SELECT d.ProductID,p.Name ProductName,SUM(d.PurchaseQuantity) PurchaseQuantity,SUM(d.GiftQuantity) GiftQuantity,
 SUM(d.PurchaseQuantity+d.GiftQuantity) TotalDeliveryQuantity FROM Delivery d JOIN dbo.CommerceProducts p ON p.ProductID=d.ProductID
 GROUP BY d.ProductID,p.Name ORDER BY p.Name,d.ProductID;
END;
GO
