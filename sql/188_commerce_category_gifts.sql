-- Requires patch 187.
IF COL_LENGTH('dbo.CommerceGiftRules','ProductCategoryID') IS NULL
BEGIN
 DECLARE @OldScope sysname=(SELECT name FROM sys.check_constraints
 WHERE parent_object_id=OBJECT_ID(N'dbo.CommerceGiftRules') AND parent_column_id=COLUMNPROPERTY(parent_object_id,'Scope','ColumnId'));
 IF @OldScope IS NULL THROW 51271,'Gift scope constraint missing.',1;
 DECLARE @Drop nvarchar(max)=N'ALTER TABLE dbo.CommerceGiftRules DROP CONSTRAINT '+QUOTENAME(@OldScope);
 EXEC sys.sp_executesql @Drop;
 ALTER TABLE dbo.CommerceGiftRules ALTER COLUMN GiftProductID int NULL;
 ALTER TABLE dbo.CommerceGiftRules ADD ProductCategoryID int NULL REFERENCES dbo.CrmProductCategories(ProductCategoryID);
END;
GO
IF OBJECT_ID(N'dbo.CK_CommerceGiftRules_CategoryScope',N'C') IS NULL
 ALTER TABLE dbo.CommerceGiftRules ADD CONSTRAINT CK_CommerceGiftRules_CategoryScope CHECK(
 (Scope='GROUP' AND ProductCategoryID IS NOT NULL) OR
 (Scope IN ('SINGLE','BASKET') AND ProductCategoryID IS NULL AND GiftProductID IS NOT NULL));
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT * FROM dbo.CommerceGiftDocuments WHERE DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,COALESCE(p.Name,N'همان کالای خرید') GiftProductName,c.DisplayName CategoryName,pu.Name PurchaseUnit,gu.Name GiftUnit,
 (SELECT x.ProductID,p.Name FROM dbo.CommerceGiftRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID WHERE x.RuleID=r.RuleID FOR JSON PATH) Products,
 (SELECT PartyTypeID FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID FOR JSON PATH) Types,
 (SELECT ActivityID FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID FOR JSON PATH) Activities
 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID LEFT JOIN dbo.CommerceProducts p ON p.ProductID=r.GiftProductID
 LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=r.ProductCategoryID
 JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID
 WHERE r.DocumentID=@DocumentID ORDER BY r.Priority,r.RuleID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceGiftRule
 @Actor int,@DocumentID int,@RuleID int=NULL,@Version int,@Scope varchar(6),@Brand int=NULL,@PurchaseUnit int,
 @GiftProduct int,@GiftUnit int,@Priority int,@Active bit,@Products nvarchar(max),@Types nvarchar(max),@Activities nvarchar(max),@Category int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 IF ISNULL(ISJSON(@Products,ARRAY),0)<>1 OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
  THROW 51271,'Invalid gift rule selections.',1;
 IF @Scope='GROUP'
 BEGIN
  SELECT @PurchaseUnit=PackagingTypeID FROM dbo.PackagingTypes WHERE IsBase=1 AND IsActive=1;
  IF @GiftProduct IS NULL SET @GiftUnit=@PurchaseUnit;
 END;
 IF @PurchaseUnit IS NULL OR @GiftUnit IS NULL THROW 51271,'Invalid gift units.',1;
 DECLARE @Members TABLE(ID int PRIMARY KEY);
 INSERT @Members SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@Products) WHERE type=2 AND TRY_CONVERT(int,value)>0;
 IF @Scope IS NULL OR @Scope NOT IN ('SINGLE','BASKET','GROUP') OR ISNULL(@Priority,0)<1
 OR (SELECT COUNT(*) FROM @Members)<>(SELECT COUNT(*) FROM OPENJSON(@Products))
 OR (@Scope<>'GROUP' AND (@Category IS NOT NULL OR @GiftProduct IS NULL))
 OR (@Scope='GROUP' AND (EXISTS(SELECT 1 FROM @Members) OR NOT EXISTS(
    SELECT 1 FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category AND IsActive=1)))
 OR (@Scope='SINGLE' AND (SELECT COUNT(*) FROM @Members)<>1)
 OR (@Scope='BASKET' AND ((SELECT COUNT(*) FROM @Members) NOT BETWEEN 2 AND 500
      OR NOT EXISTS(SELECT 1 FROM dbo.PackagingTypes WHERE PackagingTypeID=@PurchaseUnit AND IsBase=1 AND IsActive=1)))
 OR (@Brand IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@Brand AND IsActive=1))
 OR EXISTS(SELECT 1 FROM @Members x WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p
     JOIN dbo.PackagingTypes u ON u.PackagingTypeID=@PurchaseUnit AND u.IsActive=1
     LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
     WHERE p.ProductID=x.ID AND p.IsActive=1 AND (@Brand IS NULL OR b.BrandID=@Brand)
     AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=@PurchaseUnit))))
 OR (@GiftProduct IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.PackagingTypes u ON u.PackagingTypeID=@GiftUnit AND u.IsActive=1
     WHERE p.ProductID=@GiftProduct AND p.IsActive=1 AND (u.IsBase=1 OR EXISTS(
     SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=@GiftUnit))))
 OR EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE j.type<>2 OR NOT EXISTS(
     SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
 OR EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE j.type<>2 OR NOT EXISTS(
     SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
     WHERE a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1))
  THROW 51271,'Invalid gift rule.',1;
 BEGIN TRAN;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
  THROW 51272,'Gift document is not editable.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftModelVersions v JOIN dbo.CommerceGiftModels m WITH(HOLDLOCK) ON m.ModelID=v.ModelID
 WHERE v.ModelVersionID=@Version AND (m.IsActive=1 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRules WHERE RuleID=@RuleID AND DocumentID=@DocumentID AND ModelVersionID=@Version)))
  THROW 51271,'Gift model unavailable.',1;
 IF @RuleID IS NULL
 BEGIN
  INSERT dbo.CommerceGiftRules(DocumentID,ModelVersionID,Scope,BrandID,PurchaseUnitID,GiftProductID,GiftUnitID,Priority,IsActive,ProductCategoryID)
  VALUES(@DocumentID,@Version,@Scope,@Brand,@PurchaseUnit,@GiftProduct,@GiftUnit,@Priority,@Active,@Category);
  SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE
 BEGIN
  UPDATE dbo.CommerceGiftRules SET ModelVersionID=@Version,Scope=@Scope,BrandID=@Brand,PurchaseUnitID=@PurchaseUnit,
  GiftProductID=@GiftProduct,GiftUnitID=@GiftUnit,Priority=@Priority,IsActive=@Active,ProductCategoryID=@Category WHERE RuleID=@RuleID AND DocumentID=@DocumentID;
  IF @@ROWCOUNT=0 THROW 51271,'Gift rule unavailable.',1;
  DELETE dbo.CommerceGiftRuleProducts WHERE RuleID=@RuleID;
  DELETE dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=@RuleID;
  DELETE dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=@RuleID;
 END;
 INSERT dbo.CommerceGiftRuleProducts SELECT @RuleID,ID FROM @Members;
 INSERT dbo.CommerceGiftRuleCustomerTypes SELECT DISTINCT @RuleID,CONVERT(int,value) FROM OPENJSON(@Types);
 INSERT dbo.CommerceGiftRuleCustomerActivities SELECT DISTINCT @RuleID,CONVERT(int,value) FROM OPENJSON(@Activities);
 UPDATE dbo.CommerceGiftDocuments SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 COMMIT;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceGiftDocumentStatus @Actor int,@DocumentID int,@Status varchar(10)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 BEGIN TRAN;
 IF @Status='APPROVED'
 BEGIN
  EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_APPROVE';
  IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
   THROW 51272,'Gift document cannot be approved.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRules WHERE DocumentID=@DocumentID AND IsActive=1)
   OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRules r
     JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
     JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID
     JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID
     JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID
     LEFT JOIN dbo.CommerceProducts gp ON gp.ProductID=r.GiftProductID
     WHERE r.DocumentID=@DocumentID AND r.IsActive=1 AND
      (m.IsActive=0 OR pu.IsActive=0 OR gu.IsActive=0 OR gp.IsActive=0
       OR (r.Scope='GROUP' AND NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories c WHERE c.ProductCategoryID=r.ProductCategoryID AND c.IsActive=1))
       OR (gu.IsBase=0 AND NOT EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels WHERE ProductID=r.GiftProductID AND PackagingTypeID=r.GiftUnitID))
       OR (r.BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=r.BrandID AND IsActive=1))
       OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID
         LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
         WHERE x.RuleID=r.RuleID AND (p.IsActive=0 OR (r.BrandID IS NOT NULL AND ISNULL(b.BrandID,0)<>r.BrandID)
           OR (pu.IsBase=0 AND NOT EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels WHERE ProductID=x.ProductID AND PackagingTypeID=r.PurchaseUnitID))))
       OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND t.IsActive=0)
       OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID WHERE x.RuleID=r.RuleID AND (a.IsActive=0 OR t.IsActive=0))))
   THROW 51271,'Document requires valid active gift rules.',1;
  UPDATE dbo.CommerceGiftDocuments SET Status='APPROVED',ApprovedBy=@Actor,ApprovedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 END
 ELSE IF @Status='CANCELLED'
 BEGIN
  EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_CANCEL';
  UPDATE dbo.CommerceGiftDocuments SET Status='CANCELLED',CancelledBy=@Actor,CancelledAt=SYSDATETIME()
  WHERE DocumentID=@DocumentID AND Status IN ('APPROVED','DRAFT');
  IF @@ROWCOUNT=0 THROW 51272,'Gift document cannot be cancelled.',1;
 END
 ELSE THROW 51271,'Invalid gift document status.',1;
 COMMIT;
END;
GO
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
 DECLARE @Rule int,@Document int,@Version int,@PurchaseUnit int,@GiftProduct int,@GiftUnit int,@Scope varchar(6),@Brand int,@SameProduct int;
 DECLARE @Total decimal(38,0),@BuyFactor decimal(38,0),@GiftFactor decimal(38,0),@Gift decimal(38,0),
 @Threshold decimal(38,0),@Tier int,@Method varchar(10);
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT r.RuleID,r.DocumentID,r.ModelVersionID,r.PurchaseUnitID,COALESCE(r.GiftProductID,m.ProductID),r.GiftUnitID,r.Scope,r.BrandID,m.ProductID
 FROM #Rules r LEFT JOIN #Matches m ON m.RuleID=r.RuleID AND r.GiftProductID IS NULL
 ORDER BY r.Priority,r.RuleID,m.ProductID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand,@SameProduct;
 WHILE @@FETCH_STATUS=0
 BEGIN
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
    DELETE r FROM #Remaining r JOIN #Participation p ON p.RuleID=@Rule AND p.ProductID=r.ProductID AND (@SameProduct IS NULL OR p.ProductID=@SameProduct);
   END
   ELSE DELETE FROM #Participation WHERE RuleID=@Rule AND (@SameProduct IS NULL OR ProductID=@SameProduct);
  END;
  FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand,@SameProduct;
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
