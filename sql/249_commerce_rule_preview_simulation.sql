-- Requires patches 200, 239, 246 and 247. Preview is read-only and unavailable to checkout channels.
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceGifts
 @Actor int,@PartyID int,@BrandID int=NULL,@OnDate date,@Items nvarchar(max),@Payment varchar(8)=NULL
 ,@CheckoutChannel varchar(8)=NULL,@PreviewDocumentID int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 IF @PreviewDocumentID IS NOT NULL
 BEGIN
  IF @CheckoutChannel IS NOT NULL THROW 51280,'Rule preview is restricted to the order simulator.',1;
  EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
  IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftDocuments WHERE DocumentID=@PreviewDocumentID AND Status IN ('DRAFT','APPROVED'))
   THROW 51291,'The requested rule preview document is unavailable.',1;
 END;
 IF @CheckoutChannel IS NULL
  EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 ELSE
 BEGIN
  IF @BrandID IS NULL OR @Payment IS NULL OR @Payment NOT IN ('CASH','NON_CASH') THROW 51331,'Brand and payment are required.',1;
  EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@Items,@PartyID=@PartyID,
       @Channel=@CheckoutChannel,@RequiredBrand=@BrandID,@ValidateOnly=1;
  IF @PartyID IS NULL SELECT @PartyID=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
  SET @OnDate=CONVERT(date,SYSDATETIME());
 END;
 IF @Payment IS NOT NULL AND @Payment NOT IN ('CASH','NON_CASH') THROW 51271,'Invalid payment method.',1;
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
 WHERE r.IsActive=1 AND (d.Status='APPROVED' OR (d.Status='DRAFT' AND d.DocumentID=@PreviewDocumentID)) AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
 AND (r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment)
 AND (r.BrandID IS NULL OR r.BrandID=@BrandID)
 AND (@BrandID IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@BrandID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1
  JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
;

 SELECT DISTINCT r.RuleID,i.ProductID INTO #Matches
 FROM #Rules r CROSS JOIN (SELECT DISTINCT ProductID FROM #Input) i
 JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers x WHERE x.RuleID=r.RuleID AND x.SupplierPartyID=p.SupplierPartyID))
 AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x WHERE x.RuleID=r.RuleID AND x.ProductID=i.ProductID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID
 WHERE x.RuleID=r.RuleID AND c.ProductID=i.ProductID))
 AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM #Categories c WHERE c.ProductID=i.ProductID AND c.ProductCategoryID=r.ProductCategoryID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands x WHERE x.RuleID=r.RuleID AND x.BrandID=b.BrandID));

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
 DECLARE @PreviewTrace TABLE(RuleID int,GiftProductID int NULL,MatchedQuantity decimal(38,0) NULL,RequiredQuantity decimal(38,0) NULL,TierID int NULL,Threshold decimal(38,0) NULL,Outcome varchar(30),Products nvarchar(max));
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
  SET @Threshold=NULL;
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
   IF @PreviewDocumentID=@Document
    INSERT @PreviewTrace SELECT @Rule,@GiftProduct,@Total,
     (SELECT MIN(MinQuantity)*@BuyFactor FROM dbo.CommerceGiftModelTiers WHERE ModelVersionID=@Version),@Tier,@Threshold,
     CASE WHEN @Total IS NULL THEN CASE WHEN EXISTS(SELECT 1 FROM #Matches WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct)) THEN 'PRIORITY' ELSE 'NO_MATCH' END
      WHEN @Tier IS NULL THEN 'BELOW_TIER' ELSE 'APPLIED' END,
     (SELECT ProductID,CONVERT(varchar(40),PurchaseQuantity) Quantity FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct) FOR JSON PATH);
   IF @Tier IS NOT NULL
   BEGIN
    IF @Method='MULTIPLE' SET @Gift=@Gift*CONVERT(decimal(38,0),(@Total-@Total%@Threshold)/@Threshold);
    INSERT #Awards VALUES(@Rule,@Document,@Version,@Tier,@Total,@GiftProduct,@GiftUnit,@Gift,@Gift*@GiftFactor);
   END
   ELSE DELETE FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct);
  END
  ELSE IF @PreviewDocumentID=@Document
   INSERT @PreviewTrace VALUES(@Rule,@GiftProduct,NULL,NULL,NULL,NULL,CASE WHEN NOT EXISTS(SELECT 1 FROM #Matches WHERE RuleID=@Rule) THEN 'NO_MATCH' ELSE 'PACKAGING_UNAVAILABLE' END,N'[]');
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
 IF @PreviewDocumentID IS NOT NULL
 BEGIN
  SELECT r.RuleID,r.DocumentID,r.Priority,m.Title ModelTitle,v.VersionNumber,
   CONVERT(bit,CASE WHEN eligible.RuleID IS NULL THEN 0 ELSE 1 END) HeaderEligible,
    CONVERT(bit,r.IsActive) ActiveOK,
 CONVERT(bit,CASE WHEN d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate) THEN 1 ELSE 0 END) DateOK,
 CONVERT(bit,CASE WHEN r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment THEN 1 ELSE 0 END) PaymentOK,
 CONVERT(bit,CASE WHEN (r.BrandID IS NULL OR r.BrandID=@BrandID) AND (@BrandID IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@BrandID)) THEN 1 ELSE 0 END) BrandScopeOK,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1 JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1) THEN 1 ELSE 0 END) CustomerTypeOK,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1 JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1) THEN 1 ELSE 0 END) CustomerActivityOK,
   (SELECT p.ProductID,p.Name ProductName,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers x WHERE x.RuleID=r.RuleID AND x.SupplierPartyID=p.SupplierPartyID) THEN 1 ELSE 0 END) SupplierOK,
 CONVERT(bit,CASE WHEN (r.BrandID IS NULL OR r.BrandID=b.BrandID) AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands x WHERE x.RuleID=r.RuleID AND x.BrandID=b.BrandID)) THEN 1 ELSE 0 END) BrandOK,
 CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID AND c.ProductID=p.ProductID)) AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM #Categories c WHERE c.ProductID=p.ProductID AND c.ProductCategoryID=r.ProductCategoryID)) THEN 1 ELSE 0 END) CategoryOK,
 CONVERT(bit,CASE WHEN (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x WHERE x.RuleID=r.RuleID AND x.ProductID=p.ProductID)) THEN 1 ELSE 0 END) ProductOK
 FROM (SELECT DISTINCT ProductID FROM #Input) i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 ORDER BY p.ProductID FOR JSON PATH) ProductConditions,
   (SELECT GiftProductID,CONVERT(varchar(40),MatchedQuantity) MatchedQuantity,CONVERT(varchar(40),RequiredQuantity) RequiredQuantity,TierID,CONVERT(varchar(40),Threshold) Threshold,Outcome,JSON_QUERY(Products) Products FROM @PreviewTrace t WHERE t.RuleID=r.RuleID FOR JSON PATH) Evaluations
  FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
  JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID
  LEFT JOIN #Rules eligible ON eligible.RuleID=r.RuleID
  WHERE r.DocumentID=@PreviewDocumentID ORDER BY r.Priority,r.RuleID;
 END;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceDiscounts
 @Actor int,@PartyID int,@BrandID int=NULL,@OnDate date,@Payment varchar(8)=NULL,@Items nvarchar(max)
 ,@CheckoutChannel varchar(8)=NULL,@PreviewDocumentID int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 IF @PreviewDocumentID IS NOT NULL
 BEGIN
  IF @CheckoutChannel IS NOT NULL THROW 51280,'Rule preview is restricted to the order simulator.',1;
  EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
  IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountDocuments WHERE DocumentID=@PreviewDocumentID AND Status IN ('DRAFT','APPROVED'))
   THROW 51291,'The requested rule preview document is unavailable.',1;
 END;
 IF @CheckoutChannel IS NULL
  EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 ELSE
 BEGIN
  IF @BrandID IS NULL OR @Payment IS NULL OR @Payment NOT IN ('CASH','NON_CASH') THROW 51331,'Brand and payment are required.',1;
  EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=@Actor,@Items=@Items,@PartyID=@PartyID,
       @Channel=@CheckoutChannel,@RequiredBrand=@BrandID,@ValidateOnly=1;
  IF @PartyID IS NULL SELECT @PartyID=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1;
  SET @OnDate=CONVERT(date,SYSDATETIME());
 END;
 IF @OnDate IS NULL OR @Payment NOT IN ('CASH','NON_CASH') OR ISNULL(ISJSON(@Items,ARRAY),0)<>1
 OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@BrandID AND IsActive=1))
  THROW 51281,'Invalid discount calculation input.',1;

 CREATE TABLE #Lines(LineID int PRIMARY KEY,ProductID int,UnitID int,Quantity int,UnitPrice bigint,BaseQuantity decimal(38,0),
 Gross bigint,LineDiscount bigint NOT NULL DEFAULT 0,Applied bit NOT NULL DEFAULT 0);
 INSERT #Lines(LineID,ProductID,UnitID,Quantity,UnitPrice)
 SELECT CONVERT(int,j.[key])+1,x.ProductID,x.UnitID,x.Quantity,x.UnitPrice FROM OPENJSON(@Items) j
 CROSS APPLY OPENJSON(j.value) WITH(ProductID int '$.productId',UnitID int '$.unitId',Quantity int '$.quantity',UnitPrice bigint '$.unitPrice') x;
 IF (SELECT COUNT(*) FROM #Lines) NOT BETWEEN 1 AND 500
 OR (SELECT COUNT(*) FROM #Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
 OR EXISTS(SELECT 1 FROM #Lines WHERE ISNULL(Quantity,0)<1 OR ISNULL(UnitPrice,-1)<0)
  THROW 51281,'Invalid discount lines.',1;
 ;WITH Products AS (SELECT DISTINCT ProductID FROM #Lines),
 Conversion AS (
  SELECT p.ProductID,0 Position,u.PackagingTypeID,CONVERT(decimal(38,0),1) Factor
  FROM Products x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID AND p.IsActive=1
  CROSS JOIN dbo.PackagingTypes u WHERE u.IsBase=1 AND u.IsActive=1
  UNION ALL
  SELECT c.ProductID,l.Position,l.PackagingTypeID,CONVERT(decimal(38,0),c.Factor*l.Factor)
  FROM Conversion c JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=c.ProductID AND l.Position=c.Position+1
 )
 UPDATE l SET BaseQuantity=l.Quantity*c.Factor,Gross=TRY_CONVERT(bigint,CONVERT(decimal(38,0),l.Quantity)*l.UnitPrice)
 FROM #Lines l JOIN Conversion c ON c.ProductID=l.ProductID AND c.PackagingTypeID=l.UnitID
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=c.PackagingTypeID AND u.IsActive=1;
 IF EXISTS(SELECT 1 FROM #Lines WHERE BaseQuantity IS NULL OR Gross IS NULL)
  THROW 51281,'Invalid packaging or amount.',1;
 DECLARE @Gross bigint=TRY_CONVERT(bigint,(SELECT SUM(CONVERT(decimal(38,0),Gross)) FROM #Lines));
 IF @Gross IS NULL THROW 51281,'Order amount is too large.',1;

 ;WITH Ancestors AS (
  SELECT DISTINCT p.ProductID,c.ProductCategoryID,c.ParentCategoryID
  FROM #Lines i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
  UNION ALL
  SELECT a.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 )
 SELECT DISTINCT ProductID,ProductCategoryID INTO #Categories FROM Ancestors OPTION(MAXRECURSION 32767);
 SELECT r.*,v.Kind,v.Method,v.Basis INTO #Rules FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND (d.Status='APPROVED' OR (d.Status='DRAFT' AND d.DocumentID=@PreviewDocumentID)) AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
 AND (r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment) AND (r.BrandID IS NULL OR r.BrandID=@BrandID)
 AND (@BrandID IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
 OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@BrandID))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1))
 AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1
  JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
  JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1));

 CREATE TABLE #Awards(RuleID int PRIMARY KEY,DocumentID int,ModelVersionID int,TierID int,Kind varchar(7),AppliesTo varchar(5),
 CalculationBase bigint,DiscountRial bigint);
 CREATE TABLE #Audit(RuleID int,LineID int,BaseQuantity decimal(38,0),LineBasis bigint,AllocatedRial bigint NULL,PRIMARY KEY(RuleID,LineID));
 DECLARE @PreviewTrace TABLE(RuleID int PRIMARY KEY,MatchedQuantity decimal(38,0) NULL,MatchedAmount bigint NULL,RequiredQuantity bigint NULL,RequiredAmount bigint NULL,TierID int NULL,Threshold bigint NULL,DefinedValue decimal(19,4) NULL,Outcome varchar(30));
 DECLARE @Candidates TABLE(LineID int PRIMARY KEY,Qty decimal(38,0),Amount bigint);
 DECLARE @Rule int,@Document int,@Version int,@Tier int,@Brand int,@MinQty bigint,@MinAmount bigint,@At varchar(5),
 @Kind varchar(7),@Method varchar(10),@Basis varchar(8),@Net bigint,@Cap bigint,@MatchedAmount bigint,@Amount bigint,
 @Qty decimal(38,0),@Measure decimal(38,0),@Threshold bigint,@Value decimal(19,4),@Raw decimal(38,4),@Multiple decimal(38,0);
 DECLARE @ExcludedByPriority bit;
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT RuleID,DocumentID,ModelVersionID,AppliesTo,BrandID,MinQuantity,MinAmount,Kind,Method,Basis FROM #Rules
 ORDER BY CASE WHEN AppliesTo='LINE' THEN 0 ELSE 1 END,Priority,RuleID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@At,@Brand,@MinQty,@MinAmount,@Kind,@Method,@Basis;
 WHILE @@FETCH_STATUS=0
 BEGIN
  DELETE FROM @Candidates;
  INSERT @Candidates SELECT l.LineID,l.BaseQuantity,l.Gross-l.LineDiscount FROM #Lines l
  WHERE (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=@Rule)
   OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers x JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID
    WHERE x.RuleID=@Rule AND x.SupplierPartyID=p.SupplierPartyID))
  AND (l.Applied=0 OR @At='ORDER' OR @PreviewDocumentID=@Document)
  AND (@At='ORDER' OR l.Gross>0)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=@Rule) OR EXISTS(
   SELECT 1 FROM dbo.CommerceDiscountRuleProducts x WHERE x.RuleID=@Rule AND x.ProductID=l.ProductID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=@Rule)
   OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=@Rule AND c.ProductID=l.ProductID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=@Rule)
   OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands x JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID
    JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 WHERE x.RuleID=@Rule AND x.BrandID=b.BrandID))
  AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
   WHERE p.ProductID=l.ProductID AND b.BrandID=@Brand AND b.IsActive=1));
  SET @ExcludedByPriority=0;
  IF @PreviewDocumentID=@Document AND @At='LINE'
  BEGIN
   IF EXISTS(SELECT 1 FROM @Candidates c JOIN #Lines l ON l.LineID=c.LineID WHERE l.Applied=1)
    SET @ExcludedByPriority=1;
   DELETE c FROM @Candidates c JOIN #Lines l ON l.LineID=c.LineID WHERE l.Applied=1;
  END;
  SELECT @Qty=SUM(Qty),@MatchedAmount=SUM(Amount) FROM @Candidates;
  SET @Net=@Gross-(SELECT SUM(LineDiscount) FROM #Lines);
  SET @Cap=CASE WHEN @At='LINE' OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=@Rule)
   THEN @MatchedAmount ELSE @Net END;
  SET @Measure=CASE WHEN @Basis='QUANTITY' THEN @Qty ELSE @MatchedAmount END;
  SET @Tier=NULL;
  SET @Threshold=NULL;
  SET @Value=NULL;
  SET @Amount=0;
  IF @Qty IS NOT NULL AND @Cap>0 AND (@MinQty IS NULL OR @Qty>=@MinQty) AND (@MinAmount IS NULL OR @MatchedAmount>=@MinAmount)
   SELECT TOP(1) @Tier=TierID,@Threshold=Threshold,@Value=DiscountValue
   FROM dbo.CommerceDiscountModelTiers WHERE ModelVersionID=@Version AND Threshold<=@Measure ORDER BY Threshold DESC;
  IF @Tier IS NOT NULL
  BEGIN
   SET @Multiple=CASE WHEN @Method='PER_UNIT' THEN @Qty WHEN @Method='MULTIPLE'
    THEN CONVERT(decimal(38,0),(@Measure-@Measure%NULLIF(@Threshold,0))/NULLIF(@Threshold,0)) ELSE 1 END;
   -- Cap before multiplying very large quantities. Percentage values are bounded at model creation.
   SET @Raw=CASE WHEN @Kind='PERCENT' THEN ROUND(CONVERT(decimal(19,0),@Cap)*@Value/100,0)
                 WHEN @Value=0 THEN 0
                 WHEN @Multiple>@Cap THEN @Cap
                 ELSE CONVERT(decimal(19,0),@Multiple)*@Value END;
   SET @Amount=CASE WHEN @Raw>=@Cap THEN @Cap ELSE CONVERT(bigint,ROUND(@Raw,0)) END;
  END;
  IF @PreviewDocumentID=@Document
   INSERT @PreviewTrace VALUES(@Rule,@Qty,@MatchedAmount,@MinQty,@MinAmount,@Tier,@Threshold,@Value,
    CASE WHEN @Qty IS NULL THEN CASE WHEN @ExcludedByPriority=1 THEN 'PRIORITY' ELSE 'NO_MATCH' END
     WHEN @MinQty IS NOT NULL AND @Qty<@MinQty THEN 'MIN_QUANTITY'
     WHEN @MinAmount IS NOT NULL AND @MatchedAmount<@MinAmount THEN 'MIN_AMOUNT'
     WHEN @Cap IS NULL OR @Cap<=0 THEN 'ZERO_BASE'
     WHEN @Tier IS NULL THEN 'BELOW_TIER' WHEN @Amount<=0 THEN 'ZERO_DISCOUNT' ELSE 'APPLIED' END);
  IF @Tier IS NOT NULL
  BEGIN
   IF @Amount>0
   BEGIN
    INSERT #Awards VALUES(@Rule,@Document,@Version,@Tier,@Kind,@At,@Cap,@Amount);
    IF @At='ORDER'
    BEGIN
     INSERT #Audit SELECT @Rule,LineID,Qty,Amount,NULL FROM @Candidates;
     BREAK;
    END;

    -- Largest remainder allocation. Integer arithmetic keeps the total exact.
    ;WITH Remainders AS(
     SELECT LineID,Qty,Amount,CONVERT(decimal(38,0),@Amount)*Amount AS Weighted
     FROM @Candidates
    ), Shares AS (
     SELECT LineID,Qty,Amount,CONVERT(bigint,(Weighted-Weighted%@Cap)/@Cap) AS FloorShare,Weighted%@Cap AS Remainder
     FROM Remainders
    ), Ranked AS(
     SELECT *,ROW_NUMBER() OVER(ORDER BY Remainder DESC,LineID) AS RemainderRank,SUM(FloorShare) OVER() AS Allocated
     FROM Shares
    )
    INSERT #Audit SELECT @Rule,LineID,Qty,Amount,FloorShare+CASE WHEN RemainderRank<=@Amount-Allocated THEN 1 ELSE 0 END FROM Ranked;
    UPDATE l SET Applied=1,LineDiscount=a.AllocatedRial FROM #Lines l
    JOIN #Audit a ON a.LineID=l.LineID AND a.RuleID=@Rule;
   END;
  END;
  FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@At,@Brand,@MinQty,@MinAmount,@Kind,@Method,@Basis;
 END;
 CLOSE rules_cursor;
 DEALLOCATE rules_cursor;
 SELECT a.* FROM #Awards a JOIN #Rules r ON r.RuleID=a.RuleID
 ORDER BY CASE WHEN a.AppliesTo='LINE' THEN 0 ELSE 1 END,r.Priority,r.RuleID;
 SELECT * FROM #Audit ORDER BY RuleID,LineID;
 SELECT LineID,ProductID,UnitID,Quantity,UnitPrice,BaseQuantity,Gross,LineDiscount,Gross-LineDiscount NetRial FROM #Lines ORDER BY LineID;
 DECLARE @LineDiscount bigint=(SELECT SUM(LineDiscount) FROM #Lines),
 @OrderDiscount bigint=ISNULL((SELECT DiscountRial FROM #Awards WHERE AppliesTo='ORDER'),0);
 SELECT @Gross GrossRial,@LineDiscount LineDiscountRial,@OrderDiscount OrderDiscountRial,
 @Gross-@LineDiscount-@OrderDiscount PayableRial;
 IF @PreviewDocumentID IS NOT NULL
 BEGIN
  SELECT r.RuleID,r.DocumentID,r.Priority,m.Title ModelTitle,v.VersionNumber,
   CONVERT(bit,CASE WHEN eligible.RuleID IS NULL THEN 0 ELSE 1 END) HeaderEligible,
    CONVERT(bit,r.IsActive) ActiveOK,
 CONVERT(bit,CASE WHEN d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate) THEN 1 ELSE 0 END) DateOK,
 CONVERT(bit,CASE WHEN r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment THEN 1 ELSE 0 END) PaymentOK,
 CONVERT(bit,CASE WHEN (r.BrandID IS NULL OR r.BrandID=@BrandID) AND (@BrandID IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@BrandID)) THEN 1 ELSE 0 END) BrandScopeOK,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID AND t.IsActive=1 JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1) THEN 1 ELSE 0 END) CustomerTypeOK,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID AND a.IsActive=1 JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 JOIN dbo.CrmPartyClassifications c ON c.ActivityID=x.ActivityID WHERE x.RuleID=r.RuleID AND c.PartyID=@PartyID AND c.IsActive=1) THEN 1 ELSE 0 END) CustomerActivityOK,
   (SELECT p.ProductID,p.Name ProductName,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers x WHERE x.RuleID=r.RuleID AND x.SupplierPartyID=p.SupplierPartyID) THEN 1 ELSE 0 END) SupplierOK,
 CONVERT(bit,CASE WHEN (r.BrandID IS NULL OR r.BrandID=b.BrandID) AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands x WHERE x.RuleID=r.RuleID AND x.BrandID=b.BrandID)) THEN 1 ELSE 0 END) BrandOK,
 CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID AND c.ProductID=p.ProductID)) THEN 1 ELSE 0 END) CategoryOK,
 CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts x WHERE x.RuleID=r.RuleID AND x.ProductID=p.ProductID)) THEN 1 ELSE 0 END) ProductOK
 FROM (SELECT DISTINCT ProductID FROM #Lines) i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 ORDER BY p.ProductID FOR JSON PATH) ProductConditions,
   CONVERT(varchar(40),r.MinQuantity) RequiredQuantity,CONVERT(varchar(40),r.MinAmount) RequiredAmount,
   (SELECT CONVERT(varchar(40),MatchedQuantity) MatchedQuantity,CONVERT(varchar(40),MatchedAmount) MatchedAmount,CONVERT(varchar(40),RequiredQuantity) RequiredQuantity,CONVERT(varchar(40),RequiredAmount) RequiredAmount,TierID,CONVERT(varchar(40),Threshold) Threshold,CONVERT(varchar(40),DefinedValue) DefinedValue,Outcome FROM @PreviewTrace t WHERE t.RuleID=r.RuleID FOR JSON PATH) Evaluations
  FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
  JOIN dbo.CommerceDiscountModels m ON m.ModelID=v.ModelID
  LEFT JOIN #Rules eligible ON eligible.RuleID=r.RuleID
  WHERE r.DocumentID=@PreviewDocumentID ORDER BY r.Priority,r.RuleID;
 END;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_PrepareCommerceOrderSimulation
 @Actor int,@PartyID int,@BrandID int=NULL,@Items nvarchar(max),@PreviewDocumentID int=NULL,@PreviewKind varchar(8)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
 IF @PreviewDocumentID IS NOT NULL AND (
  @PreviewKind IS NULL OR @PreviewKind NOT IN ('gift','discount')
  OR (@PreviewKind='gift' AND NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftDocuments WHERE DocumentID=@PreviewDocumentID AND Status IN ('DRAFT','APPROVED')))
  OR (@PreviewKind='discount' AND NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountDocuments WHERE DocumentID=@PreviewDocumentID AND Status IN ('DRAFT','APPROVED'))))
  THROW 51291,'The requested rule preview document is unavailable.',1;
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

 IF @PreviewDocumentID IS NOT NULL
 BEGIN
  -- A preview evaluates the same brand partitions as the actual checkout.
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p
   JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
   JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
   JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID AND s.IsActive=1 AND s.CooperationEndedAt IS NULL WHERE p.ProductID=l.ProductID))
   THROW 51291,'A product, brand or supplier is unavailable for preview.',1;
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@PartyID,l.ProductID)))
   THROW 51335,'Customer purchase restrictions prohibit a product in the order.',1;
  IF EXISTS(SELECT 1 FROM @Lines l JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID GROUP BY b.BrandID HAVING COUNT(DISTINCT p.SupplierPartyID)>1)
   THROW 51291,'A brand has multiple suppliers in the cart.',1;
  SELECT l.*,b.BrandID,b.Name BrandName FROM @Lines l JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID
   JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID ORDER BY l.LineID;
 END
 ELSE SELECT * FROM @Lines ORDER BY LineID;
 SELECT p.ProductID,
 (SELECT l.Position position,CONVERT(varchar(20),SUM(CONVERT(bigint,l.Quantity))) quantity
  FROM @Lines l WHERE l.ProductID=p.ProductID GROUP BY l.Position ORDER BY l.Position FOR JSON PATH) Packages
 FROM (SELECT DISTINCT ProductID FROM @Lines) p ORDER BY p.ProductID;
END;
GO
