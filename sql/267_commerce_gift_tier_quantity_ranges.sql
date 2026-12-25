-- Requires the gift models and current gift resolver and offers from patches 187 and 265.
IF COL_LENGTH(N'dbo.CommerceGiftModelTiers',N'MaxQuantity') IS NULL
 ALTER TABLE dbo.CommerceGiftModelTiers ADD MaxQuantity int NULL;
GO
IF OBJECT_ID(N'dbo.CK_CommerceGiftModelTiers_QuantityRange',N'C') IS NULL
 ALTER TABLE dbo.CommerceGiftModelTiers WITH CHECK ADD CONSTRAINT CK_CommerceGiftModelTiers_QuantityRange
 CHECK (MaxQuantity IS NULL OR MaxQuantity>=MinQuantity);
GO
ALTER PROCEDURE dbo.sp_SaveCommerceGiftModelVersion
 @Actor int,@ModelID int=NULL,@Title nvarchar(200)=NULL,@Method varchar(10),@Tiers nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 IF @Method IS NULL OR @Method NOT IN ('TIERED','MULTIPLE') OR ISNULL(ISJSON(@Tiers,ARRAY),0)<>1
  THROW 51271,'Invalid gift model.',1;
 DECLARE @Steps TABLE(MinQuantity int,MaxQuantity int,GiftQuantity int);
 INSERT @Steps
 SELECT TRY_CONVERT(int,MinQuantity),
        CASE WHEN @Method='MULTIPLE' AND MaxQuantity IS NOT NULL THEN 0 ELSE TRY_CONVERT(int,MaxQuantity) END,
        TRY_CONVERT(int,GiftQuantity)
 FROM OPENJSON(@Tiers) WITH(MinQuantity nvarchar(max) '$.min',MaxQuantity nvarchar(max) '$.max',GiftQuantity nvarchar(max) '$.gift');
 IF NOT EXISTS(SELECT 1 FROM @Steps) OR (SELECT COUNT(*) FROM @Steps)>100
 OR (@Method='MULTIPLE' AND (SELECT COUNT(*) FROM @Steps)<>1)
 OR EXISTS(SELECT 1 FROM @Steps WHERE ISNULL(MinQuantity,0)<1 OR ISNULL(GiftQuantity,0)<1
           OR (@Method='TIERED' AND (MaxQuantity IS NULL OR MaxQuantity<MinQuantity))
           OR (@Method='MULTIPLE' AND MaxQuantity IS NOT NULL))
 OR EXISTS(SELECT 1 FROM @Steps GROUP BY MinQuantity HAVING COUNT(*)>1)
  THROW 51271,'Invalid gift tiers.',1;
 IF @Method='TIERED' AND EXISTS(
  SELECT 1 FROM (
   SELECT MaxQuantity,LEAD(MinQuantity) OVER(ORDER BY MinQuantity) NextMinimum FROM @Steps
  ) bounds WHERE MaxQuantity>=NextMinimum
 ) THROW 51271,'Gift tier quantity ranges overlap.',1;
 BEGIN TRAN;
 IF @ModelID IS NULL
 BEGIN
  IF NULLIF(TRIM(@Title),N'') IS NULL THROW 51271,'Gift model title required.',1;
  INSERT dbo.CommerceGiftModels(Title,CreatedBy) VALUES(TRIM(@Title),@Actor);
  SET @ModelID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftModels WITH(UPDLOCK,HOLDLOCK) WHERE ModelID=@ModelID AND IsActive=1)
  THROW 51271,'Gift model unavailable.',1;
 DECLARE @Version int=(SELECT ISNULL(MAX(VersionNumber),0)+1 FROM dbo.CommerceGiftModelVersions WHERE ModelID=@ModelID);
 INSERT dbo.CommerceGiftModelVersions(ModelID,VersionNumber,Method,CreatedBy) VALUES(@ModelID,@Version,@Method,@Actor);
 DECLARE @VersionID int=CONVERT(int,SCOPE_IDENTITY());
 INSERT dbo.CommerceGiftModelTiers(ModelVersionID,MinQuantity,GiftQuantity,MaxQuantity)
 SELECT @VersionID,MinQuantity,GiftQuantity,MaxQuantity FROM @Steps;
 COMMIT;
 SELECT @VersionID ModelVersionID;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceGiftModels @Actor int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT m.ModelID,m.Title,m.IsActive,v.ModelVersionID,v.VersionNumber,v.Method,
 (SELECT t.MinQuantity,t.GiftQuantity,t.MaxQuantity FROM dbo.CommerceGiftModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.MinQuantity FOR JSON PATH) Tiers
 FROM dbo.CommerceGiftModels m JOIN dbo.CommerceGiftModelVersions v ON v.ModelID=m.ModelID
 ORDER BY m.Title,v.VersionNumber DESC;
END;
GO
ALTER PROCEDURE dbo.sp_ResolveCommerceGifts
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
 DECLARE @Province int;
 IF EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces)
  SELECT @Province=ProvinceID FROM dbo.fn_CrmPartyPrimaryProvince(@PartyID);
 SELECT r.* INTO #Rules FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
 WHERE r.IsActive=1 AND (d.Status='APPROVED' OR (d.Status='DRAFT' AND d.DocumentID=@PreviewDocumentID)) AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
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
 DECLARE @PreviewTrace TABLE(RuleID int,GiftProductID int NULL,MatchedQuantity decimal(38,0) NULL,RequiredQuantity decimal(38,0) NULL,TierID int NULL,Threshold decimal(38,0) NULL,MaxThreshold decimal(38,0) NULL,Outcome varchar(30),Products nvarchar(max));
 CREATE TABLE #Participation(RuleID int,ProductID int,PurchaseQuantity decimal(38,0),PRIMARY KEY(RuleID,ProductID));
 DECLARE @Rule int,@Document int,@Version int,@PurchaseUnit int,@GiftProduct int,@GiftUnit int,@Scope varchar(6),@Brand int,@SameProduct int,@Priority int,@PreviousPriority int;
 DECLARE @Total decimal(38,0),@BuyFactor decimal(38,0),@GiftFactor decimal(38,0),@Gift decimal(38,0),
 @Threshold decimal(38,0),@MaxThreshold decimal(38,0),@Tier int,@Method varchar(10);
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
  SET @MaxThreshold=NULL;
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
   -- The conversion factor and both products use decimal(38,0), including for large bounds.
   SELECT TOP(1) @Tier=t.TierID,@Threshold=t.MinQuantity*@BuyFactor,
    @MaxThreshold=t.MaxQuantity*@BuyFactor,@Gift=t.GiftQuantity,@Method=v.Method
   FROM dbo.CommerceGiftModelTiers t JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=t.ModelVersionID
   WHERE t.ModelVersionID=@Version AND t.MinQuantity*@BuyFactor<=@Total
    AND (t.MaxQuantity IS NULL OR t.MaxQuantity*@BuyFactor>=@Total)
   ORDER BY t.MinQuantity DESC;
   IF @PreviewDocumentID=@Document
    INSERT @PreviewTrace SELECT @Rule,@GiftProduct,@Total,
     (SELECT MIN(MinQuantity)*@BuyFactor FROM dbo.CommerceGiftModelTiers WHERE ModelVersionID=@Version),@Tier,@Threshold,@MaxThreshold,
     CASE WHEN @Total IS NULL THEN CASE WHEN EXISTS(SELECT 1 FROM #Matches WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct)) THEN 'PRIORITY' ELSE 'NO_MATCH' END
      WHEN @Tier IS NULL AND EXISTS (SELECT 1 FROM dbo.CommerceGiftModelTiers WHERE ModelVersionID=@Version AND MaxQuantity IS NOT NULL)
       THEN 'OUTSIDE_TIER_RANGES'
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
   INSERT @PreviewTrace VALUES(@Rule,@GiftProduct,NULL,NULL,NULL,NULL,NULL,CASE WHEN NOT EXISTS(SELECT 1 FROM #Matches WHERE RuleID=@Rule) THEN 'NO_MATCH' ELSE 'PACKAGING_UNAVAILABLE' END,N'[]');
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
    CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province)) THEN 1 ELSE 0 END) ProvinceOK,
    CONVERT(bit,CASE WHEN @Province IS NULL AND EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END) ProvinceMissing,
   (SELECT p.ProductID,p.Name ProductName,
 CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers x WHERE x.RuleID=r.RuleID AND x.SupplierPartyID=p.SupplierPartyID) THEN 1 ELSE 0 END) SupplierOK,
 CONVERT(bit,CASE WHEN (r.BrandID IS NULL OR r.BrandID=b.BrandID) AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands x WHERE x.RuleID=r.RuleID AND x.BrandID=b.BrandID)) THEN 1 ELSE 0 END) BrandOK,
 CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories x JOIN #Categories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID AND c.ProductID=p.ProductID)) AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM #Categories c WHERE c.ProductID=p.ProductID AND c.ProductCategoryID=r.ProductCategoryID)) THEN 1 ELSE 0 END) CategoryOK,
 CONVERT(bit,CASE WHEN (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x WHERE x.RuleID=r.RuleID AND x.ProductID=p.ProductID)) THEN 1 ELSE 0 END) ProductOK
 FROM (SELECT DISTINCT ProductID FROM #Input) i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 ORDER BY p.ProductID FOR JSON PATH) ProductConditions,
   (SELECT GiftProductID,CONVERT(varchar(40),MatchedQuantity) MatchedQuantity,CONVERT(varchar(40),RequiredQuantity) RequiredQuantity,TierID,CONVERT(varchar(40),Threshold) Threshold,CONVERT(varchar(40),MaxThreshold) MaxThreshold,Outcome,JSON_QUERY(Products) Products FROM @PreviewTrace t WHERE t.RuleID=r.RuleID FOR JSON PATH) Evaluations
  FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
  JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID
  LEFT JOIN #Rules eligible ON eligible.RuleID=r.RuleID
  WHERE r.DocumentID=@PreviewDocumentID ORDER BY r.Priority,r.RuleID;
 END;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceShopProductOffers @ProductID int=NULL,@BadgeProductIDs nvarchar(max)=NULL,@Actor int=NULL,
 @CheckoutChannel varchar(8)='SHOP',@CustomerPartyID int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @OfferParty int,@Province int;
 IF @Actor IS NULL AND (ISNULL(@CheckoutChannel,'')<>'SHOP' OR @CustomerPartyID IS NOT NULL OR @BadgeProductIDs IS NOT NULL)
  THROW 51330,'Customer scope required.',1;
 IF @CheckoutChannel='SHOP' AND @Actor IS NOT NULL
  SELECT @OfferParty=PartyID FROM dbo.fn_VisitorCustomerScope(@Actor);
 ELSE IF @CheckoutChannel IN ('MARKETER','PURCHASE')
  SET @OfferParty=@CustomerPartyID;
 IF @Actor IS NOT NULL AND (@CheckoutChannel IS NULL OR @CheckoutChannel NOT IN ('SHOP','MARKETER','PURCHASE')
     OR (@CheckoutChannel IN ('SHOP','PURCHASE') AND @OfferParty IS NULL))
  THROW 51330,'Customer scope required.',1;
 IF @ProductID IS NOT NULL AND @Actor IS NOT NULL AND NOT EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
  WHERE p.ProductID=@ProductID AND p.IsActive=1 AND (
   (@CheckoutChannel='SHOP' AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@OfferParty,p.ProductID)))
   OR (@CheckoutChannel='MARKETER' AND @OfferParty IS NULL AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesProducts(@Actor) s WHERE s.ProductID=p.ProductID))
   OR (@CheckoutChannel IN ('MARKETER','PURCHASE') AND @OfferParty IS NOT NULL
       AND EXISTS(SELECT 1 FROM dbo.fn_VisitorOperatorProducts(@Actor,@CheckoutChannel,b.BrandID,@OfferParty) s WHERE s.ProductID=p.ProductID))
  ))
  THROW 51335,'Customer purchase restrictions prohibit this product.',1;

 IF @BadgeProductIDs IS NOT NULL
 BEGIN
  DECLARE @BadgeToday date=CONVERT(date,SYSDATETIME());
  IF @ProductID IS NOT NULL OR ISNULL(ISJSON(@BadgeProductIDs,ARRAY),0)<>1
    OR (SELECT COUNT(*) FROM OPENJSON(@BadgeProductIDs)) NOT BETWEEN 1 AND 100
    OR EXISTS(SELECT 1 FROM OPENJSON(@BadgeProductIDs) WHERE type<>2 OR TRY_CONVERT(int,value) IS NULL OR TRY_CONVERT(int,value)<1)
    OR (SELECT COUNT(*) FROM OPENJSON(@BadgeProductIDs))<>(SELECT COUNT(DISTINCT TRY_CONVERT(int,value)) FROM OPENJSON(@BadgeProductIDs))
    THROW 51293,'Invalid badge product selection.',1;
   IF @Actor IS NULL THROW 51330,'Customer scope required.',1;
  DECLARE @BadgeProducts TABLE(ProductID int PRIMARY KEY,BrandID int,CategoryID int,SupplierPartyID int);
  INSERT @BadgeProducts SELECT p.ProductID,b.BrandID,p.ProductCategoryID,p.SupplierPartyID
  FROM OPENJSON(@BadgeProductIDs) ids JOIN dbo.CommerceProducts p ON p.ProductID=TRY_CONVERT(int,ids.value) AND p.IsActive=1
  LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
   WHERE (@CheckoutChannel='SHOP' AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@OfferParty,p.ProductID)))
    OR (@CheckoutChannel='MARKETER' AND @OfferParty IS NULL AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesProducts(@Actor) s WHERE s.ProductID=p.ProductID))
    OR (@CheckoutChannel IN ('MARKETER','PURCHASE') AND @OfferParty IS NOT NULL
        AND EXISTS(SELECT 1 FROM dbo.fn_VisitorOperatorProducts(@Actor,@CheckoutChannel,b.BrandID,@OfferParty) s WHERE s.ProductID=p.ProductID));
  IF (SELECT COUNT(*) FROM @BadgeProducts)<>(SELECT COUNT(*) FROM OPENJSON(@BadgeProductIDs))
    THROW 51335,'Customer purchase restrictions prohibit a product in the selection.',1;
   IF @OfferParty IS NOT NULL AND (EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces))
    SELECT @Province=ProvinceID FROM dbo.fn_CrmPartyPrimaryProvince(@OfferParty);
  DECLARE @BadgeAncestors TABLE(ProductID int,CategoryID int,PRIMARY KEY(ProductID,CategoryID));
  ;WITH BadgeCategories AS (
    SELECT p.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM @BadgeProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.CategoryID AND c.IsActive=1
    UNION ALL SELECT a.ProductID,c.ProductCategoryID,c.ParentCategoryID FROM BadgeCategories a JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
  )
  INSERT @BadgeAncestors SELECT DISTINCT ProductID,ProductCategoryID FROM BadgeCategories OPTION(MAXRECURSION 32767);

  -- Only rule existence is needed here. The detail mode below retains its complete result sets and tiers.
  DECLARE @BadgeGiftRules TABLE(RuleID int PRIMARY KEY,BrandID int,Scope varchar(6),CategoryID int,GiftProductID int);
  INSERT @BadgeGiftRules SELECT r.RuleID,r.BrandID,r.Scope,r.ProductCategoryID,r.GiftProductID
  FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
  JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID AND pu.IsActive=1
  JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID AND gu.IsActive=1
  WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@BadgeToday AND (d.EndsOn IS NULL OR d.EndsOn>=@BadgeToday)
   AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
    AND (r.BrandID IS NULL OR EXISTS(SELECT 1 FROM @BadgeProducts p WHERE p.BrandID=r.BrandID));
  DECLARE @BadgeDiscountRules TABLE(RuleID int PRIMARY KEY,BrandID int);
  INSERT @BadgeDiscountRules SELECT r.RuleID,r.BrandID FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
  JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
  WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@BadgeToday AND (d.EndsOn IS NULL OR d.EndsOn>=@BadgeToday)
   AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
    AND (r.BrandID IS NULL OR EXISTS(SELECT 1 FROM @BadgeProducts p WHERE p.BrandID=r.BrandID));
  SELECT p.ProductID,CONVERT(bit,CASE WHEN EXISTS(
    SELECT 1 FROM @BadgeGiftRules r JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,p.ProductID) AND g.IsActive=1
    WHERE (r.BrandID IS NULL OR r.BrandID=p.BrandID)
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID AND SupplierPartyID=p.SupplierPartyID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN @BadgeAncestors a ON a.CategoryID=c.ProductCategoryID AND a.ProductID=p.ProductID WHERE c.RuleID=r.RuleID))
      AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
      AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM @BadgeAncestors a WHERE a.ProductID=p.ProductID AND a.CategoryID=r.CategoryID))
  ) THEN 1 ELSE 0 END) HasGift,CONVERT(bit,CASE WHEN EXISTS(
    SELECT 1 FROM @BadgeDiscountRules r WHERE (r.BrandID IS NULL OR r.BrandID=p.BrandID)
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=r.RuleID AND SupplierPartyID=p.SupplierPartyID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN @BadgeAncestors a ON a.CategoryID=c.ProductCategoryID AND a.ProductID=p.ProductID WHERE c.RuleID=r.RuleID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
        OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
  ) THEN 1 ELSE 0 END) HasDiscount FROM @BadgeProducts p ORDER BY p.ProductID;
  RETURN;
 END;

 IF @OfferParty IS NOT NULL AND (EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces))
  SELECT @Province=ProvinceID FROM dbo.fn_CrmPartyPrimaryProvince(@OfferParty);
 DECLARE @Today date=CONVERT(date,SYSDATETIME()), @Brand int, @Category int, @SupplierPartyID int;
 SELECT @Brand=b.BrandID,@Category=p.ProductCategoryID,@SupplierPartyID=p.SupplierPartyID
 FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.ProductID=@ProductID AND p.IsActive=1;

 SELECT p.ProductID,CONVERT(varchar(19),price.Amount) BaseSaleAmount
 FROM dbo.CommerceProducts p
 OUTER APPLY (
  SELECT TOP(1) i.Amount
  FROM dbo.CommercePricingDocumentItems i
  JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
  WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
   AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
  ORDER BY d.DocumentID DESC
 ) price
 WHERE p.ProductID=@ProductID AND p.IsActive=1;
 IF @@ROWCOUNT=0 RETURN;

 DECLARE @Ancestors TABLE (ID int PRIMARY KEY);
 ;WITH Categories AS (
  SELECT ProductCategoryID,ParentCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category AND IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Categories child ON child.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 INSERT @Ancestors SELECT DISTINCT ProductCategoryID FROM Categories OPTION(MAXRECURSION 32767);

 SELECT r.RuleID,r.Scope,r.PaymentMethod,v.Method,pu.Name PurchaseUnit,gu.Name GiftUnit,g.Name GiftProduct,
  CAST(CASE WHEN EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END AS bit) RestrictedCustomer,
  (SELECT t.MinQuantity,t.GiftQuantity,t.MaxQuantity FROM dbo.CommerceGiftModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.MinQuantity FOR JSON PATH) Tiers
 FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID AND pu.IsActive=1
 JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID AND gu.IsActive=1
 JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,@ProductID) AND g.IsActive=1
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
   AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
  AND (r.BrandID IS NULL OR r.BrandID=@Brand)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID AND SupplierPartyID=@SupplierPartyID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN @Ancestors a ON a.ID=c.ProductCategoryID WHERE c.RuleID=r.RuleID))
  AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=@ProductID))
  AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM @Ancestors WHERE ID=r.ProductCategoryID))
 ORDER BY r.Priority,r.RuleID;

 SELECT r.RuleID,r.AppliesTo,r.PaymentMethod,v.Method,v.Kind,v.Basis,
  CONVERT(varchar(19),r.MinQuantity) MinQuantity,CONVERT(varchar(19),r.MinAmount) MinAmount,
  CAST(CASE WHEN EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END AS bit) RestrictedCustomer,
  (SELECT CONVERT(varchar(19),t.Threshold) Threshold,CONVERT(varchar(24),t.DiscountValue) DiscountValue
   FROM dbo.CommerceDiscountModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.Threshold FOR JSON PATH) Tiers
 FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
   AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
  AND (r.BrandID IS NULL OR r.BrandID=@Brand)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=r.RuleID AND SupplierPartyID=@SupplierPartyID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN @Ancestors a ON a.ID=c.ProductCategoryID WHERE c.RuleID=r.RuleID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=@ProductID))
 ORDER BY r.Priority,r.RuleID;
END;
GO
