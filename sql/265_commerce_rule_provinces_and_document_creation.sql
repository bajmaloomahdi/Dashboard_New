-- Patch 265: optional rule provinces and document creation timestamp filters.
GO
IF OBJECT_ID(N'dbo.CommerceDiscountRuleProvinces',N'U') IS NULL
BEGIN
 CREATE TABLE dbo.CommerceDiscountRuleProvinces(
  RuleID int NOT NULL,
  ProvinceID int NOT NULL,
  CONSTRAINT PK_CommerceDiscountRuleProvinces PRIMARY KEY(RuleID,ProvinceID),
  CONSTRAINT FK_CommerceDiscountRuleProvinces_Rule FOREIGN KEY(RuleID) REFERENCES dbo.CommerceDiscountRules(RuleID) ON DELETE CASCADE,
  CONSTRAINT FK_CommerceDiscountRuleProvinces_Province FOREIGN KEY(ProvinceID) REFERENCES dbo.CrmProvinces(ProvinceID)
 );
 CREATE INDEX IX_CommerceDiscountRuleProvinces_Province ON dbo.CommerceDiscountRuleProvinces(ProvinceID,RuleID);
END;
GO
IF OBJECT_ID(N'dbo.CommerceGiftRuleProvinces',N'U') IS NULL
BEGIN
 CREATE TABLE dbo.CommerceGiftRuleProvinces(
  RuleID int NOT NULL,
  ProvinceID int NOT NULL,
  CONSTRAINT PK_CommerceGiftRuleProvinces PRIMARY KEY(RuleID,ProvinceID),
  CONSTRAINT FK_CommerceGiftRuleProvinces_Rule FOREIGN KEY(RuleID) REFERENCES dbo.CommerceGiftRules(RuleID) ON DELETE CASCADE,
  CONSTRAINT FK_CommerceGiftRuleProvinces_Province FOREIGN KEY(ProvinceID) REFERENCES dbo.CrmProvinces(ProvinceID)
 );
 CREATE INDEX IX_CommerceGiftRuleProvinces_Province ON dbo.CommerceGiftRuleProvinces(ProvinceID,RuleID);
END;
GO
CREATE OR ALTER FUNCTION dbo.fn_CrmPartyPrimaryProvince(@PartyID int)
RETURNS TABLE
AS RETURN
(
 SELECT TOP (1) a.ProvinceID
 FROM dbo.CrmAddresses a WITH (HOLDLOCK)
 WHERE a.PartyID=@PartyID AND a.IsActive=1
 ORDER BY a.AddressID
);
GO
ALTER PROCEDURE dbo.sp_SaveCommerceDiscountRule
 @Actor int,@DocumentID int,@RuleID int=NULL,@Version int,@AppliesTo varchar(5),@Brand int=NULL,
 @Payment varchar(8)=NULL,@MinQuantity bigint=NULL,@MinAmount bigint=NULL,@Priority int,@Active bit,
 @Products nvarchar(max),@Types nvarchar(max),@Activities nvarchar(max),@BrandList nvarchar(max)=NULL,@CategoryList nvarchar(max)=NULL,@SupplierList nvarchar(max)=NULL,@ProvinceList nvarchar(max)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_EDIT';
 IF ISNULL(ISJSON(@Products,ARRAY),0)<>1 OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
  THROW 51281,'Invalid gift rule selections.',1;
 IF (@BrandList IS NOT NULL AND ISNULL(ISJSON(@BrandList,ARRAY),0)<>1)
 OR (@CategoryList IS NOT NULL AND ISNULL(ISJSON(@CategoryList,ARRAY),0)<>1)
 THROW 51281,'Invalid brand or category selections.',1;
 DECLARE @Brands TABLE(ID int PRIMARY KEY);
 DECLARE @Categories TABLE(ID int PRIMARY KEY);
 INSERT @Brands SELECT DISTINCT b.BrandID FROM OPENJSON(@BrandList) j JOIN dbo.CrmBrands b ON b.BrandID=TRY_CONVERT(int,j.value) AND b.IsActive=1 WHERE j.type=2;
 INSERT @Categories SELECT DISTINCT c.ProductCategoryID FROM OPENJSON(@CategoryList) j JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=TRY_CONVERT(int,j.value) AND c.IsActive=1 WHERE j.type=2;
 IF (SELECT COUNT(*) FROM @Brands)<>(SELECT COUNT(*) FROM OPENJSON(@BrandList))
 OR (SELECT COUNT(*) FROM @Categories)<>(SELECT COUNT(*) FROM OPENJSON(@CategoryList))
 OR (SELECT COUNT(*) FROM @Brands)>100 OR (SELECT COUNT(*) FROM @Categories)>100
 THROW 51281,'Invalid brand or category selections.',1;
 IF @BrandList IS NOT NULL SET @Brand=NULL;
 DECLARE @Descendants TABLE(ID int PRIMARY KEY);
 ;WITH Branch AS (SELECT ID FROM @Categories UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Branch b ON b.ID=c.ParentCategoryID WHERE c.IsActive=1)
 INSERT @Descendants SELECT DISTINCT ID FROM Branch OPTION(MAXRECURSION 32767);
 DECLARE @Members TABLE(ID int PRIMARY KEY);
 INSERT @Members SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@Products) WHERE type=2 AND TRY_CONVERT(int,value)>0;
 IF @AppliesTo IS NULL OR @AppliesTo NOT IN ('LINE','ORDER') OR ISNULL(@Priority,0)<1
 OR @Payment NOT IN ('CASH','NON_CASH') OR @MinQuantity<=0 OR @MinAmount<=0
 OR (SELECT COUNT(*) FROM @Members)<>(SELECT COUNT(*) FROM OPENJSON(@Products))
 OR (SELECT COUNT(*) FROM @Members)>500 OR (@AppliesTo='LINE' AND NOT EXISTS(SELECT 1 FROM @Members) AND NOT EXISTS(SELECT 1 FROM @Categories))
 OR (@Brand IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@Brand AND IsActive=1))
 OR EXISTS(SELECT 1 FROM @Members x WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p
     LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
     WHERE p.ProductID=x.ID AND p.IsActive=1 AND (@Brand IS NULL OR b.BrandID=@Brand)
     AND (NOT EXISTS(SELECT 1 FROM @Brands) OR b.BrandID IN (SELECT ID FROM @Brands))
     AND (NOT EXISTS(SELECT 1 FROM @Categories) OR p.ProductCategoryID IN (SELECT ID FROM @Descendants))))
 OR EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE j.type<>2 OR NOT EXISTS(
     SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
 OR EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE j.type<>2 OR NOT EXISTS(
     SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
     WHERE a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1))
  THROW 51281,'Invalid gift rule.',1;
 BEGIN TRAN;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
  THROW 51282,'Gift document is not editable.',1;
 DECLARE @Suppliers TABLE(ID int PRIMARY KEY);
 IF @SupplierList IS NOT NULL
 BEGIN
  IF ISNULL(ISJSON(@SupplierList,ARRAY),0)<>1 THROW 51281,'Invalid supplier selections.',1;
  INSERT @Suppliers SELECT DISTINCT s.PartyID FROM OPENJSON(@SupplierList) j
   JOIN dbo.CrmParties s ON s.PartyID=TRY_CONVERT(int,j.value)
   WHERE j.type=2 AND s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1);
  IF (SELECT COUNT(*) FROM @Suppliers)<>(SELECT COUNT(*) FROM OPENJSON(@SupplierList))
    OR (SELECT COUNT(*) FROM @Suppliers)>100 THROW 51281,'Invalid supplier selections.',1;
 END
 ELSE IF @RuleID IS NOT NULL
  INSERT @Suppliers SELECT x.SupplierPartyID FROM dbo.CommerceDiscountRuleSuppliers x
   JOIN dbo.CommerceDiscountRules r ON r.RuleID=x.RuleID WHERE r.RuleID=@RuleID AND r.DocumentID=@DocumentID;
 IF EXISTS(SELECT 1 FROM @Suppliers) AND EXISTS(
  SELECT 1 FROM @Members x JOIN dbo.CommerceProducts p ON p.ProductID=x.ID
  WHERE NOT EXISTS(SELECT 1 FROM @Suppliers a WHERE a.ID=p.SupplierPartyID))
  THROW 51281,'Selected product is outside the supplier condition.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountModelVersions v JOIN dbo.CommerceDiscountModels m WITH(HOLDLOCK) ON m.ModelID=v.ModelID
 WHERE v.ModelVersionID=@Version AND (m.IsActive=1 OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRules WHERE RuleID=@RuleID AND DocumentID=@DocumentID AND ModelVersionID=@Version)))
  THROW 51281,'Gift model unavailable.',1;
 IF @RuleID IS NULL
 BEGIN
  INSERT dbo.CommerceDiscountRules(DocumentID,ModelVersionID,AppliesTo,BrandID,PaymentMethod,MinQuantity,MinAmount,Priority,IsActive)
  VALUES(@DocumentID,@Version,@AppliesTo,@Brand,@Payment,@MinQuantity,@MinAmount,@Priority,@Active);
  SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE
 BEGIN
  UPDATE dbo.CommerceDiscountRules SET ModelVersionID=@Version,AppliesTo=@AppliesTo,BrandID=@Brand,PaymentMethod=@Payment,
  MinQuantity=@MinQuantity,MinAmount=@MinAmount,Priority=@Priority,IsActive=@Active WHERE RuleID=@RuleID AND DocumentID=@DocumentID;
  IF @@ROWCOUNT=0 THROW 51281,'Gift rule unavailable.',1;
  DELETE dbo.CommerceDiscountRuleProducts WHERE RuleID=@RuleID;
  DELETE dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=@RuleID;
  DELETE dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=@RuleID;
 END;
 INSERT dbo.CommerceDiscountRuleProducts SELECT @RuleID,ID FROM @Members;
 INSERT dbo.CommerceDiscountRuleCustomerTypes SELECT DISTINCT @RuleID,CONVERT(int,value) FROM OPENJSON(@Types);
 INSERT dbo.CommerceDiscountRuleCustomerActivities SELECT DISTINCT @RuleID,CONVERT(int,value) FROM OPENJSON(@Activities);
 IF @BrandList IS NOT NULL
 BEGIN
  DELETE dbo.CommerceDiscountRuleBrands WHERE RuleID=@RuleID;
  INSERT dbo.CommerceDiscountRuleBrands SELECT @RuleID,ID FROM @Brands;
 END;
 IF @CategoryList IS NOT NULL
 BEGIN
  DELETE dbo.CommerceDiscountRuleCategories WHERE RuleID=@RuleID;
  INSERT dbo.CommerceDiscountRuleCategories SELECT @RuleID,ID FROM @Categories;
 END;
 IF @SupplierList IS NOT NULL
 BEGIN
  DELETE dbo.CommerceDiscountRuleSuppliers WHERE RuleID=@RuleID;
  INSERT dbo.CommerceDiscountRuleSuppliers(RuleID,SupplierPartyID) SELECT @RuleID,ID FROM @Suppliers;
 END;
 IF @ProvinceList IS NOT NULL
 BEGIN
  IF ISNULL(ISJSON(@ProvinceList,ARRAY),0)<>1 THROW 51281,'Invalid province selections.',1;
  DECLARE @Provinces TABLE(ProvinceID int PRIMARY KEY);
  INSERT @Provinces SELECT DISTINCT p.ProvinceID FROM OPENJSON(@ProvinceList) j
  JOIN dbo.CrmProvinces p WITH(HOLDLOCK) ON p.ProvinceID=TRY_CONVERT(int,j.value)
  WHERE j.type=2;
  IF (SELECT COUNT(*) FROM @Provinces)<>(SELECT COUNT(*) FROM OPENJSON(@ProvinceList))
   OR (SELECT COUNT(*) FROM @Provinces)>100 THROW 51281,'Invalid province selections.',1;
  DELETE dbo.CommerceDiscountRuleProvinces WHERE RuleID=@RuleID;
  INSERT dbo.CommerceDiscountRuleProvinces(RuleID,ProvinceID) SELECT @RuleID,ProvinceID FROM @Provinces;
 END;
 UPDATE dbo.CommerceDiscountDocuments SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 COMMIT;
END;
GO
ALTER PROCEDURE dbo.sp_SaveCommerceGiftRule
 @Actor int,@DocumentID int,@RuleID int=NULL,@Version int,@Scope varchar(6),@Brand int=NULL,@PurchaseUnit int,
 @GiftProduct int,@GiftUnit int,@Priority int,@Active bit,@Products nvarchar(max),@Types nvarchar(max),@Activities nvarchar(max),@Category int=NULL,@Payment varchar(8)=NULL,@BrandList nvarchar(max)=NULL,@CategoryList nvarchar(max)=NULL,@SupplierList nvarchar(max)=NULL,@ProvinceList nvarchar(max)=NULL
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
 IF @Payment IS NOT NULL AND @Payment NOT IN ('CASH','NON_CASH')
  THROW 51271,'Invalid payment method.',1;
 IF (@BrandList IS NOT NULL AND ISNULL(ISJSON(@BrandList,ARRAY),0)<>1)
 OR (@CategoryList IS NOT NULL AND ISNULL(ISJSON(@CategoryList,ARRAY),0)<>1)
 THROW 51271,'Invalid brand or category selections.',1;
 DECLARE @Brands TABLE(ID int PRIMARY KEY);
 DECLARE @Categories TABLE(ID int PRIMARY KEY);
 INSERT @Brands SELECT DISTINCT b.BrandID FROM OPENJSON(@BrandList) j JOIN dbo.CrmBrands b ON b.BrandID=TRY_CONVERT(int,j.value) AND b.IsActive=1 WHERE j.type=2;
 INSERT @Categories SELECT DISTINCT c.ProductCategoryID FROM OPENJSON(@CategoryList) j JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=TRY_CONVERT(int,j.value) AND c.IsActive=1 WHERE j.type=2;
 IF (SELECT COUNT(*) FROM @Brands)<>(SELECT COUNT(*) FROM OPENJSON(@BrandList))
 OR (SELECT COUNT(*) FROM @Categories)<>(SELECT COUNT(*) FROM OPENJSON(@CategoryList))
 OR (SELECT COUNT(*) FROM @Brands)>100 OR (SELECT COUNT(*) FROM @Categories)>100
 THROW 51271,'Invalid brand or category selections.',1;
 IF @BrandList IS NOT NULL SET @Brand=NULL;
 IF @CategoryList IS NOT NULL SET @Category=CASE WHEN @Scope='GROUP' THEN (SELECT MIN(ID) FROM @Categories) END;
 DECLARE @Descendants TABLE(ID int PRIMARY KEY);
 ;WITH Branch AS (SELECT ID FROM @Categories UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Branch b ON b.ID=c.ParentCategoryID WHERE c.IsActive=1)
 INSERT @Descendants SELECT DISTINCT ID FROM Branch OPTION(MAXRECURSION 32767);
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
     AND (NOT EXISTS(SELECT 1 FROM @Brands) OR b.BrandID IN (SELECT ID FROM @Brands))
     AND (NOT EXISTS(SELECT 1 FROM @Categories) OR p.ProductCategoryID IN (SELECT ID FROM @Descendants))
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
 DECLARE @Suppliers TABLE(ID int PRIMARY KEY);
 IF @SupplierList IS NOT NULL
 BEGIN
  IF ISNULL(ISJSON(@SupplierList,ARRAY),0)<>1 THROW 51271,'Invalid supplier selections.',1;
  INSERT @Suppliers SELECT DISTINCT s.PartyID FROM OPENJSON(@SupplierList) j
   JOIN dbo.CrmParties s ON s.PartyID=TRY_CONVERT(int,j.value)
   WHERE j.type=2 AND s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1);
  IF (SELECT COUNT(*) FROM @Suppliers)<>(SELECT COUNT(*) FROM OPENJSON(@SupplierList))
    OR (SELECT COUNT(*) FROM @Suppliers)>100 THROW 51271,'Invalid supplier selections.',1;
 END
 ELSE IF @RuleID IS NOT NULL
  INSERT @Suppliers SELECT x.SupplierPartyID FROM dbo.CommerceGiftRuleSuppliers x
   JOIN dbo.CommerceGiftRules r ON r.RuleID=x.RuleID WHERE r.RuleID=@RuleID AND r.DocumentID=@DocumentID;
 IF EXISTS(SELECT 1 FROM @Suppliers) AND EXISTS(
  SELECT 1 FROM @Members x JOIN dbo.CommerceProducts p ON p.ProductID=x.ID
  WHERE NOT EXISTS(SELECT 1 FROM @Suppliers a WHERE a.ID=p.SupplierPartyID))
  THROW 51271,'Selected product is outside the supplier condition.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftModelVersions v JOIN dbo.CommerceGiftModels m WITH(HOLDLOCK) ON m.ModelID=v.ModelID
 WHERE v.ModelVersionID=@Version AND (m.IsActive=1 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRules WHERE RuleID=@RuleID AND DocumentID=@DocumentID AND ModelVersionID=@Version)))
  THROW 51271,'Gift model unavailable.',1;
 IF @RuleID IS NULL
 BEGIN
  INSERT dbo.CommerceGiftRules(DocumentID,ModelVersionID,Scope,BrandID,PurchaseUnitID,GiftProductID,GiftUnitID,Priority,IsActive,ProductCategoryID,PaymentMethod)
  VALUES(@DocumentID,@Version,@Scope,@Brand,@PurchaseUnit,@GiftProduct,@GiftUnit,@Priority,@Active,@Category,@Payment);
  SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE
 BEGIN
  UPDATE dbo.CommerceGiftRules SET ModelVersionID=@Version,Scope=@Scope,BrandID=@Brand,PurchaseUnitID=@PurchaseUnit,
  GiftProductID=@GiftProduct,GiftUnitID=@GiftUnit,Priority=@Priority,IsActive=@Active,ProductCategoryID=@Category,PaymentMethod=@Payment WHERE RuleID=@RuleID AND DocumentID=@DocumentID;
  IF @@ROWCOUNT=0 THROW 51271,'Gift rule unavailable.',1;
  DELETE dbo.CommerceGiftRuleProducts WHERE RuleID=@RuleID;
  DELETE dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=@RuleID;
  DELETE dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=@RuleID;
 END;
 INSERT dbo.CommerceGiftRuleProducts SELECT @RuleID,ID FROM @Members;
 INSERT dbo.CommerceGiftRuleCustomerTypes SELECT DISTINCT @RuleID,CONVERT(int,value) FROM OPENJSON(@Types);
 INSERT dbo.CommerceGiftRuleCustomerActivities SELECT DISTINCT @RuleID,CONVERT(int,value) FROM OPENJSON(@Activities);
 IF @BrandList IS NOT NULL
 BEGIN
  DELETE dbo.CommerceGiftRuleBrands WHERE RuleID=@RuleID;
  INSERT dbo.CommerceGiftRuleBrands SELECT @RuleID,ID FROM @Brands;
 END;
 IF @CategoryList IS NOT NULL
 BEGIN
  DELETE dbo.CommerceGiftRuleCategories WHERE RuleID=@RuleID;
  INSERT dbo.CommerceGiftRuleCategories SELECT @RuleID,ID FROM @Categories;
 END;
 IF @SupplierList IS NOT NULL
 BEGIN
  DELETE dbo.CommerceGiftRuleSuppliers WHERE RuleID=@RuleID;
  INSERT dbo.CommerceGiftRuleSuppliers(RuleID,SupplierPartyID) SELECT @RuleID,ID FROM @Suppliers;
 END;
 IF @ProvinceList IS NOT NULL
 BEGIN
  IF ISNULL(ISJSON(@ProvinceList,ARRAY),0)<>1 THROW 51271,'Invalid province selections.',1;
  DECLARE @Provinces TABLE(ProvinceID int PRIMARY KEY);
  INSERT @Provinces SELECT DISTINCT p.ProvinceID FROM OPENJSON(@ProvinceList) j
  JOIN dbo.CrmProvinces p WITH(HOLDLOCK) ON p.ProvinceID=TRY_CONVERT(int,j.value)
  WHERE j.type=2;
  IF (SELECT COUNT(*) FROM @Provinces)<>(SELECT COUNT(*) FROM OPENJSON(@ProvinceList))
   OR (SELECT COUNT(*) FROM @Provinces)>100 THROW 51271,'Invalid province selections.',1;
  DELETE dbo.CommerceGiftRuleProvinces WHERE RuleID=@RuleID;
  INSERT dbo.CommerceGiftRuleProvinces(RuleID,ProvinceID) SELECT @RuleID,ProvinceID FROM @Provinces;
 END;
 UPDATE dbo.CommerceGiftDocuments SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 COMMIT;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT * FROM dbo.CommerceDiscountDocuments WHERE DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,
 (SELECT x.SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name FROM dbo.CommerceDiscountRuleSuppliers x JOIN dbo.CrmParties s ON s.PartyID=x.SupplierPartyID WHERE x.RuleID=r.RuleID ORDER BY x.SupplierPartyID FOR JSON PATH) RuleSuppliers,
  (SELECT x.ProvinceID,p.DisplayName FROM dbo.CommerceDiscountRuleProvinces x
   JOIN dbo.CrmProvinces p ON p.ProvinceID=x.ProvinceID WHERE x.RuleID=r.RuleID
   ORDER BY p.SortOrder,x.ProvinceID FOR JSON PATH) RuleProvinces,
 (SELECT x.BrandID,b.Name FROM dbo.CommerceDiscountRuleBrands x JOIN dbo.CrmBrands b ON b.BrandID=x.BrandID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleBrands,
 (SELECT x.ProductCategoryID,c.DisplayName FROM dbo.CommerceDiscountRuleCategories x JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleCategories,
 (SELECT x.ProductID,p.Name FROM dbo.CommerceDiscountRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID WHERE x.RuleID=r.RuleID FOR JSON PATH) Products,
 (SELECT PartyTypeID FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID FOR JSON PATH) Types,
 (SELECT ActivityID FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID FOR JSON PATH) Activities
 FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceDiscountModels m ON m.ModelID=v.ModelID
 WHERE r.DocumentID=@DocumentID ORDER BY r.Priority,r.RuleID;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceGiftDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT * FROM dbo.CommerceGiftDocuments WHERE DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,COALESCE(p.Name,N'همان کالای خرید') GiftProductName,c.DisplayName CategoryName,pu.Name PurchaseUnit,gu.Name GiftUnit,
 (SELECT x.SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name FROM dbo.CommerceGiftRuleSuppliers x JOIN dbo.CrmParties s ON s.PartyID=x.SupplierPartyID WHERE x.RuleID=r.RuleID ORDER BY x.SupplierPartyID FOR JSON PATH) RuleSuppliers,
  (SELECT x.ProvinceID,p.DisplayName FROM dbo.CommerceGiftRuleProvinces x
   JOIN dbo.CrmProvinces p ON p.ProvinceID=x.ProvinceID WHERE x.RuleID=r.RuleID
   ORDER BY p.SortOrder,x.ProvinceID FOR JSON PATH) RuleProvinces,
 (SELECT x.BrandID,b.Name FROM dbo.CommerceGiftRuleBrands x JOIN dbo.CrmBrands b ON b.BrandID=x.BrandID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleBrands,
 (SELECT x.ProductCategoryID,c.DisplayName FROM dbo.CommerceGiftRuleCategories x JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=x.ProductCategoryID WHERE x.RuleID=r.RuleID FOR JSON PATH) RuleCategories,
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
ALTER PROCEDURE dbo.sp_ResolveCommerceDiscounts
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
 DECLARE @Province int;
 IF EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces)
  SELECT @Province=ProvinceID FROM dbo.fn_CrmPartyPrimaryProvince(@PartyID);
 SELECT r.*,v.Kind,v.Method,v.Basis INTO #Rules FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND (d.Status='APPROVED' OR (d.Status='DRAFT' AND d.DocumentID=@PreviewDocumentID)) AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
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
    CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province)) THEN 1 ELSE 0 END) ProvinceOK,
    CONVERT(bit,CASE WHEN @Province IS NULL AND EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END) ProvinceMissing,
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
-- Requires patches 200, 239, 246 and 247. Preview is read-only and unavailable to checkout channels.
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
    CONVERT(bit,CASE WHEN (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province)) THEN 1 ELSE 0 END) ProvinceOK,
    CONVERT(bit,CASE WHEN @Province IS NULL AND EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END) ProvinceMissing,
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
  (SELECT t.MinQuantity,t.GiftQuantity FROM dbo.CommerceGiftModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.MinQuantity FOR JSON PATH) Tiers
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
ALTER PROCEDURE dbo.sp_GetVisitorOperatorCatalog
    @Actor int,@Channel varchar(8),@Brand int,@Party int,@Search nvarchar(150)=NULL,
    @Category int=NULL,@Page int=1,@Size int=24,@Offer varchar(8)=NULL,
    @Brands nvarchar(max)=NULL,@Categories nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Page IS NULL OR @Page<1 OR @Size IS NULL OR @Size NOT BETWEEN 1 AND 24
        OR (@Offer IS NOT NULL AND @Offer NOT IN ('GIFT','DISCOUNT'))
        THROW 51293,'Invalid catalog filters.',1;
    DECLARE @CustomerFirst bit=IIF(@Channel='MARKETER' AND @Brand IS NULL,1,0);
    DECLARE @Browse bit=IIF(@Channel='MARKETER' AND @Party IS NULL,1,0);
    IF @Browse=1
    BEGIN
        IF @Offer IS NOT NULL THROW 51293,'Select a customer before requesting offers.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE @Brand IS NULL OR BrandID=@Brand)
            THROW 51330,'The selected brand is outside the operator scope.',1;
    END
    ELSE IF NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,@Party) WHERE @Channel='MARKETER')
        AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor)
            WHERE @Channel='PURCHASE' AND BrandID=@Brand AND BuyerPartyID=@Party)
        THROW 51330,'The selected brand or customer is outside the operator scope.',1;

    IF (@Brands IS NOT NULL AND ISNULL(ISJSON(@Brands,ARRAY),0)<>1)
        OR (@Categories IS NOT NULL AND ISNULL(ISJSON(@Categories,ARRAY),0)<>1)
        OR (SELECT COUNT(*) FROM OPENJSON(@Brands))>100 OR (SELECT COUNT(*) FROM OPENJSON(@Categories))>100
        OR EXISTS(SELECT 1 FROM OPENJSON(@Brands) WHERE ISNULL(TRY_CONVERT(int,value),0)<1)
        OR EXISTS(SELECT 1 FROM OPENJSON(@Categories) WHERE ISNULL(TRY_CONVERT(int,value),0)<1)
        THROW 51293,'Invalid catalog filters.',1;

    DECLARE @EligibleBrands table(BrandID int PRIMARY KEY, Name nvarchar(200));
    IF @Browse=1
        INSERT @EligibleBrands
        SELECT DISTINCT BrandID,BrandName FROM dbo.fn_CrmCommercialSalesBrands(@Actor);
    ELSE IF @Channel='MARKETER'
        INSERT @EligibleBrands
        SELECT DISTINCT eligible.BrandID,b.Name
        FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,NULL,@Party) eligible
        JOIN dbo.CrmBrands b ON b.BrandID=eligible.BrandID;
    ELSE
        INSERT @EligibleBrands
        SELECT DISTINCT BrandID,BrandName FROM dbo.fn_VisitorPurchaseBrands(@Actor) WHERE BuyerPartyID=@Party AND BrandID=@Brand;

    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.Barcode,p.ProductCategoryID,eligible.BrandID
    INTO #VisitorProducts
    FROM @EligibleBrands eligible
    CROSS APPLY (
        SELECT p.ProductID FROM dbo.fn_CrmCommercialSalesProducts(@Actor) p
        WHERE @Browse=1 AND p.BrandID=eligible.BrandID
        UNION ALL
        SELECT p.ProductID FROM dbo.fn_VisitorOperatorProducts(@Actor,@Channel,eligible.BrandID,@Party) p
        WHERE @Browse=0
    ) authorized
    JOIN dbo.CommerceProducts p ON p.ProductID=authorized.ProductID
    WHERE EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u
        ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1);

    IF EXISTS(SELECT 1 FROM OPENJSON(@Brands) requested
          WHERE NOT EXISTS(SELECT 1 FROM #VisitorProducts WHERE BrandID=TRY_CONVERT(int,requested.value)))
        THROW 51335,'A brand is outside the selected customer product scope.',1;

    ;WITH Ancestors AS (
        SELECT DISTINCT c.ProductCategoryID AS Leaf,c.ProductCategoryID AS Ancestor,c.ParentCategoryID
        FROM #VisitorProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
        UNION ALL
        SELECT t.Leaf,c.ProductCategoryID,c.ParentCategoryID
        FROM Ancestors t JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.ParentCategoryID AND c.IsActive=1
    )
    SELECT Leaf,Ancestor INTO #VisitorCategories FROM Ancestors OPTION(MAXRECURSION 32767);

    -- Display and product-category filters use the hierarchy independently of rule evaluation.
    ;WITH CatalogTree AS (
        SELECT DISTINCT c.ProductCategoryID AS AssignedCategoryID,c.ProductCategoryID AS AncestorID,c.ParentCategoryID
        FROM #VisitorProducts p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
        UNION ALL
        SELECT t.AssignedCategoryID,c.ProductCategoryID,c.ParentCategoryID
        FROM CatalogTree t JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.ParentCategoryID
    )
    SELECT AssignedCategoryID,AncestorID INTO #VisitorCatalogTree
    FROM CatalogTree OPTION(MAXRECURSION 32767);

    SELECT DISTINCT t.AncestorID AS ProductCategoryID,p.BrandID INTO #VisitorCategoryBrands
    FROM (SELECT DISTINCT ProductCategoryID,BrandID FROM #VisitorProducts) p
    JOIN #VisitorCatalogTree t ON t.AssignedCategoryID=p.ProductCategoryID
    JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.AncestorID
    WHERE c.IsActive=1 AND c.ShowInShopAndVisitor=1;

     DECLARE @Province int;
     IF @Offer IS NOT NULL
         SELECT @Province=ProvinceID FROM dbo.fn_CrmPartyPrimaryProvince(@Party);
    DECLARE @Today date=CONVERT(date,SYSDATETIME());
    DECLARE @CanShowPrice bit=IIF(@Browse=0 OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'COMMERCE_PRICING_VIEW')),1,0);
    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.BrandID INTO #VisitorMatches
    FROM #VisitorProducts p
    WHERE (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ShortName)>0
        OR CHARINDEX(@Search,p.ProductCode)>0 OR (@CustomerFirst=0 AND CHARINDEX(@Search,p.Barcode)>0))
    AND ((@Brands IS NULL AND (@Brand IS NULL OR p.BrandID=@Brand)) OR (@Brands IS NOT NULL AND (
        NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
        OR p.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))))
    AND ((@Categories IS NULL AND (@Category IS NULL OR EXISTS(
             SELECT 1 FROM #VisitorCatalogTree t
             JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.AncestorID AND c.IsActive=1
             WHERE t.AssignedCategoryID=p.ProductCategoryID AND t.AncestorID=@Category)))
         OR (@Categories IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories)) OR EXISTS(
             SELECT 1 FROM #VisitorCatalogTree t
             JOIN OPENJSON(@Categories) selected ON t.AncestorID=TRY_CONVERT(int,selected.value)
             JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=t.AncestorID AND c.IsActive=1
             WHERE t.AssignedCategoryID=p.ProductCategoryID))))
    AND (@Offer IS NULL
        OR (@Offer='GIFT' AND EXISTS(
            SELECT 1 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
            JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,p.ProductID) AND g.IsActive=1
            WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
             AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
             AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers WHERE RuleID=r.RuleID)
                 OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleSuppliers sp JOIN dbo.CommerceProducts item ON item.SupplierPartyID=sp.SupplierPartyID WHERE sp.RuleID=r.RuleID AND item.ProductID=p.ProductID))
            AND (r.BrandID IS NULL OR r.BrandID=p.BrandID)
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN #VisitorCategories a
                    ON a.Ancestor=c.ProductCategoryID AND a.Leaf=p.ProductCategoryID WHERE c.RuleID=r.RuleID))
            AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
            AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM #VisitorCategories WHERE Leaf=p.ProductCategoryID AND Ancestor=r.ProductCategoryID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes t JOIN dbo.CrmPartyClassifications c
                    ON c.PartyTypeID=t.PartyTypeID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities t JOIN dbo.CrmPartyClassifications c
                    ON c.ActivityID=t.ActivityID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
        ))
        OR (@Offer='DISCOUNT' AND EXISTS(
            SELECT 1 FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
            WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
             AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID) OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProvinces WHERE RuleID=r.RuleID AND ProvinceID=@Province))
             AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers WHERE RuleID=r.RuleID)
                 OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleSuppliers sp JOIN dbo.CommerceProducts item ON item.SupplierPartyID=sp.SupplierPartyID WHERE sp.RuleID=r.RuleID AND item.ProductID=p.ProductID))
            AND (r.BrandID IS NULL OR r.BrandID=p.BrandID)
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=p.BrandID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN #VisitorCategories a
                    ON a.Ancestor=c.ProductCategoryID AND a.Leaf=p.ProductCategoryID WHERE c.RuleID=r.RuleID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=p.ProductID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes t JOIN dbo.CrmPartyClassifications c
                    ON c.PartyTypeID=t.PartyTypeID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
            AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID)
                OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities t JOIN dbo.CrmPartyClassifications c
                    ON c.ActivityID=t.ActivityID AND c.PartyID=@Party AND c.IsActive=1 WHERE t.RuleID=r.RuleID))
        )));

    SELECT COUNT(*) Total FROM #VisitorMatches;
    SELECT * INTO #VisitorPage FROM #VisitorMatches ORDER BY Name,ProductID
        OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;

    SELECT p.*,f.FileID ImageID,CONVERT(varchar(19),price.Amount) BaseSaleAmount
    FROM #VisitorPage p
    OUTER APPLY(SELECT TOP(1) FileID FROM dbo.CommerceProductFiles f WHERE f.ProductID=p.ProductID AND f.IsImage=1
        ORDER BY f.IsPrimary DESC,f.SortOrder,f.FileID) f
    OUTER APPLY(SELECT TOP(1) i.Amount FROM dbo.CommercePricingDocumentItems i
        JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
        WHERE @CanShowPrice=1 AND i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
            AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
        ORDER BY d.DocumentID DESC) price
    ORDER BY p.Name,p.ProductID;

    SELECT l.ProductID,l.PackagingTypeID,u.Name
    FROM #VisitorPage p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
    JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;

    -- Keep option ancestry stable when the user changes brand filters in the Visitor drawer.
    SELECT c.ProductCategoryID,c.ParentCategoryID,c.DisplayName,c.SortOrder INTO #VisitorCategoryOptions
    FROM dbo.CrmProductCategories c
    WHERE EXISTS (SELECT 1 FROM #VisitorCategoryBrands f WHERE f.ProductCategoryID=c.ProductCategoryID
        AND (@CustomerFirst=1 OR (@Brands IS NULL AND (@Brand IS NULL OR f.BrandID=@Brand))
             OR (@Brands IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
                 OR f.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands))))));

    ;WITH ParentPath AS (
        SELECT ProductCategoryID,ParentCategoryID,0 AS Distance FROM #VisitorCategoryOptions
        UNION ALL
        SELECT p.ProductCategoryID,c.ParentCategoryID,p.Distance+1
        FROM ParentPath p JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ParentCategoryID
        WHERE c.IsActive=0 OR c.ShowInShopAndVisitor=0
    )
    SELECT c.ProductCategoryID,parent.ParentCategoryID,c.DisplayName,c.SortOrder INTO #VisitorDisplayTree
    FROM #VisitorCategoryOptions c
    OUTER APPLY (SELECT TOP(1) p.ParentCategoryID FROM ParentPath p
                 JOIN #VisitorCategoryOptions v ON v.ProductCategoryID=p.ParentCategoryID
                 WHERE p.ProductCategoryID=c.ProductCategoryID ORDER BY p.Distance) parent
    OPTION(MAXRECURSION 32767);

    SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM #VisitorDisplayTree c
    WHERE @CustomerFirst=0 OR NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands)) OR EXISTS (
        SELECT 1 FROM #VisitorCategoryBrands f WHERE f.ProductCategoryID=c.ProductCategoryID
          AND f.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))
    ORDER BY SortOrder,DisplayName,ProductCategoryID;

    SELECT e.BrandID,e.Name,CONVERT(bit,CASE WHEN ISNULL(b.LogoPath,N'') IN (N'',N'0') THEN 0 ELSE 1 END) HasLogo
    FROM @EligibleBrands e JOIN dbo.CrmBrands b ON b.BrandID=e.BrandID
    WHERE EXISTS(SELECT 1 FROM #VisitorProducts p WHERE p.BrandID=e.BrandID) ORDER BY e.Name,e.BrandID;

    IF @CustomerFirst=1
        SELECT c.ProductCategoryID,f.BrandID,c.DisplayName,c.ParentCategoryID
        FROM #VisitorCategoryBrands f JOIN #VisitorDisplayTree c ON c.ProductCategoryID=f.ProductCategoryID
        ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID,f.BrandID;
END;
GO
ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1,
 @Priorities nvarchar(max)=NULL,@EndDates nvarchar(max)=NULL,@StartDates nvarchar(max)=NULL,
 @CreatedFrom date=NULL,@CreatedThrough date=NULL,@CreatedTime time(0)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT d.DocumentID,d.Description,d.StartsOn,d.EndsOn,d.Status,d.CreatedAt INTO #Filtered
 FROM dbo.CommerceDiscountDocuments d WHERE (@Search IS NULL OR CHARINDEX(@Search,Description)>0)
 AND (@CreatedFrom IS NULL OR d.CreatedAt>=@CreatedFrom)
 AND (@CreatedThrough IS NULL OR CONVERT(date,d.CreatedAt)<=@CreatedThrough)
 AND (@CreatedTime IS NULL OR CONVERT(char(8),d.CreatedAt,108)=CONVERT(char(8),@CreatedTime,108))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR Status IN (SELECT value FROM OPENJSON(@Statuses)))

 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Priorities)) OR EXISTS(
  SELECT 1 FROM dbo.CommerceDiscountRules r JOIN OPENJSON(@Priorities) selected ON r.Priority=TRY_CONVERT(int,selected.value)
  WHERE r.DocumentID=d.DocumentID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@EndDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@EndDates) selected WHERE (selected.value='NONE' AND d.EndsOn IS NULL) OR d.EndsOn=TRY_CONVERT(date,selected.value,23)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@StartDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@StartDates) selected WHERE d.StartsOn=TRY_CONVERT(date,selected.value,23)));

 SELECT f.DocumentID,f.Description,f.StartsOn,f.EndsOn,f.Status,COUNT(*) OVER() Total,
 (SELECT STRING_AGG(CONVERT(varchar(max),x.Priority),',') WITHIN GROUP(ORDER BY x.Priority)
  FROM (SELECT DISTINCT Priority FROM dbo.CommerceDiscountRules r WHERE r.DocumentID=f.DocumentID) x) Priorities,f.CreatedAt
 FROM #Filtered f
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Sort='created' AND @Descending=0 THEN CreatedAt END,
 CASE WHEN @Sort='created' AND @Descending=1 THEN CreatedAt END DESC,
 CASE WHEN @Sort='createdTime' AND @Descending=0 THEN CONVERT(char(8),CreatedAt,108) END,
 CASE WHEN @Sort='createdTime' AND @Descending=1 THEN CONVERT(char(8),CreatedAt,108) END DESC,
 CASE WHEN @Descending=0 THEN DocumentID END,DocumentID DESC OFFSET (@Page-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
 IF @Priorities IS NOT NULL OR @EndDates IS NOT NULL OR @StartDates IS NOT NULL
 BEGIN
  SELECT COUNT(*) Total FROM #Filtered;
  SELECT DISTINCT Priority FROM dbo.CommerceDiscountRules ORDER BY Priority;
  SELECT DISTINCT CONVERT(varchar(10),EndsOn,23) EndDate FROM dbo.CommerceDiscountDocuments ORDER BY EndDate DESC;
  SELECT DISTINCT CONVERT(varchar(10),StartsOn,23) StartDate FROM dbo.CommerceDiscountDocuments ORDER BY StartDate DESC;
 END;

END;
GO
-- Requires patches 187 and 191.
ALTER PROCEDURE dbo.sp_GetCommerceGiftDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1,
 @Priorities nvarchar(max)=NULL,@EndDates nvarchar(max)=NULL,@StartDates nvarchar(max)=NULL,
 @CreatedFrom date=NULL,@CreatedThrough date=NULL,@CreatedTime time(0)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT d.DocumentID,d.Description,d.StartsOn,d.EndsOn,d.Status,d.CreatedAt INTO #Filtered
 FROM dbo.CommerceGiftDocuments d WHERE (@Search IS NULL OR CHARINDEX(@Search,Description)>0)
 AND (@CreatedFrom IS NULL OR d.CreatedAt>=@CreatedFrom)
 AND (@CreatedThrough IS NULL OR CONVERT(date,d.CreatedAt)<=@CreatedThrough)
 AND (@CreatedTime IS NULL OR CONVERT(char(8),d.CreatedAt,108)=CONVERT(char(8),@CreatedTime,108))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR Status IN (SELECT value FROM OPENJSON(@Statuses)))

 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Priorities)) OR EXISTS(
  SELECT 1 FROM dbo.CommerceGiftRules r JOIN OPENJSON(@Priorities) selected ON r.Priority=TRY_CONVERT(int,selected.value)
  WHERE r.DocumentID=d.DocumentID))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@EndDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@EndDates) selected WHERE (selected.value='NONE' AND d.EndsOn IS NULL) OR d.EndsOn=TRY_CONVERT(date,selected.value,23)))
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@StartDates)) OR EXISTS(
  SELECT 1 FROM OPENJSON(@StartDates) selected WHERE d.StartsOn=TRY_CONVERT(date,selected.value,23)));

 SELECT f.DocumentID,f.Description,f.StartsOn,f.EndsOn,f.Status,COUNT(*) OVER() Total,
 (SELECT STRING_AGG(CONVERT(varchar(max),x.Priority),',') WITHIN GROUP(ORDER BY x.Priority)
  FROM (SELECT DISTINCT Priority FROM dbo.CommerceGiftRules r WHERE r.DocumentID=f.DocumentID) x) Priorities,f.CreatedAt
 FROM #Filtered f
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Sort='created' AND @Descending=0 THEN CreatedAt END,
 CASE WHEN @Sort='created' AND @Descending=1 THEN CreatedAt END DESC,
 CASE WHEN @Sort='createdTime' AND @Descending=0 THEN CONVERT(char(8),CreatedAt,108) END,
 CASE WHEN @Sort='createdTime' AND @Descending=1 THEN CONVERT(char(8),CreatedAt,108) END DESC,
 CASE WHEN @Descending=0 THEN DocumentID END,DocumentID DESC OFFSET (@Page-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
 IF @Priorities IS NOT NULL OR @EndDates IS NOT NULL OR @StartDates IS NOT NULL
 BEGIN
  SELECT COUNT(*) Total FROM #Filtered;
  SELECT DISTINCT Priority FROM dbo.CommerceGiftRules ORDER BY Priority;
  SELECT DISTINCT CONVERT(varchar(10),EndsOn,23) EndDate FROM dbo.CommerceGiftDocuments ORDER BY EndDate DESC;
  SELECT DISTINCT CONVERT(varchar(10),StartsOn,23) StartDate FROM dbo.CommerceGiftDocuments ORDER BY StartDate DESC;
 END;

END;
GO
