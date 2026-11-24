
-- Commerce products and CRM master data are prerequisites (patch 177).
IF OBJECT_ID(N'dbo.CommerceDiscountModels',N'U') IS NULL
BEGIN
 CREATE TABLE dbo.CommerceDiscountModels(
  ModelID int IDENTITY PRIMARY KEY, Title nvarchar(200) NOT NULL UNIQUE, IsActive bit NOT NULL DEFAULT 1,
  CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME()
 );
 CREATE TABLE dbo.CommerceDiscountModelVersions(
  ModelVersionID int IDENTITY PRIMARY KEY, ModelID int NOT NULL REFERENCES dbo.CommerceDiscountModels(ModelID),
  VersionNumber int NOT NULL, Method varchar(10) NOT NULL CHECK(Method IN ('FIXED','PER_UNIT','TIERED','MULTIPLE')),
  Kind varchar(7) NOT NULL CHECK(Kind IN ('RIAL','PERCENT')),
  Basis varchar(8) NOT NULL CHECK(Basis IN ('QUANTITY','AMOUNT')),
  CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
  UNIQUE(ModelID,VersionNumber)
 );
 CREATE TABLE dbo.CommerceDiscountModelTiers(
  TierID int IDENTITY PRIMARY KEY, ModelVersionID int NOT NULL REFERENCES dbo.CommerceDiscountModelVersions(ModelVersionID),
  Threshold bigint NOT NULL CHECK(Threshold>=0), DiscountValue decimal(19,4) NOT NULL CHECK(DiscountValue>=0),
  UNIQUE(ModelVersionID,Threshold)
 );
 CREATE TABLE dbo.CommerceDiscountDocuments(
  DocumentID int IDENTITY PRIMARY KEY, Description nvarchar(200) NOT NULL, Notes nvarchar(2000) NULL,
  StartsOn date NOT NULL, EndsOn date NULL,
  Status varchar(10) NOT NULL DEFAULT 'DRAFT' CHECK(Status IN ('DRAFT','APPROVED','CANCELLED')),
  CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
  UpdatedBy int NULL REFERENCES dbo.Users(UserID), UpdatedAt datetime2 NULL,
  ApprovedBy int NULL REFERENCES dbo.Users(UserID), ApprovedAt datetime2 NULL,
  CancelledBy int NULL REFERENCES dbo.Users(UserID), CancelledAt datetime2 NULL, CHECK(EndsOn>=StartsOn)
 );
 CREATE TABLE dbo.CommerceDiscountRules(
  RuleID int IDENTITY PRIMARY KEY, DocumentID int NOT NULL REFERENCES dbo.CommerceDiscountDocuments(DocumentID),
  ModelVersionID int NOT NULL REFERENCES dbo.CommerceDiscountModelVersions(ModelVersionID),
  AppliesTo varchar(5) NOT NULL CHECK(AppliesTo IN ('LINE','ORDER')),
  BrandID int NULL REFERENCES dbo.CrmBrands(BrandID),
  PaymentMethod varchar(8) NULL CHECK(PaymentMethod IN ('CASH','NON_CASH')),
  MinQuantity bigint NULL CHECK(MinQuantity>0), MinAmount bigint NULL CHECK(MinAmount>0),
  Priority int NOT NULL CHECK(Priority>0), IsActive bit NOT NULL
 );
 CREATE INDEX IX_CommerceDiscountRules_Document ON dbo.CommerceDiscountRules(DocumentID,RuleID);
 CREATE TABLE dbo.CommerceDiscountRuleProducts(
  RuleID int NOT NULL REFERENCES dbo.CommerceDiscountRules(RuleID) ON DELETE CASCADE,
  ProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID), PRIMARY KEY(RuleID,ProductID)
 );
 CREATE TABLE dbo.CommerceDiscountRuleCustomerTypes(
  RuleID int NOT NULL REFERENCES dbo.CommerceDiscountRules(RuleID) ON DELETE CASCADE,
  PartyTypeID int NOT NULL REFERENCES dbo.CrmPartyTypes(PartyTypeID), PRIMARY KEY(RuleID,PartyTypeID)
 );
 CREATE TABLE dbo.CommerceDiscountRuleCustomerActivities(
  RuleID int NOT NULL REFERENCES dbo.CommerceDiscountRules(RuleID) ON DELETE CASCADE,
  ActivityID int NOT NULL REFERENCES dbo.CrmActivities(ActivityID), PRIMARY KEY(RuleID,ActivityID)
 );
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RequireCommerceDiscountPermission @Actor int,@Code nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID
 JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID
 JOIN dbo.Users u ON u.UserID=ur.UserID
 WHERE ur.UserID=@Actor AND p.PermissionCode=@Code AND u.IsActive=1 AND ur.IsActive=1 AND r.IsActive=1 AND rp.IsActive=1 AND p.IsActive=1)
  THROW 51280,'Gift permission denied.',1;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceDiscountModels @Actor int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT m.ModelID,m.Title,m.IsActive,v.ModelVersionID,v.VersionNumber,v.Method,v.Kind,v.Basis,
 (SELECT t.Threshold,t.DiscountValue FROM dbo.CommerceDiscountModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.Threshold FOR JSON PATH) Tiers
 FROM dbo.CommerceDiscountModels m JOIN dbo.CommerceDiscountModelVersions v ON v.ModelID=m.ModelID
 ORDER BY m.Title,v.VersionNumber DESC;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceDiscountModelVersion
 @Actor int,@ModelID int=NULL,@Title nvarchar(200)=NULL,@Method varchar(10),@Kind varchar(7),@Basis varchar(8),@Tiers nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_EDIT';
 IF @Method IS NULL OR @Method NOT IN ('FIXED','PER_UNIT','TIERED','MULTIPLE')
 OR @Kind IS NULL OR @Kind NOT IN ('RIAL','PERCENT') OR @Basis IS NULL OR @Basis NOT IN ('QUANTITY','AMOUNT')
 OR (@Method IN ('PER_UNIT','MULTIPLE') AND @Kind<>'RIAL')
 OR (@Method='PER_UNIT' AND @Basis<>'QUANTITY') OR ISNULL(ISJSON(@Tiers,ARRAY),0)<>1
  THROW 51281,'Invalid discount model.',1;
 DECLARE @Steps TABLE(Threshold bigint,DiscountValue decimal(19,4));
 INSERT @Steps SELECT Threshold,DiscountValue FROM OPENJSON(@Tiers)
 WITH(Threshold bigint '$.threshold',DiscountValue decimal(19,4) '$.value');
 IF NOT EXISTS(SELECT 1 FROM @Steps) OR (SELECT COUNT(*) FROM @Steps)>100
 OR (@Method<>'TIERED' AND (SELECT COUNT(*) FROM @Steps)<>1)
 OR EXISTS(SELECT 1 FROM @Steps WHERE Threshold IS NULL OR DiscountValue IS NULL OR DiscountValue<0
 OR (@Method IN ('FIXED','PER_UNIT') AND Threshold<>0) OR (@Method IN ('TIERED','MULTIPLE') AND Threshold<=0)
 OR (@Kind='PERCENT' AND DiscountValue>100) OR (@Kind='RIAL' AND DiscountValue<>ROUND(DiscountValue,0,1)))
 OR EXISTS(SELECT 1 FROM @Steps GROUP BY Threshold HAVING COUNT(*)>1)
  THROW 51281,'Invalid discount tiers.',1;
 BEGIN TRAN;
 IF @ModelID IS NULL
 BEGIN
  IF NULLIF(TRIM(@Title),N'') IS NULL THROW 51281,'Gift model title required.',1;
  INSERT dbo.CommerceDiscountModels(Title,CreatedBy) VALUES(TRIM(@Title),@Actor);
  SET @ModelID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountModels WITH(UPDLOCK,HOLDLOCK) WHERE ModelID=@ModelID AND IsActive=1)
  THROW 51281,'Gift model unavailable.',1;
 DECLARE @Version int=(SELECT ISNULL(MAX(VersionNumber),0)+1 FROM dbo.CommerceDiscountModelVersions WHERE ModelID=@ModelID);
 INSERT dbo.CommerceDiscountModelVersions(ModelID,VersionNumber,Method,Kind,Basis,CreatedBy) VALUES(@ModelID,@Version,@Method,@Kind,@Basis,@Actor);
 DECLARE @VersionID int=CONVERT(int,SCOPE_IDENTITY());
 INSERT dbo.CommerceDiscountModelTiers(ModelVersionID,Threshold,DiscountValue) SELECT @VersionID,Threshold,DiscountValue FROM @Steps;
 COMMIT;
 SELECT @VersionID ModelVersionID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceDiscountModelActive @Actor int,@ModelID int,@Active bit
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_EDIT';
 UPDATE dbo.CommerceDiscountModels SET IsActive=@Active WHERE ModelID=@ModelID;
 IF @@ROWCOUNT=0 THROW 51281,'Gift model unavailable.',1;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocuments
 @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=N'[]',@Sort varchar(12)='id',@Descending bit=1
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT DocumentID,Description,StartsOn,EndsOn,Status,COUNT(*) OVER() Total
 FROM dbo.CommerceDiscountDocuments WHERE (@Search IS NULL OR CHARINDEX(@Search,Description)>0)
 AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR Status IN (SELECT value FROM OPENJSON(@Statuses)))
 ORDER BY CASE WHEN @Sort='description' AND @Descending=0 THEN Description END,
 CASE WHEN @Sort='description' AND @Descending=1 THEN Description END DESC,
 CASE WHEN @Sort='date' AND @Descending=0 THEN StartsOn END,
 CASE WHEN @Sort='date' AND @Descending=1 THEN StartsOn END DESC,
 CASE WHEN @Descending=0 THEN DocumentID END,DocumentID DESC OFFSET (@Page-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceDiscountDocument @Actor int,@DocumentID int
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 SELECT * FROM dbo.CommerceDiscountDocuments WHERE DocumentID=@DocumentID;
 SELECT r.*,m.Title ModelTitle,v.VersionNumber,
 (SELECT x.ProductID,p.Name FROM dbo.CommerceDiscountRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID WHERE x.RuleID=r.RuleID FOR JSON PATH) Products,
 (SELECT PartyTypeID FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID FOR JSON PATH) Types,
 (SELECT ActivityID FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID FOR JSON PATH) Activities
 FROM dbo.CommerceDiscountRules r JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.CommerceDiscountModels m ON m.ModelID=v.ModelID
 WHERE r.DocumentID=@DocumentID ORDER BY r.Priority,r.RuleID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceDiscountDocument
 @Actor int,@DocumentID int=NULL,@Description nvarchar(200),@StartsOn date,@EndsOn date=NULL,@Notes nvarchar(2000)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_EDIT';
 IF NULLIF(TRIM(@Description),N'') IS NULL OR @StartsOn IS NULL OR @EndsOn<@StartsOn
  THROW 51281,'Invalid gift document.',1;
 IF @DocumentID IS NULL
 BEGIN
  INSERT dbo.CommerceDiscountDocuments(Description,StartsOn,EndsOn,Notes,CreatedBy)
  VALUES(TRIM(@Description),@StartsOn,@EndsOn,@Notes,@Actor);
  SET @DocumentID=CONVERT(int,SCOPE_IDENTITY());
 END
 ELSE
 BEGIN
  UPDATE dbo.CommerceDiscountDocuments SET Description=TRIM(@Description),StartsOn=@StartsOn,EndsOn=@EndsOn,Notes=@Notes,
  UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE DocumentID=@DocumentID AND Status='DRAFT';
  IF @@ROWCOUNT=0 THROW 51282,'Gift document is not editable.',1;
 END;
 SELECT @DocumentID DocumentID;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceDiscountRule
 @Actor int,@DocumentID int,@RuleID int=NULL,@Version int,@AppliesTo varchar(5),@Brand int=NULL,
 @Payment varchar(8)=NULL,@MinQuantity bigint=NULL,@MinAmount bigint=NULL,@Priority int,@Active bit,
 @Products nvarchar(max),@Types nvarchar(max),@Activities nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_EDIT';
 IF ISNULL(ISJSON(@Products,ARRAY),0)<>1 OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
  THROW 51281,'Invalid gift rule selections.',1;
 DECLARE @Members TABLE(ID int PRIMARY KEY);
 INSERT @Members SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@Products) WHERE type=2 AND TRY_CONVERT(int,value)>0;
 IF @AppliesTo IS NULL OR @AppliesTo NOT IN ('LINE','ORDER') OR ISNULL(@Priority,0)<1
 OR @Payment NOT IN ('CASH','NON_CASH') OR @MinQuantity<=0 OR @MinAmount<=0
 OR (SELECT COUNT(*) FROM @Members)<>(SELECT COUNT(*) FROM OPENJSON(@Products))
 OR (SELECT COUNT(*) FROM @Members)>500 OR (@AppliesTo='LINE' AND NOT EXISTS(SELECT 1 FROM @Members))
 OR (@Brand IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@Brand AND IsActive=1))
 OR EXISTS(SELECT 1 FROM @Members x WHERE NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts p
     LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
     WHERE p.ProductID=x.ID AND p.IsActive=1 AND (@Brand IS NULL OR b.BrandID=@Brand)))
 OR EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE j.type<>2 OR NOT EXISTS(
     SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
 OR EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE j.type<>2 OR NOT EXISTS(
     SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
     WHERE a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1))
  THROW 51281,'Invalid gift rule.',1;
 BEGIN TRAN;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
  THROW 51282,'Gift document is not editable.',1;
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
 UPDATE dbo.CommerceDiscountDocuments SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 COMMIT;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RemoveCommerceDiscountRule @Actor int,@DocumentID int,@RuleID int
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_EDIT';
 BEGIN TRAN;
 IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
  THROW 51282,'Gift document is not editable.',1;
 DELETE dbo.CommerceDiscountRules WHERE RuleID=@RuleID AND DocumentID=@DocumentID;
 IF @@ROWCOUNT=0 THROW 51281,'Gift rule unavailable.',1;
 UPDATE dbo.CommerceDiscountDocuments SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 COMMIT;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceDiscountDocumentStatus @Actor int,@DocumentID int,@Status varchar(10)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 BEGIN TRAN;
 IF @Status='APPROVED'
 BEGIN
  EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_APPROVE';
  IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountDocuments WITH(UPDLOCK,HOLDLOCK) WHERE DocumentID=@DocumentID AND Status='DRAFT')
   THROW 51282,'Gift document cannot be approved.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRules WHERE DocumentID=@DocumentID AND IsActive=1)
   OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRules r
     JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
     JOIN dbo.CommerceDiscountModels m ON m.ModelID=v.ModelID
     WHERE r.DocumentID=@DocumentID AND r.IsActive=1 AND
      (m.IsActive=0
       OR (r.BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=r.BrandID AND IsActive=1))
       OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts x JOIN dbo.CommerceProducts p ON p.ProductID=x.ProductID
         LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
         WHERE x.RuleID=r.RuleID AND (p.IsActive=0 OR (r.BrandID IS NOT NULL AND ISNULL(b.BrandID,0)<>r.BrandID)))
       OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes x JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=x.PartyTypeID WHERE x.RuleID=r.RuleID AND t.IsActive=0)
       OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities x JOIN dbo.CrmActivities a ON a.ActivityID=x.ActivityID JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID WHERE x.RuleID=r.RuleID AND (a.IsActive=0 OR t.IsActive=0))))
   THROW 51281,'Document requires valid active gift rules.',1;
  UPDATE dbo.CommerceDiscountDocuments SET Status='APPROVED',ApprovedBy=@Actor,ApprovedAt=SYSDATETIME() WHERE DocumentID=@DocumentID;
 END
 ELSE IF @Status='CANCELLED'
 BEGIN
  EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_CANCEL';
  UPDATE dbo.CommerceDiscountDocuments SET Status='CANCELLED',CancelledBy=@Actor,CancelledAt=SYSDATETIME()
  WHERE DocumentID=@DocumentID AND Status IN ('APPROVED','DRAFT');
  IF @@ROWCOUNT=0 THROW 51282,'Gift document cannot be cancelled.',1;
 END
 ELSE THROW 51281,'Invalid gift document status.',1;
 COMMIT;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceDiscountLookups @Actor int,@Search nvarchar(150)=NULL,@Category int=NULL,@Selected nvarchar(max)=N'[]'
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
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

INSERT dbo.Permissions(PermissionCode,PermissionName,PermissionGroup)
SELECT p.Code,p.Title,N'تخفیفات فروش' FROM (VALUES
(N'COMMERCE_DISCOUNT_VIEW',N'مشاهده تخفیفات فروش'),(N'COMMERCE_DISCOUNT_EDIT',N'ویرایش تخفیفات فروش'),
(N'COMMERCE_DISCOUNT_APPROVE',N'تأیید بخشنامه تخفیف'),(N'COMMERCE_DISCOUNT_CANCEL',N'ابطال بخشنامه تخفیف')) p(Code,Title)
WHERE NOT EXISTS(SELECT 1 FROM dbo.Permissions x WHERE x.PermissionCode=p.Code);
DECLARE @Parent int=(SELECT ParentID FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1);
IF @Parent IS NULL THROW 51281,'Commerce menu prerequisite is missing.',1;
IF NOT EXISTS(SELECT 1 FROM dbo.Menu WHERE Url=N'/commerce/discounts')
 EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'تخفیفات فروش',@MenuKind=N'PAGE',@Url=N'/commerce/discounts',@Icon=N'PercentageOutlined',@SortOrder=5;
DECLARE @Menu int=(SELECT MenuID FROM dbo.Menu WHERE ParentID=@Parent AND Url=N'/commerce/discounts' AND IsActive=1);
IF @Menu IS NULL THROW 51281,'Gift menu unavailable.',1;
INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT r.RoleID,@Menu,1,1 FROM dbo.Roles r WHERE r.RoleID=1 AND r.IsActive=1
AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus x WHERE x.RoleID=r.RoleID AND x.MenuID=@Menu);
INSERT dbo.RolePermissions(RoleID,PermissionID,IsActive)
SELECT r.RoleID,p.PermissionID,1 FROM dbo.Roles r CROSS JOIN dbo.Permissions p
WHERE r.RoleID=1 AND r.IsActive=1 AND p.PermissionCode IN
(N'COMMERCE_DISCOUNT_VIEW',N'COMMERCE_DISCOUNT_EDIT',N'COMMERCE_DISCOUNT_APPROVE',N'COMMERCE_DISCOUNT_CANCEL')
AND NOT EXISTS(SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleID=r.RoleID AND x.PermissionID=p.PermissionID);
GO

CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceDiscounts
 @Actor int,@PartyID int,@BrandID int=NULL,@OnDate date,@Payment varchar(8)=NULL,@Items nvarchar(max)
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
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

 SELECT r.*,v.Kind,v.Method,v.Basis INTO #Rules FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@OnDate AND (d.EndsOn IS NULL OR d.EndsOn>=@OnDate)
 AND (r.PaymentMethod IS NULL OR r.PaymentMethod=@Payment) AND (r.BrandID IS NULL OR r.BrandID=@BrandID)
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
 DECLARE @Candidates TABLE(LineID int PRIMARY KEY,Qty decimal(38,0),Amount bigint);
 DECLARE @Rule int,@Document int,@Version int,@Tier int,@Brand int,@MinQty bigint,@MinAmount bigint,@At varchar(5),
 @Kind varchar(7),@Method varchar(10),@Basis varchar(8),@Net bigint,@Cap bigint,@MatchedAmount bigint,@Amount bigint,
 @Qty decimal(38,0),@Measure decimal(38,0),@Threshold bigint,@Value decimal(19,4),@Raw decimal(38,4),@Multiple decimal(38,0);
 DECLARE rules_cursor CURSOR LOCAL FAST_FORWARD FOR
 SELECT RuleID,DocumentID,ModelVersionID,AppliesTo,BrandID,MinQuantity,MinAmount,Kind,Method,Basis FROM #Rules
 ORDER BY CASE WHEN AppliesTo='LINE' THEN 0 ELSE 1 END,Priority,RuleID;
 OPEN rules_cursor;
 FETCH NEXT FROM rules_cursor INTO @Rule,@Document,@Version,@At,@Brand,@MinQty,@MinAmount,@Kind,@Method,@Basis;
 WHILE @@FETCH_STATUS=0
 BEGIN
  DELETE FROM @Candidates;
  INSERT @Candidates SELECT l.LineID,l.BaseQuantity,l.Gross-l.LineDiscount FROM #Lines l
  WHERE (l.Applied=0 OR @At='ORDER')
  AND (@At='ORDER' OR l.Gross>0)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=@Rule) OR EXISTS(
   SELECT 1 FROM dbo.CommerceDiscountRuleProducts x WHERE x.RuleID=@Rule AND x.ProductID=l.ProductID))
  AND (@Brand IS NULL OR EXISTS(SELECT 1 FROM dbo.CommerceProducts p JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID
   WHERE p.ProductID=l.ProductID AND b.BrandID=@Brand AND b.IsActive=1));
  SELECT @Qty=SUM(Qty),@MatchedAmount=SUM(Amount) FROM @Candidates;
  SET @Net=@Gross-(SELECT SUM(LineDiscount) FROM #Lines);
  SET @Cap=CASE WHEN @At='LINE' THEN @MatchedAmount ELSE @Net END;
  SET @Measure=CASE WHEN @Basis='QUANTITY' THEN @Qty ELSE @MatchedAmount END;
  SET @Tier=NULL;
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
END;
GO
