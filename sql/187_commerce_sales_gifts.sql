
-- Commerce products and CRM master data are prerequisites (patch 177).
IF OBJECT_ID(N'dbo.CommerceGiftModels',N'U') IS NULL
BEGIN
 CREATE TABLE dbo.CommerceGiftModels(
  ModelID int IDENTITY PRIMARY KEY, Title nvarchar(200) NOT NULL UNIQUE, IsActive bit NOT NULL DEFAULT 1,
  CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME()
 );
 CREATE TABLE dbo.CommerceGiftModelVersions(
  ModelVersionID int IDENTITY PRIMARY KEY, ModelID int NOT NULL REFERENCES dbo.CommerceGiftModels(ModelID),
  VersionNumber int NOT NULL, Method varchar(10) NOT NULL CHECK(Method IN ('TIERED','MULTIPLE')),
  CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
  UNIQUE(ModelID,VersionNumber)
 );
 CREATE TABLE dbo.CommerceGiftModelTiers(
  TierID int IDENTITY PRIMARY KEY, ModelVersionID int NOT NULL REFERENCES dbo.CommerceGiftModelVersions(ModelVersionID),
  MinQuantity int NOT NULL CHECK(MinQuantity>0), GiftQuantity int NOT NULL CHECK(GiftQuantity>0),
  UNIQUE(ModelVersionID,MinQuantity)
 );
 CREATE TABLE dbo.CommerceGiftDocuments(
  DocumentID int IDENTITY PRIMARY KEY, Description nvarchar(200) NOT NULL, Notes nvarchar(2000) NULL,
  StartsOn date NOT NULL, EndsOn date NULL,
  Status varchar(10) NOT NULL DEFAULT 'DRAFT' CHECK(Status IN ('DRAFT','APPROVED','CANCELLED')),
  CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
  UpdatedBy int NULL REFERENCES dbo.Users(UserID), UpdatedAt datetime2 NULL,
  ApprovedBy int NULL REFERENCES dbo.Users(UserID), ApprovedAt datetime2 NULL,
  CancelledBy int NULL REFERENCES dbo.Users(UserID), CancelledAt datetime2 NULL, CHECK(EndsOn>=StartsOn)
 );
 CREATE TABLE dbo.CommerceGiftRules(
  RuleID int IDENTITY PRIMARY KEY, DocumentID int NOT NULL REFERENCES dbo.CommerceGiftDocuments(DocumentID),
  ModelVersionID int NOT NULL REFERENCES dbo.CommerceGiftModelVersions(ModelVersionID),
  Scope varchar(6) NOT NULL CHECK(Scope IN ('SINGLE','BASKET')),
  BrandID int NULL REFERENCES dbo.CrmBrands(BrandID),
  PurchaseUnitID int NOT NULL REFERENCES dbo.PackagingTypes(PackagingTypeID),
  GiftProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID),
  GiftUnitID int NOT NULL REFERENCES dbo.PackagingTypes(PackagingTypeID),
  Priority int NOT NULL CHECK(Priority>0), IsActive bit NOT NULL
 );
 CREATE INDEX IX_CommerceGiftRules_Document ON dbo.CommerceGiftRules(DocumentID,RuleID);
 CREATE TABLE dbo.CommerceGiftRuleProducts(
  RuleID int NOT NULL REFERENCES dbo.CommerceGiftRules(RuleID) ON DELETE CASCADE,
  ProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID), PRIMARY KEY(RuleID,ProductID)
 );
 CREATE TABLE dbo.CommerceGiftRuleCustomerTypes(
  RuleID int NOT NULL REFERENCES dbo.CommerceGiftRules(RuleID) ON DELETE CASCADE,
  PartyTypeID int NOT NULL REFERENCES dbo.CrmPartyTypes(PartyTypeID), PRIMARY KEY(RuleID,PartyTypeID)
 );
 CREATE TABLE dbo.CommerceGiftRuleCustomerActivities(
  RuleID int NOT NULL REFERENCES dbo.CommerceGiftRules(RuleID) ON DELETE CASCADE,
  ActivityID int NOT NULL REFERENCES dbo.CrmActivities(ActivityID), PRIMARY KEY(RuleID,ActivityID)
 );
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RequireCommerceGiftPermission @Actor int,@Code nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID
 JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID
 JOIN dbo.Users u ON u.UserID=ur.UserID
 WHERE ur.UserID=@Actor AND p.PermissionCode=@Code AND u.IsActive=1 AND ur.IsActive=1 AND r.IsActive=1 AND rp.IsActive=1 AND p.IsActive=1)
  THROW 51270,'Gift permission denied.',1;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftModels @Actor int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT m.ModelID,m.Title,m.IsActive,v.ModelVersionID,v.VersionNumber,v.Method,
 (SELECT t.MinQuantity,t.GiftQuantity FROM dbo.CommerceGiftModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.MinQuantity FOR JSON PATH) Tiers
 FROM dbo.CommerceGiftModels m JOIN dbo.CommerceGiftModelVersions v ON v.ModelID=m.ModelID
 ORDER BY m.Title,v.VersionNumber DESC;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceGiftModelVersion
 @Actor int,@ModelID int=NULL,@Title nvarchar(200)=NULL,@Method varchar(10),@Tiers nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 IF @Method IS NULL OR @Method NOT IN ('TIERED','MULTIPLE') OR ISNULL(ISJSON(@Tiers,ARRAY),0)<>1
  THROW 51271,'Invalid gift model.',1;
 DECLARE @Steps TABLE(MinQuantity int,GiftQuantity int);
 INSERT @Steps SELECT MinQuantity,GiftQuantity FROM OPENJSON(@Tiers)
 WITH(MinQuantity int '$.min',GiftQuantity int '$.gift');
 IF NOT EXISTS(SELECT 1 FROM @Steps) OR (SELECT COUNT(*) FROM @Steps)>100
 OR (@Method='MULTIPLE' AND (SELECT COUNT(*) FROM @Steps)<>1)
 OR EXISTS(SELECT 1 FROM @Steps WHERE ISNULL(MinQuantity,0)<1 OR ISNULL(GiftQuantity,0)<1)
 OR EXISTS(SELECT 1 FROM @Steps GROUP BY MinQuantity HAVING COUNT(*)>1)
  THROW 51271,'Invalid gift tiers.',1;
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
 INSERT dbo.CommerceGiftModelTiers(ModelVersionID,MinQuantity,GiftQuantity) SELECT @VersionID,MinQuantity,GiftQuantity FROM @Steps;
 COMMIT;
 SELECT @VersionID ModelVersionID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceGiftModelActive @Actor int,@ModelID int,@Active bit
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 UPDATE dbo.CommerceGiftModels SET IsActive=@Active WHERE ModelID=@ModelID;
 IF @@ROWCOUNT=0 THROW 51271,'Gift model unavailable.',1;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT DocumentID,Description,StartsOn,EndsOn,Status,COUNT(*) OVER() Total
 FROM dbo.CommerceGiftDocuments WHERE (@Search IS NULL OR CHARINDEX(@Search,Description)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR Status IN (SELECT value FROM OPENJSON(@Statuses)))
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Descending=0 THEN DocumentID END,DocumentID DESC OFFSET (@Page-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 SELECT * FROM dbo.CommerceGiftDocuments WHERE DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,p.Name GiftProductName,pu.Name PurchaseUnit,gu.Name GiftUnit,
 (SELECT x.ProductID,p.Name FROM dbo.CommerceGiftRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID WHERE x.RuleID=r.RuleID FOR JSON PATH) Products,
 (SELECT PartyTypeID FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID FOR JSON PATH) Types,
 (SELECT ActivityID FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID FOR JSON PATH) Activities
 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceGiftModels m ON m.ModelID=v.ModelID JOIN dbo.CommerceProducts p ON p.ProductID=r.GiftProductID
 JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID
 WHERE r.DocumentID=@DocumentID ORDER BY r.Priority,r.RuleID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceGiftDocument
 @Actor int,@DocumentID int=NULL,@Description nvarchar(200),@StartsOn date,@EndsOn date=NULL,@Notes nvarchar(2000)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 IF NULLIF(TRIM(@Description),N'') IS NULL OR @StartsOn IS NULL OR @EndsOn<@StartsOn
  THROW 51271,'Invalid gift document.',1;
 IF @DocumentID IS NULL
 BEGIN
  INSERT dbo.CommerceGiftDocuments(Description,StartsOn,EndsOn,Notes,CreatedBy)
  VALUES(TRIM(@Description),@StartsOn,@EndsOn,@Notes,@Actor);
  SET @DocumentID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE
 BEGIN
  UPDATE dbo.CommerceGiftDocuments SET Description=TRIM(@Description),StartsOn=@StartsOn,EndsOn=@EndsOn,Notes=@Notes,
  UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE DocumentID=@DocumentID AND Status='DRAFT';
  IF @@ROWCOUNT=0 THROW 51272,'Gift document is not editable.',1;
 END;
 SELECT @DocumentID DocumentID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceGiftRule
 @Actor int,@DocumentID int,@RuleID int=NULL,@Version int,@Scope varchar(6),@Brand int=NULL,@PurchaseUnit int,
 @GiftProduct int,@GiftUnit int,@Priority int,@Active bit,@Products nvarchar(max),@Types nvarchar(max),@Activities nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 IF ISNULL(ISJSON(@Products,ARRAY),0)<>1 OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
  THROW 51271,'Invalid gift rule selections.',1;
 DECLARE @Members TABLE(ID int PRIMARY KEY);
 INSERT @Members SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@Products) WHERE type=2 AND TRY_CONVERT(int,value)>0;
 IF @Scope IS NULL OR @Scope NOT IN ('SINGLE','BASKET') OR ISNULL(@Priority,0)<1
 OR (SELECT COUNT(*) FROM @Members)<>(SELECT COUNT(*) FROM OPENJSON(@Products))
 OR (@Scope='SINGLE' AND (SELECT COUNT(*) FROM @Members)<>1)
 OR (@Scope='BASKET' AND ((SELECT COUNT(*) FROM @Members) NOT BETWEEN 2 AND 500
      OR NOT EXISTS(SELECT 1 FROM dbo.PackagingTypes WHERE PackagingTypeID=@PurchaseUnit AND IsBase=1 AND IsActive=1)))
 OR (@Brand IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@Brand AND IsActive=1))
 OR EXISTS(SELECT 1 FROM @Members x WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p
     JOIN dbo.PackagingTypes u ON u.PackagingTypeID=@PurchaseUnit AND u.IsActive=1
     LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
     WHERE p.ProductID=x.ID AND p.IsActive=1 AND (@Brand IS NULL OR b.BrandID=@Brand)
     AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=@PurchaseUnit))))
 OR NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.PackagingTypes u ON u.PackagingTypeID=@GiftUnit AND u.IsActive=1
     WHERE p.ProductID=@GiftProduct AND p.IsActive=1 AND (u.IsBase=1 OR EXISTS(
     SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=@GiftUnit)))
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
  INSERT dbo.CommerceGiftRules(DocumentID,ModelVersionID,Scope,BrandID,PurchaseUnitID,GiftProductID,GiftUnitID,Priority,IsActive)
  VALUES(@DocumentID,@Version,@Scope,@Brand,@PurchaseUnit,@GiftProduct,@GiftUnit,@Priority,@Active);
  SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE
 BEGIN
  UPDATE dbo.CommerceGiftRules SET ModelVersionID=@Version,Scope=@Scope,BrandID=@Brand,PurchaseUnitID=@PurchaseUnit,
  GiftProductID=@GiftProduct,GiftUnitID=@GiftUnit,Priority=@Priority,IsActive=@Active WHERE RuleID=@RuleID AND DocumentID=@DocumentID;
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
CREATE OR ALTER PROCEDURE dbo.sp_RemoveCommerceGiftRule @Actor int,@DocumentID int,@RuleID int
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_EDIT';
 BEGIN TRAN;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
  THROW 51272,'Gift document is not editable.',1;
 DELETE dbo.CommerceGiftRules WHERE RuleID=@RuleID AND DocumentID=@DocumentID;
 IF @@ROWCOUNT=0 THROW 51271,'Gift rule unavailable.',1;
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
     JOIN dbo.CommerceProducts gp ON gp.ProductID=r.GiftProductID
     WHERE r.DocumentID=@DocumentID AND r.IsActive=1 AND
      (m.IsActive=0 OR pu.IsActive=0 OR gu.IsActive=0 OR gp.IsActive=0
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
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceGiftLookups @Actor int,@Search nvarchar(150)=NULL,@Category int=NULL,@Selected nvarchar(max)=N'[]'
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 ;WITH Categories AS(
 SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category
 UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Categories parent ON parent.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM dbo.CommerceProducts p WHERE p.IsActive=1
 AND (@Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0)
 AND (@Category IS NULL OR p.ProductCategoryID IN (SELECT ProductCategoryID FROM Categories)) ORDER BY p.Name,p.ProductID;
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories WHERE IsActive=1 ORDER BY DisplayName;
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
 SELECT a.ActivityID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE a.IsActive=1 ORDER BY a.DisplayName;
 SELECT p.ProductID,u.PackagingTypeID,u.Name,u.IsBase
 FROM dbo.CommerceProducts p CROSS JOIN dbo.PackagingTypes u
 WHERE p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected)) AND u.IsActive=1
 AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=u.PackagingTypeID))
 ORDER BY u.IsBase DESC,u.Name;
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
 AND EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts x JOIN #Input i ON i.ProductID=x.ProductID WHERE x.RuleID=r.RuleID);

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
 CREATE TABLE #Awards(RuleID int PRIMARY KEY,DocumentID int,ModelVersionID int,TierID int,
  ParticipatingBaseQuantity decimal(38,0),GiftProductID int,GiftUnitID int,GiftQuantity decimal(38,0),GiftBaseQuantity decimal(38,0));
 CREATE TABLE #Participation(RuleID int,ProductID int,PurchaseQuantity decimal(38,0),PRIMARY KEY(RuleID,ProductID));
 DECLARE @Rule int,@Document int,@Version int,@PurchaseUnit int,@GiftProduct int,@GiftUnit int,@Scope varchar(6),@Brand int;
 DECLARE @Total decimal(38,0),@BuyFactor decimal(38,0),@GiftFactor decimal(38,0),@Gift decimal(38,0),
 @Threshold decimal(38,0),@Tier int,@Method varchar(10);
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT RuleID,DocumentID,ModelVersionID,PurchaseUnitID,GiftProductID,GiftUnitID,Scope,BrandID FROM #Rules ORDER BY Priority,RuleID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand;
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
   SELECT @Rule,r.ProductID,r.PurchaseQuantity FROM #Remaining r JOIN dbo.CommerceGiftRuleProducts x
   ON x.RuleID=@Rule AND x.ProductID=r.ProductID
   WHERE @Brand IS NULL OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
    WHERE p.ProductID=r.ProductID AND b.BrandID=@Brand AND b.IsActive=1);
   SELECT @Total=SUM(PurchaseQuantity) FROM #Participation WHERE RuleID=@Rule;
   SELECT TOP(1) @Tier=t.TierID,@Threshold=t.MinQuantity*@BuyFactor,@Gift=t.GiftQuantity,@Method=v.Method
   FROM dbo.CommerceGiftModelTiers t JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=t.ModelVersionID
   WHERE t.ModelVersionID=@Version AND t.MinQuantity*@BuyFactor<=@Total ORDER BY t.MinQuantity DESC;
   IF @Tier IS NOT NULL
   BEGIN
    IF @Method='MULTIPLE' SET @Gift=@Gift*CONVERT(decimal(38,0),(@Total-@Total%@Threshold)/@Threshold);
    INSERT #Awards VALUES(@Rule,@Document,@Version,@Tier,@Total,@GiftProduct,@GiftUnit,@Gift,@Gift*@GiftFactor);
    DELETE r FROM #Remaining r JOIN #Participation p ON p.RuleID=@Rule AND p.ProductID=r.ProductID;
   END
   ELSE DELETE FROM #Participation WHERE RuleID=@Rule;
  END;
  FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@PurchaseUnit,@GiftProduct,@GiftUnit,@Scope,@Brand;
 END;
 CLOSE rules_cursor;
 DEALLOCATE rules_cursor;
 SELECT a.*, p.Name GiftProductName,u.Name GiftUnit FROM #Awards a JOIN #Rules r ON r.RuleID=a.RuleID
 JOIN dbo.CommerceProducts p ON p.ProductID=a.GiftProductID JOIN dbo.PackagingTypes u ON u.PackagingTypeID=a.GiftUnitID ORDER BY r.Priority,a.RuleID;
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
INSERT dbo.Permissions(PermissionCode,PermissionName,PermissionGroup)
SELECT p.Code,p.Title,N'جوایز فروش' FROM (VALUES
(N'COMMERCE_GIFT_VIEW',N'مشاهده جوایز فروش'),(N'COMMERCE_GIFT_EDIT',N'ویرایش جوایز فروش'),
(N'COMMERCE_GIFT_APPROVE',N'تأیید بخشنامه جوایز'),(N'COMMERCE_GIFT_CANCEL',N'ابطال بخشنامه جوایز')) p(Code,Title)
WHERE NOT EXISTS(SELECT 1 FROM dbo.Permissions x WHERE x.PermissionCode=p.Code);
DECLARE @Parent int=(SELECT ParentID FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1);
IF @Parent IS NULL THROW 51271,'Commerce menu prerequisite is missing.',1;
IF NOT EXISTS(SELECT 1 FROM dbo.Menu WHERE Url=N'/commerce/gifts')
 EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'جوایز فروش',@MenuKind=N'PAGE',@Url=N'/commerce/gifts',@Icon=N'GiftOutlined',@SortOrder=4;
DECLARE @Menu int=(SELECT MenuID FROM dbo.Menu WHERE ParentID=@Parent AND Url=N'/commerce/gifts' AND IsActive=1);
IF @Menu IS NULL THROW 51271,'Gift menu unavailable.',1;
INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT r.RoleID,@Menu,1,1 FROM dbo.Roles r WHERE r.RoleID=1 AND r.IsActive=1
AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus x WHERE x.RoleID=r.RoleID AND x.MenuID=@Menu);
INSERT dbo.RolePermissions(RoleID,PermissionID,IsActive)
SELECT r.RoleID,p.PermissionID,1 FROM dbo.Roles r CROSS JOIN dbo.Permissions p
WHERE r.RoleID=1 AND r.IsActive=1 AND p.PermissionCode IN
(N'COMMERCE_GIFT_VIEW',N'COMMERCE_GIFT_EDIT',N'COMMERCE_GIFT_APPROVE',N'COMMERCE_GIFT_CANCEL')
AND NOT EXISTS(SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleID=r.RoleID AND x.PermissionID=p.PermissionID);
GO


