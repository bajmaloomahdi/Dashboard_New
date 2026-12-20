-- Requires 224, 228, 236, 239, 240, 241, 242, 243, 244 and 245.
-- Empty category assignments mean all; installation creates no policy or assignment rows.
IF OBJECT_ID(N'dbo.CrmCommercialAgentCategoryPolicies',N'U') IS NULL
 CREATE TABLE dbo.CrmCommercialAgentCategoryPolicies (
  PartyID int NOT NULL CONSTRAINT PK_CrmCommercialAgentCategoryPolicies PRIMARY KEY,
  PolicyVersion rowversion NOT NULL, UpdatedAt datetime2(0) NOT NULL, UpdatedBy int NOT NULL,
  CONSTRAINT FK_CrmCommercialAgentCategoryPolicies_Party FOREIGN KEY(PartyID) REFERENCES dbo.CrmParties(PartyID),
  CONSTRAINT FK_CrmCommercialAgentCategoryPolicies_User FOREIGN KEY(UpdatedBy) REFERENCES dbo.Users(UserID)
 );
IF OBJECT_ID(N'dbo.CrmCommercialAgentAllowedCategories',N'U') IS NULL
 CREATE TABLE dbo.CrmCommercialAgentAllowedCategories (
  PartyID int NOT NULL, ProductCategoryID int NOT NULL,
  CONSTRAINT PK_CrmCommercialAgentAllowedCategories PRIMARY KEY(PartyID,ProductCategoryID),
  CONSTRAINT FK_CrmCommercialAgentAllowedCategories_Policy FOREIGN KEY(PartyID) REFERENCES dbo.CrmCommercialAgentCategoryPolicies(PartyID),
  CONSTRAINT FK_CrmCommercialAgentAllowedCategories_Category FOREIGN KEY(ProductCategoryID) REFERENCES dbo.CrmProductCategories(ProductCategoryID)
 );
IF OBJECT_ID(N'dbo.CrmCommercialOperatorAllowedCategories',N'U') IS NULL
 CREATE TABLE dbo.CrmCommercialOperatorAllowedCategories (
  RelationID int NOT NULL, ProductCategoryID int NOT NULL,
  CONSTRAINT PK_CrmCommercialOperatorAllowedCategories PRIMARY KEY(RelationID,ProductCategoryID),
  CONSTRAINT FK_CrmCommercialOperatorAllowedCategories_Access FOREIGN KEY(RelationID) REFERENCES dbo.CrmCommercialOperatorAccess(RelationID),
  CONSTRAINT FK_CrmCommercialOperatorAllowedCategories_Category FOREIGN KEY(ProductCategoryID) REFERENCES dbo.CrmProductCategories(ProductCategoryID)
 );
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmActiveProductCategoryAncestors(@ProductCategoryID int)
RETURNS TABLE AS RETURN
(
 WITH Ancestors AS (
  SELECT ProductCategoryID,ParentCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@ProductCategoryID AND IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM Ancestors a
  JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=a.ParentCategoryID AND c.IsActive=1
 ) SELECT ProductCategoryID FROM Ancestors
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialAgentCategoryPolicy @Actor int,@PartyID int
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
 OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_VIEW')) THROW 51031,N'مجوز مشاهده لازم است.',1;
 SELECT CONVERT(varchar(18),CONVERT(binary(8),cfg.PolicyVersion),1) PolicyVersion,
   (SELECT ProductCategoryID AS id FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=p.PartyID ORDER BY ProductCategoryID FOR JSON PATH) Categories
 FROM dbo.CrmParties p LEFT JOIN dbo.CrmCommercialAgentCategoryPolicies cfg ON cfg.PartyID=p.PartyID
 WHERE p.PartyID=@PartyID AND p.CommercialRole='SALES_AGENT';
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialAgentCategoryPolicy
 @Actor int,@PartyID int,@CategoryIDs nvarchar(max)=NULL,@ExpectedVersion varchar(18)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 DECLARE @Requested binary(8)=TRY_CONVERT(binary(8),@ExpectedVersion,1);
 IF @ExpectedVersion IS NOT NULL AND (@Requested IS NULL OR DATALENGTH(@ExpectedVersion)<>18) THROW 51026,N'نسخه تنظیمات نامعتبر است.',1;
 IF @CategoryIDs IS NOT NULL AND (ISNULL(ISJSON(@CategoryIDs,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@CategoryIDs))>500
  OR EXISTS(SELECT 1 FROM OPENJSON(@CategoryIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)) THROW 51024,N'فهرست گروه‌ها نامعتبر است.',1;
 DECLARE @C table(ID int PRIMARY KEY);
 INSERT @C SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@CategoryIDs);
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Version binary(8),@Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID);
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION AgentCategories;
  EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0)
  OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THROW 51031,N'مجوز مدیریت طرف‌حساب لازم است.',1;
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51026,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@PartyID AND CommercialRole='SALES_AGENT') THROW 51024,N'نماینده فروش یافت نشد.',1;
  SELECT @Version=PolicyVersion FROM dbo.CrmCommercialAgentCategoryPolicies WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
  IF (@Version IS NULL AND @Requested IS NOT NULL) OR (@Version IS NOT NULL AND (@Requested IS NULL OR @Version<>@Requested)) THROW 51026,N'تنظیمات هم‌زمان تغییر کرده‌اند؛ صفحه را تازه‌سازی کنید.',1;
  IF @CategoryIDs IS NOT NULL
  BEGIN
   IF EXISTS(SELECT 1 FROM @C x WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=x.ID AND IsActive=1)) THROW 51024,N'گروه انتخاب‌شده نامعتبر یا غیرفعال است.',1;
   IF @Version IS NULL AND EXISTS(SELECT 1 FROM @C) INSERT dbo.CrmCommercialAgentCategoryPolicies(PartyID,UpdatedAt,UpdatedBy) VALUES(@PartyID,SYSDATETIME(),@Actor);
   ELSE IF @Version IS NOT NULL UPDATE dbo.CrmCommercialAgentCategoryPolicies SET UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE PartyID=@PartyID;
   DELETE FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=@PartyID;
   INSERT dbo.CrmCommercialAgentAllowedCategories(PartyID,ProductCategoryID) SELECT @PartyID,ID FROM @C;
  END;
  IF @Own=1 COMMIT;
  SELECT 1 Success,N'گروه‌های کالایی نماینده ذخیره شد.' Message;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION AgentCategories;
  THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialOperatorAccess
 @Actor int,@RelationID int,@Active bit,@AllBrands bit=1,@RoleIDs nvarchar(max)=N'[]',
 @PartyBrandIDs nvarchar(max)=N'[]',@ExpectedVersion varchar(18)=NULL,@EditSettings bit=NULL,@CategoryIDs nvarchar(max)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT OFF;
 IF @Active IS NULL OR @AllBrands IS NULL THROW 51301,N'وضعیت دسترسی نامعتبر است.',1;
 DECLARE @RequestedVersion binary(8)=TRY_CONVERT(binary(8),@ExpectedVersion,1);
 IF @ExpectedVersion IS NOT NULL AND (@RequestedVersion IS NULL OR DATALENGTH(@ExpectedVersion)<>18) THROW 51302,N'نسخه دسترسی نامعتبر است.',1;
 IF ISNULL(ISJSON(@RoleIDs,ARRAY),0)<>1 OR ISNULL(ISJSON(@PartyBrandIDs,ARRAY),0)<>1
 OR EXISTS(SELECT 1 FROM OPENJSON(@RoleIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)
 OR EXISTS(SELECT 1 FROM OPENJSON(@PartyBrandIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)
 THROW 51301,N'فهرست نقش یا برند نامعتبر است.',1;
 DECLARE @Roles table(ID int PRIMARY KEY); DECLARE @Brands table(ID int PRIMARY KEY);
 INSERT @Roles SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@RoleIDs);
 INSERT @Brands SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@PartyBrandIDs);
 IF @CategoryIDs IS NOT NULL AND (ISNULL(ISJSON(@CategoryIDs,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@CategoryIDs))>500
   OR EXISTS(SELECT 1 FROM OPENJSON(@CategoryIDs) WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0)) THROW 51306,N'فهرست گروه‌های کالا نامعتبر است.',1;
 DECLARE @Categories table(ID int PRIMARY KEY);
 INSERT @Categories SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@CategoryIDs);
 SET @EditSettings=ISNULL(@EditSettings,@Active);
 DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Resource nvarchar(255),@Person int,@Party int,@PartyRole varchar(11),@Version binary(8),
 @CurrentActive bit=0,@CurrentAllBrands bit=1,@CanCreate bit=0,@CanEdit bit=0,@CanToggle bit=0,@Initial bit=0,@Change bit=0;
 BEGIN TRY
  IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION VisitorOperatorAccess;
  EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @Lock<0 THROW 51302,N'سامانه مشغول است.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) THROW 51300,N'مجوز مدیریت حساب لازم است.',1;
  SET @CanCreate=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')),1,0);
  SET @CanEdit=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')),1,0);
  SET @CanToggle=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS')),1,0);
  IF @CanCreate=0 AND @CanEdit=0 AND @CanToggle=0 THROW 51300,N'مجوز مدیریت حساب لازم است.',1;
  SELECT @Person=PersonID FROM dbo.CrmPartyPersonRelations WHERE RelationID=@RelationID;
  IF @Person IS NULL THROW 51301,N'ارتباط فرد و طرف‌حساب یافت نشد.',1;
  SET @Resource=CONCAT(N'Raga360:visitor-operator:',@Person);
  EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
  IF @Lock<0 THROW 51302,N'دسترسی این فرد هم‌زمان در حال ویرایش است.',1;
  SELECT @Party=PartyID FROM dbo.CrmPartyPersonRelations WITH(UPDLOCK,HOLDLOCK) WHERE RelationID=@RelationID AND PersonID=@Person AND (@Active=0 OR IsActive=1);
  IF @Party IS NULL THROW 51301,N'ارتباط فعال فرد و طرف‌حساب یافت نشد.',1;
  SELECT @PartyRole=CommercialRole FROM dbo.CrmParties WHERE PartyID=@Party;
  SELECT @Version=AccessVersion,@CurrentActive=IsActive,@CurrentAllBrands=AllBrands FROM dbo.CrmCommercialOperatorAccess WITH(UPDLOCK,HOLDLOCK) WHERE RelationID=@RelationID;
  IF (@Version IS NULL AND @RequestedVersion IS NOT NULL) OR (@Version IS NOT NULL AND (@RequestedVersion IS NULL OR @RequestedVersion<>@Version)) THROW 51302,N'دسترسی تغییر کرده است. اطلاعات را تازه‌سازی کنید.',1;
  IF @Active<>@CurrentActive AND @CanToggle=0 THROW 51300,N'مجوز تغییر وضعیت سفارش‌گیری لازم است.',1;
  IF @Version IS NULL AND @CanCreate=1 AND @CanToggle=1 AND @Active=1
    AND NOT EXISTS(SELECT 1 FROM dbo.Users WITH(HOLDLOCK) WHERE CrmPersonID=@Person) SET @Initial=1;
  IF @CategoryIDs IS NOT NULL
  BEGIN
    IF @EditSettings=0 OR ISNULL(@PartyRole,'')<>'SALES_AGENT' OR (@CanEdit=0 AND @Initial=0) THROW 51300,N'مجوز ویرایش گروه‌های کالایی فرد لازم است.',1;
    SET @Resource=CONCAT(N'CrmPartyBrandCategory:',@Party);
    EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
    IF @Lock<0 THROW 51302,N'سامانه مشغول است.',1;
    IF EXISTS(SELECT 1 FROM @Categories x WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=x.ID AND IsActive=1)
      OR (EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=@Party)
      AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(x.ID) a JOIN dbo.CrmCommercialAgentAllowedCategories g ON g.PartyID=@Party AND g.ProductCategoryID=a.ProductCategoryID)))
      THROW 51306,N'گروه انتخاب‌شده نامعتبر، غیرفعال یا خارج از محدوده نماینده است.',1;
  END;
  IF @EditSettings=0
  BEGIN
    DELETE FROM @Roles; DELETE FROM @Brands;
    INSERT @Roles SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID
      WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR');
    INSERT @Brands SELECT PartyBrandID FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID;
    SET @AllBrands=@CurrentAllBrands;
  END;
  IF @PartyRole='CUSTOMER' AND (@Active=1 OR @EditSettings=1)
  BEGIN
    DECLARE @PurchaseRole int=(SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code=N'PURCHASE_OPERATOR' AND IsActive=1);
    IF @PurchaseRole IS NULL THROW 51304,N'نقش مسئول خرید فعال نیست.',1;
    DELETE FROM @Roles; DELETE FROM @Brands; INSERT @Roles VALUES(@PurchaseRole); SET @AllBrands=1;
  END;
  IF @EditSettings=1 OR (@Version IS NULL AND @Active=1 AND @PartyRole='CUSTOMER')
  BEGIN
    IF @Version IS NULL OR @AllBrands<>@CurrentAllBrands
     OR EXISTS(SELECT ID FROM @Roles EXCEPT SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR'))
     OR EXISTS(SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR') EXCEPT SELECT ID FROM @Roles)
     OR EXISTS(SELECT ID FROM @Brands EXCEPT SELECT PartyBrandID FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID)
     OR EXISTS(SELECT PartyBrandID FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID EXCEPT SELECT ID FROM @Brands)
    SET @Change=1;
    IF @CategoryIDs IS NOT NULL AND (EXISTS(SELECT ID FROM @Categories EXCEPT SELECT ProductCategoryID FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID)
      OR EXISTS(SELECT ProductCategoryID FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID EXCEPT SELECT ID FROM @Categories)) SET @Change=1;
    IF @Change=1 AND @CanEdit=0 AND @Initial=0 AND NOT (@Version IS NULL AND @PartyRole='CUSTOMER' AND @Active=1 AND @CanToggle=1)
      THROW 51300,N'مجوز ویرایش دسترسی سفارش‌گیری لازم است.',1;
  END;
  IF @Active=1 OR @Change=1
  BEGIN
    IF @PartyRole IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND IsActive=1 AND CooperationEndedAt IS NULL)
      OR NOT EXISTS(SELECT 1 FROM dbo.CrmPersons WITH(HOLDLOCK) WHERE PersonID=@Person AND IsActive=1 AND CooperationEndedAt IS NULL)
      THROW 51301,N'فرد و طرف‌حساب تجاری باید فعال باشند.',1;
    IF @Active=1 AND EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess WITH(UPDLOCK,HOLDLOCK) WHERE PersonID=@Person AND IsActive=1 AND RelationID<>@RelationID)
      THROW 51303,N'ابتدا دسترسی عملیاتی این فرد را در طرف‌حساب قبلی غیرفعال کنید.',1;
    IF NOT EXISTS(SELECT 1 FROM @Roles) OR EXISTS(SELECT 1 FROM @Roles x LEFT JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=x.ID AND r.IsActive=1
      WHERE r.Code IS NULL OR NOT ((@PartyRole IN('SUPPLIER','SALES_AGENT') AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR')) OR (@PartyRole IN('SALES_AGENT','CUSTOMER') AND r.Code=N'PURCHASE_OPERATOR')))
      THROW 51304,N'نقش عملیاتی با نقش تجاری طرف‌حساب سازگار نیست.',1;
    IF (@AllBrands=1 AND EXISTS(SELECT 1 FROM @Brands)) OR (@AllBrands=0 AND NOT EXISTS(SELECT 1 FROM @Brands))
      OR EXISTS(SELECT 1 FROM @Brands x LEFT JOIN dbo.CrmPartyBrands pb WITH(HOLDLOCK) ON pb.PartyBrandID=x.ID AND pb.PartyID=@Party AND pb.IsActive=1 AND pb.CommercialRelationship=@PartyRole
       LEFT JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID AND b.IsActive=1 WHERE b.BrandID IS NULL)
      THROW 51305,N'برند انتخاب‌شده به ارتباط تجاری معتبر همین طرف‌حساب تعلق ندارد.',1;
  END;
  IF @Version IS NULL AND (@Active=1 OR @Change=1)
    INSERT dbo.CrmCommercialOperatorAccess(RelationID,PersonID,IsActive,AllBrands,CreatedBy,CreatedAt,UpdatedBy,UpdatedAt)
      VALUES(@RelationID,@Person,@Active,@AllBrands,@Actor,SYSDATETIME(),@Actor,SYSDATETIME());
  ELSE IF @Version IS NOT NULL AND (@Active<>@CurrentActive OR @Change=1)
    UPDATE dbo.CrmCommercialOperatorAccess SET IsActive=@Active,AllBrands=CASE WHEN @Change=1 THEN @AllBrands ELSE AllBrands END,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE RelationID=@RelationID;
  IF @Change=1
  BEGIN
    DELETE rr FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID
      WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR') AND NOT EXISTS(SELECT 1 FROM @Roles x WHERE x.ID=rr.RoleID);
    INSERT dbo.CrmPartyPersonRelationRoles(RelationID,RoleID,UserID_InsertFirst) SELECT @RelationID,x.ID,@Actor FROM @Roles x
      WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(UPDLOCK,HOLDLOCK) WHERE rr.RelationID=@RelationID AND rr.RoleID=x.ID);
    DELETE FROM dbo.CrmCommercialOperatorBrands WHERE RelationID=@RelationID;
    INSERT dbo.CrmCommercialOperatorBrands(RelationID,PartyBrandID) SELECT @RelationID,ID FROM @Brands;
  END;
  IF @CategoryIDs IS NOT NULL AND @Change=1
  BEGIN
    DELETE FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=@RelationID;
    INSERT dbo.CrmCommercialOperatorAllowedCategories(RelationID,ProductCategoryID) SELECT @RelationID,ID FROM @Categories;
  END;
  SELECT @Version=AccessVersion FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=@RelationID;
  IF @Own=1 COMMIT;
  SELECT @RelationID RelationID,CONVERT(varchar(18),@Version,1) AccessVersion;
 END TRY BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
  ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorOperatorAccess;
  THROW;
 END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialOperatorAccess @Actor int,@RelationID int,@OperationContext bit=0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @CanView bit=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')),1,0);
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR (@CanView=0 AND (ISNULL(@OperationContext,0)=0 OR NOT EXISTS(
        SELECT 1 FROM (VALUES(N'VISITOR_ACCOUNT_CREATE'),(N'VISITOR_ACCOUNT_EDIT_ACCESS'),(N'VISITOR_ACCOUNT_TOGGLE_ACCESS'),(N'VISITOR_ACCOUNT_RESET_PASSWORD')) p(Code)
        CROSS APPLY dbo.fn_UserHasPermission(@Actor,p.Code))))
        THROW 51300,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;

    DECLARE @CanScope bit=IIF(@CanView=1 OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS'))
      OR EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
      OR (EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')) AND NOT EXISTS(SELECT 1 FROM dbo.Users u JOIN dbo.CrmPartyPersonRelations rel ON rel.PersonID=u.CrmPersonID WHERE rel.RelationID=@RelationID)),1,0);
    SELECT rel.RelationID,p.CommercialRole,
           CONVERT(bit,CASE WHEN rel.IsActive=1 AND p.IsActive=1 AND p.CooperationEndedAt IS NULL AND person.IsActive=1 AND person.CooperationEndedAt IS NULL THEN 1 ELSE 0 END) AS RelationReady,ISNULL(cfg.IsActive,0) AS IsActive,ISNULL(cfg.AllBrands,1) AS AllBrands,
           CONVERT(varchar(18),CONVERT(binary(8),cfg.AccessVersion),1) AS AccessVersion,
           CONVERT(bit,CASE WHEN EXISTS (SELECT 1 FROM dbo.CrmCommercialOperatorAccess other
              WHERE other.PersonID=rel.PersonID AND other.RelationID<>rel.RelationID AND other.IsActive=1)
                THEN 1 ELSE 0 END) AS ActiveElsewhere,
           CASE WHEN @CanScope=1 AND p.CommercialRole='SALES_AGENT' THEN (SELECT ProductCategoryID AS id FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=rel.RelationID ORDER BY ProductCategoryID FOR JSON PATH) END OperatorCategories,
           CASE WHEN @CanScope=1 AND p.CommercialRole='SALES_AGENT' THEN (SELECT ProductCategoryID AS id FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=p.PartyID ORDER BY ProductCategoryID FOR JSON PATH) END AgentCategories,
           CASE WHEN @CanScope=1 AND p.CommercialRole='SALES_AGENT' THEN (SELECT c.ProductCategoryID,c.ParentCategoryID,c.Code,c.DisplayName,c.SortOrder,c.IsActive,
               CONVERT(bit,CASE WHEN c.IsActive=1 AND (NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=p.PartyID)
                  OR EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(c.ProductCategoryID) a JOIN dbo.CrmCommercialAgentAllowedCategories x ON x.PartyID=p.PartyID AND x.ProductCategoryID=a.ProductCategoryID)) THEN 1 ELSE 0 END) AgentAllowed
               FROM dbo.CrmProductCategories c ORDER BY c.SortOrder,c.ProductCategoryID FOR JSON PATH) END CategoryOptions
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmPersons person ON person.PersonID=rel.PersonID
    LEFT JOIN dbo.CrmCommercialOperatorAccess cfg ON cfg.RelationID=rel.RelationID
    WHERE rel.RelationID=@RelationID;

    SELECT r.ContactRoleID,r.DisplayName,r.Code,
           CONVERT(bit,CASE WHEN rr.RelationRoleID IS NULL THEN 0 ELSE 1 END) AS Selected
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmContactRoles r ON r.IsActive=1 AND (
        (p.CommercialRole IN ('SUPPLIER','SALES_AGENT') AND r.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR'))
        OR (p.CommercialRole IN ('SALES_AGENT','CUSTOMER') AND r.Code=N'PURCHASE_OPERATOR'))
    LEFT JOIN dbo.CrmPartyPersonRelationRoles rr ON rr.RelationID=rel.RelationID AND rr.RoleID=r.ContactRoleID
    WHERE rel.RelationID=@RelationID AND @CanScope=1 ORDER BY r.SortOrder,r.ContactRoleID;

    SELECT pb.PartyBrandID,b.Name AS BrandName,
           CONVERT(bit,CASE WHEN selected.PartyBrandID IS NULL THEN 0 ELSE 1 END) AS Selected
    FROM dbo.CrmPartyPersonRelations rel JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
    JOIN dbo.CrmPartyBrands pb ON pb.PartyID=p.PartyID AND pb.IsActive=1 AND pb.CommercialRelationship=p.CommercialRole
    JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    LEFT JOIN dbo.CrmCommercialOperatorBrands selected ON selected.RelationID=rel.RelationID AND selected.PartyBrandID=pb.PartyBrandID
    WHERE rel.RelationID=@RelationID AND @CanScope=1 ORDER BY b.Name,pb.PartyBrandID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialUserAccount
    @Actor int,@RelationID int,@ExpectedUserID int=NULL,@UserName nvarchar(100)=NULL,
    @PasswordHash nvarchar(255)=NULL,@Active bit,@AllBrands bit=1,
    @RoleIDs nvarchar(max)=N'[]',@PartyBrandIDs nvarchar(max)=N'[]',@ExpectedVersion varchar(18)=NULL,
    @EditSettings bit=NULL,@CustomerRule nvarchar(max)=NULL,@CategoryIDs nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;


    DECLARE @Own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @Own=1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION VisitorAccount;
        DECLARE @Person int,@PartyID int,@PartyRole varchar(11),@UserID int,@Lock int,@Resource nvarchar(255),@New bit=0,@CanCreate bit=0,@CanEdit bit=0,@CanToggle bit=0;
        SELECT @Person=PersonID FROM dbo.CrmPartyPersonRelations WHERE RelationID=@RelationID;
        IF @Person IS NULL THROW 51702,N'فرد مرتبط یافت نشد.',1;

        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51703,N'حساب هم‌زمان در حال ویرایش است.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) THROW 51701,N'مجوز مدیریت حساب لازم است.',1;
        SET @CanCreate=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')),1,0);
        SET @CanEdit=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')),1,0);
        SET @CanToggle=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS')),1,0);
        SET @Resource=CONCAT(N'Raga360:visitor-operator:',@Person);
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
        IF @Lock<0 THROW 51703,N'حساب هم‌زمان در حال ویرایش است.',1;

        SELECT @PartyRole=p.CommercialRole,@PartyID=rel.PartyID
        FROM dbo.CrmPartyPersonRelations rel WITH(UPDLOCK,HOLDLOCK)
        JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID
        WHERE rel.RelationID=@RelationID AND rel.PersonID=@Person;
        IF @PartyRole IS NULL OR @PartyRole NOT IN ('CUSTOMER','SUPPLIER','SALES_AGENT')
            THROW 51702,N'نقش تجاری طرف‌حساب برای این عملیات معتبر نیست.',1;

        SELECT @UserID=UserID FROM dbo.Users WITH(UPDLOCK,HOLDLOCK) WHERE CrmPersonID=@Person AND CrmPartyID IS NULL;
        IF ISNULL(@UserID,0)<>ISNULL(@ExpectedUserID,0) THROW 51703,N'حساب تغییر کرده است. اطلاعات را تازه‌سازی کنید.',1;

        SET @New=IIF(@UserID IS NULL,1,0);
        IF @New=1 AND @CanCreate=0 THROW 51701,N'مجوز ایجاد حساب لازم است.',1;
        IF @New=0 AND @CanEdit=0 AND @CanToggle=0 THROW 51701,N'مجوز ویرایش یا تغییر وضعیت حساب لازم است.',1;
        IF @New=1 AND @CanToggle=0
        BEGIN
            IF @CategoryIDs IS NOT NULL THROW 51701,N'مجوز ایجاد تنظیمات گروه لازم است.',1; SET @Active=0; SET @EditSettings=0; SET @CustomerRule=NULL;
            IF EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=@RelationID AND IsActive=1)
                THROW 51701,N'برای تعیین تکلیف دسترسی فعال قبلی، مجوز تغییر وضعیت لازم است.',1;
        END;
        IF @New=1 AND @Active=1 SET @EditSettings=1;
        IF @CustomerRule IS NOT NULL
        BEGIN
            IF @PartyRole NOT IN ('SUPPLIER','SALES_AGENT') OR ISNULL(ISJSON(@CustomerRule,OBJECT),0)<>1 THROW 51702,N'قانون مشتریان نامعتبر است.',1;
            IF @CanEdit=0 AND NOT (@New=1 AND @CanCreate=1 AND @CanToggle=1 AND @Active=1) THROW 51701,N'مجوز ویرایش مشتریان لازم است.',1;
            DECLARE @RuleMode varchar(10)=JSON_VALUE(@CustomerRule,'$.mode'),@RuleTypes nvarchar(max)=COALESCE(JSON_QUERY(@CustomerRule,'$.types'),N'[]'),
                @RuleActivities nvarchar(max)=COALESCE(JSON_QUERY(@CustomerRule,'$.activities'),N'[]'),@RuleCustomers nvarchar(max)=COALESCE(JSON_QUERY(@CustomerRule,'$.customers'),N'[]'),
                @RuleBrand int=TRY_CONVERT(int,JSON_VALUE(@CustomerRule,'$.brand'));
            DECLARE @RuleBrands table(BrandID int PRIMARY KEY);
            IF EXISTS(SELECT 1 FROM OPENJSON(@CustomerRule,'$.brands') WHERE type<>2 OR ISNULL(TRY_CONVERT(int,value),0)<=0) THROW 51702,N'برند قانون نامعتبر است.',1;
            INSERT @RuleBrands SELECT DISTINCT CONVERT(int,value) FROM OPENJSON(@CustomerRule,'$.brands');
            IF EXISTS(SELECT 1 FROM @RuleBrands) AND @RuleBrand IS NOT NULL THROW 51702,N'برند قانون نامعتبر است.',1;
            IF NOT EXISTS(SELECT 1 FROM @RuleBrands)
                EXEC dbo.sp_Crm_SaveOrderCustomerRule @Actor=@Actor,@PersonID=@Person,@PartyID=@PartyID,@BrandID=@RuleBrand,@Mode=@RuleMode,@Types=@RuleTypes,@Activities=@RuleActivities,@Active=1,@Action='SAVE',@Customers=@RuleCustomers;
            ELSE
            BEGIN
                WHILE EXISTS(SELECT 1 FROM @RuleBrands)
                BEGIN
                    SELECT @RuleBrand=MIN(BrandID) FROM @RuleBrands;
                    EXEC dbo.sp_Crm_SaveOrderCustomerRule @Actor=@Actor,@PersonID=@Person,@PartyID=@PartyID,@BrandID=@RuleBrand,@Mode=@RuleMode,@Types=@RuleTypes,@Activities=@RuleActivities,@Active=1,@Action='SAVE',@Customers=@RuleCustomers;
                    DELETE FROM @RuleBrands WHERE BrandID=@RuleBrand;
                END;
            END;
        END;
        -- Check and save the operational scope before inserting the account, so the SQL procedure can distinguish initial creation from editing.
        EXEC dbo.sp_Crm_SaveCommercialOperatorAccess @Actor=@Actor,@RelationID=@RelationID,
            @Active=@Active,@AllBrands=@AllBrands,@RoleIDs=@RoleIDs,@PartyBrandIDs=@PartyBrandIDs,
            @ExpectedVersion=@ExpectedVersion,@EditSettings=@EditSettings,@CategoryIDs=@CategoryIDs;
        IF @UserID IS NULL
        BEGIN
            IF NULLIF(LTRIM(RTRIM(@UserName)),N'') IS NULL OR NULLIF(@PasswordHash,N'') IS NULL
                THROW 51702,N'نام کاربری و رمز عبور را وارد کنید.',1;
            IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations rel
                JOIN dbo.CrmPersons person ON person.PersonID=rel.PersonID AND person.IsActive=1 AND person.CooperationEndedAt IS NULL
                JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
                WHERE rel.RelationID=@RelationID AND rel.IsActive=1)
                THROW 51702,N'فرد، طرف‌حساب و رابطه باید فعال باشند.',1;
            DECLARE @FirstName nvarchar(100),@LastName nvarchar(100);
            SELECT @FirstName=FirstName,@LastName=LastName FROM dbo.CrmPersons WHERE PersonID=@Person;
            DECLARE @Created table(Success int, Message nvarchar(500), UserID int, UserCode int);
            INSERT @Created EXEC dbo.sp_InsertUser @UserName=@UserName,@PasswordHash=@PasswordHash,
                @FirstName=@FirstName,@LastName=@LastName,@CreateUser=@Actor;
            SELECT @UserID=UserID FROM @Created WHERE Success=1;
            IF @UserID IS NULL THROW 51702,N'نام کاربری قابل ثبت نیست.',1;
            DECLARE @Linked table(Success int, Message nvarchar(500));
            INSERT @Linked EXEC dbo.sp_SetUserCrmLink @UserID=@UserID,@UserType=N'PERSON',@CrmPersonID=@Person,@ModifyUser=@Actor;
            IF NOT EXISTS(SELECT 1 FROM @Linked WHERE Success=1)
                THROW 51703,N'اتصال حساب به فرد انجام نشد.',1;
        END;

        IF @Active=1 AND NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'VISITOR_MANAGED_ORDER'))
        BEGIN
            IF @CanToggle=0 THROW 51701,N'مجوز فعال‌سازی حساب لازم است.',1;
            DECLARE @Role int;
            SELECT @Role=r.RoleID FROM dbo.Roles r
            JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID AND rp.CanAccess=1 AND rp.IsActive=1
            JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID AND p.PermissionCode=N'VISITOR_MANAGED_ORDER' AND p.IsActive=1
            WHERE r.RoleName=N'سفارش‌گیری اقیانوس آبی' AND r.Description=N'RAGA_VISITOR_MANAGED_ACCESS' AND r.IsActive=1;
            IF @Role IS NULL THROW 51702,N'نقش سیستمی سفارش‌گیری در دسترس نیست.',1;
            IF EXISTS (SELECT 1 FROM dbo.RolePermissions WHERE RoleID=@Role AND IsActive=1 AND CanAccess=1
                AND PermissionID NOT IN (SELECT PermissionID FROM dbo.Permissions WHERE PermissionCode=N'VISITOR_MANAGED_ORDER'))
                OR EXISTS (SELECT 1 FROM dbo.RoleMenus WHERE RoleID=@Role AND IsActive=1 AND CanView=1)
                THROW 51702,N'نقش اختصاصی سفارش‌گیری مجوزهای دیگری دارد.',1;
            EXEC dbo.sp_InsertUserRole @UserID=@UserID,@RoleID=@Role,@CreateUser=@Actor;
            IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'VISITOR_MANAGED_ORDER'))
                THROW 51703,N'اختصاص مجوز سفارش‌گیری انجام نشد.',1;
        END;

        IF @Own=1 COMMIT;
    END TRY
    BEGIN CATCH
        IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
        ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorAccount;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER FUNCTION dbo.fn_CrmCommercialSalesProducts(@Actor int)
RETURNS TABLE
AS RETURN
(
    SELECT p.ProductID,p.SupplierPartyID,scope.BrandID,scope.BrandName,scope.SellerPartyID
    FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
    JOIN dbo.CrmPartyBrands supply ON supply.BrandID=scope.BrandID AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'
    JOIN dbo.CrmParties supplier ON supplier.PartyID=supply.PartyID AND supplier.IsActive=1 AND supplier.CooperationEndedAt IS NULL
    JOIN dbo.CommerceProducts p ON p.PartyBrandID=supply.PartyBrandID AND p.SupplierPartyID=supplier.PartyID AND p.IsActive=1
    WHERE (NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=scope.SellerPartyID)
       OR EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(p.ProductCategoryID) a JOIN dbo.CrmCommercialAgentAllowedCategories g ON g.PartyID=scope.SellerPartyID AND g.ProductCategoryID=a.ProductCategoryID))
      AND (NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=scope.RelationID)
       OR EXISTS(SELECT 1 FROM dbo.fn_CrmActiveProductCategoryAncestors(p.ProductCategoryID) a JOIN dbo.CrmCommercialOperatorAllowedCategories g ON g.RelationID=scope.RelationID AND g.ProductCategoryID=a.ProductCategoryID))
);
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorCatalog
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
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,@Party) WHERE @Channel='MARKETER')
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
    IF @Channel='MARKETER'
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
    CROSS APPLY dbo.fn_VisitorOperatorProducts(@Actor,@Channel,eligible.BrandID,@Party) authorized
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

    SELECT DISTINCT p.ProductCategoryID,p.BrandID
    INTO #VisitorBrandLeaves
    FROM #VisitorProducts p
    JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID AND c.IsActive=1
    WHERE @CustomerFirst=1 AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmProductCategories child WHERE child.ParentCategoryID=c.ProductCategoryID
    );

    DECLARE @LeafFilters table(CategoryID int PRIMARY KEY);
    INSERT @LeafFilters
    SELECT DISTINCT leaf.ProductCategoryID
    FROM #VisitorBrandLeaves leaf JOIN OPENJSON(@Categories) choice
        ON leaf.ProductCategoryID=TRY_CONVERT(int,choice.value)
    WHERE NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
       OR leaf.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands));

    DECLARE @Today date=CONVERT(date,SYSDATETIME());
    SELECT p.ProductID,p.ProductCode,p.Name,p.ShortName,p.BrandID INTO #VisitorMatches
    FROM #VisitorProducts p
    WHERE (NULLIF(@Search,N'') IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ShortName)>0
        OR CHARINDEX(@Search,p.ProductCode)>0 OR (@CustomerFirst=0 AND CHARINDEX(@Search,p.Barcode)>0))
    AND ((@Brands IS NULL AND (@Brand IS NULL OR p.BrandID=@Brand)) OR (@Brands IS NOT NULL AND (
        NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
        OR p.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))))
    AND ((@CustomerFirst=1 AND (NOT EXISTS(SELECT 1 FROM @LeafFilters)
        OR p.ProductCategoryID IN(SELECT CategoryID FROM @LeafFilters)))
        OR (@CustomerFirst=0 AND (
            (@Categories IS NULL AND (@Category IS NULL OR EXISTS(
                SELECT 1 FROM #VisitorCategories c WHERE c.Leaf=p.ProductCategoryID AND c.Ancestor=@Category)))
            OR (@Categories IS NOT NULL AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Categories))
                OR EXISTS(SELECT 1 FROM #VisitorCategories c JOIN OPENJSON(@Categories) selected
                    ON c.Ancestor=TRY_CONVERT(int,selected.value) WHERE c.Leaf=p.ProductCategoryID))))))
    AND (@Offer IS NULL
        OR (@Offer='GIFT' AND EXISTS(
            SELECT 1 FROM dbo.CommerceGiftRules r JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
            JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,p.ProductID) AND g.IsActive=1
            WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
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
        WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
            AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
        ORDER BY d.DocumentID DESC) price
    ORDER BY p.Name,p.ProductID;

    SELECT l.ProductID,l.PackagingTypeID,u.Name
    FROM #VisitorPage p JOIN dbo.CommerceProductPackagingLevels l ON l.ProductID=p.ProductID AND l.CanOrder=1
    JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 ORDER BY l.ProductID,l.Position;

    SELECT c.ProductCategoryID,c.ParentCategoryID,c.DisplayName FROM dbo.CrmProductCategories c
    WHERE (@CustomerFirst=0 AND EXISTS(SELECT 1 FROM #VisitorCategories v WHERE v.Ancestor=c.ProductCategoryID))
       OR (@CustomerFirst=1 AND EXISTS(SELECT 1 FROM #VisitorBrandLeaves leaf
          WHERE leaf.ProductCategoryID=c.ProductCategoryID AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Brands))
            OR leaf.BrandID IN(SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Brands)))))
    ORDER BY c.SortOrder,c.DisplayName,c.ProductCategoryID;

    SELECT e.BrandID,e.Name FROM @EligibleBrands e WHERE EXISTS(SELECT 1 FROM #VisitorProducts p WHERE p.BrandID=e.BrandID) ORDER BY e.Name,e.BrandID;

    IF @CustomerFirst=1
        SELECT leaf.ProductCategoryID,leaf.BrandID,c.DisplayName
        FROM #VisitorBrandLeaves leaf JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=leaf.ProductCategoryID
        ORDER BY c.SortOrder,c.DisplayName,leaf.ProductCategoryID,leaf.BrandID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceMarketerCheckoutOptions
 @Actor int,@BrandID int=NULL,@CustomerSearch nvarchar(150)=NULL,@ProductSearch nvarchar(150)=NULL,@CustomerPartyID int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Scope table(PartyBrandID int PRIMARY KEY,BrandID int,SupplierPartyID int,BrandName nvarchar(200));
 INSERT @Scope SELECT PartyBrandID,BrandID,SellerPartyID,BrandName FROM dbo.fn_CrmCommercialSalesBrands(@Actor);
 IF @BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM @Scope WHERE BrandID=@BrandID)
  THROW 51335,'A brand is outside the order entry scope.',1;

 SELECT DISTINCT scope.BrandID,scope.BrandName FROM @Scope scope
 WHERE EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesProducts(@Actor) p WHERE p.BrandID=scope.BrandID
    AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1 WHERE l.ProductID=p.ProductID AND l.CanOrder=1)
    AND (@CustomerPartyID IS NULL OR (EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,p.BrandID,@CustomerPartyID))
    AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@CustomerPartyID,p.ProductID)))))
 ORDER BY scope.BrandName,scope.BrandID;
 EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@BrandID,@Search=@CustomerSearch,@RequireSupplierScope=1;

 DECLARE @Products table(ProductID int PRIMARY KEY,ProductCode nvarchar(100),Name nvarchar(250),BrandName nvarchar(200));
 INSERT @Products SELECT TOP(50) p.ProductID,p.ProductCode,p.Name,s.BrandName
 FROM dbo.CommerceProducts p JOIN dbo.fn_CrmCommercialSalesProducts(@Actor) s ON s.ProductID=p.ProductID
 WHERE p.IsActive=1 AND (@BrandID IS NULL OR s.BrandID=@BrandID)
 AND (@CustomerPartyID IS NULL OR (EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,s.BrandID,@CustomerPartyID))
     AND EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@CustomerPartyID,p.ProductID))))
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
  IF @OwnParty IS NULL
   SELECT @OwnParty=PartyID FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1;
  IF @OwnParty IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@OwnParty)
   THROW 51330,'Checkout requires the account linked to the signed-in user.',1;
  SET @PartyID=@OwnParty;
 END
 ELSE IF @Channel='PURCHASE'
 BEGIN
  DECLARE @Buyer int;
  SELECT @Buyer=MIN(BuyerPartyID) FROM dbo.fn_VisitorPurchaseBrands(@Actor);
  IF @Buyer IS NULL OR (@PartyID IS NOT NULL AND @PartyID<>@Buyer)
   THROW 51330,'Checkout requires the authorized representative account.',1;
  SET @PartyID=@Buyer;
 END
 ELSE IF @Channel<>'MARKETER' OR @Channel IS NULL OR @Person IS NULL
  THROW 51330,'Checkout requires an authorized CRM person.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@PartyID AND IsActive=1 AND CooperationEndedAt IS NULL)
  THROW 51330,'Customer account is unavailable.',1;
 IF @@TRANCOUNT>0 AND @Channel='MARKETER'
 BEGIN
  -- Lock the same access row as the checkout writer, then the existing seller-brand policy resource.
  DECLARE @CategorySeller int,@CategoryLock int,@CategoryResource nvarchar(255);
  SELECT @CategorySeller=rel.PartyID FROM dbo.Users u
  JOIN dbo.CrmCommercialOperatorAccess cfg WITH(UPDLOCK,HOLDLOCK) ON cfg.PersonID=u.CrmPersonID AND cfg.IsActive=1
  JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=cfg.RelationID AND rel.IsActive=1 WHERE u.UserID=@Actor;
  IF @CategorySeller IS NULL THROW 51330,'The commercial operator is unavailable.',1;
  SET @CategoryResource=CONCAT(N'CrmPartyBrandCategory:',@CategorySeller);
  EXEC @CategoryLock=sys.sp_getapplock @Resource=@CategoryResource,@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @CategoryLock<0 THROW 51335,'Commercial policy is being edited. Recalculate checkout.',1;
 END;
 IF @@TRANCOUNT>0
 BEGIN
  DECLARE @PolicyLock int,@PolicyResource nvarchar(255)=N'CrmCustomerPurchasePolicy:'+CONVERT(nvarchar(20),@PartyID);
  EXEC @PolicyLock=sys.sp_getapplock @Resource=@PolicyResource,@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
  IF @PolicyLock<0 THROW 51335,'Customer purchase policy is being edited. Recalculate checkout.',1;
 END;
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
 JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER')
 JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
 JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID AND s.IsActive=1 AND s.CooperationEndedAt IS NULL
 WHERE x.Quantity>0;
 IF @@TRANCOUNT>0 AND @Channel='MARKETER'
 BEGIN
  DECLARE @LockedSupplyCount int;
  SELECT @LockedSupplyCount=COUNT(*) FROM @Lines l JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID
  JOIN dbo.CrmPartyBrands pb WITH(HOLDLOCK) ON pb.PartyBrandID=p.PartyBrandID AND pb.IsActive=1 AND pb.CommercialRelationship='SUPPLIER';
  IF @LockedSupplyCount<>(SELECT COUNT(*) FROM @Lines) THROW 51335,'A supplier brand relationship has changed.',1;
 END;
 IF (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
  THROW 51331,'A product, brand, supplier, or packaging is unavailable.',1;
 IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCustomerPurchaseProductAllowed(@PartyID,l.ProductID)))
  THROW 51335,'Customer purchase restrictions prohibit a product in the order.',1;
 IF EXISTS(SELECT 1 FROM @Lines GROUP BY BrandID HAVING COUNT(DISTINCT SupplierPartyID)>1)
  THROW 51332,'A brand has multiple suppliers in the cart.',1;

 IF @Channel='MARKETER'
 BEGIN
  IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
      SELECT 1 FROM dbo.fn_CrmCommercialSalesProducts(@Actor) available WHERE available.ProductID=l.ProductID
          AND available.BrandID=l.BrandID AND available.SupplierPartyID=l.SupplierPartyID))
   THROW 51335,'A brand or supplier is outside the order entry scope.',1;
  IF EXISTS (SELECT 1 FROM (SELECT DISTINCT BrandID FROM @Lines) requested
      WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,requested.BrandID,@PartyID)))
   THROW 51330,'The customer is outside the commercial seller scope for a brand.',1;
 END;

 IF @Channel='PURCHASE' AND EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS(
  SELECT 1 FROM dbo.fn_VisitorOperatorProducts(@Actor,'PURCHASE',l.BrandID,@PartyID) p WHERE p.ProductID=l.ProductID))
  THROW 51335,'A brand or supplier is outside the purchase scope.',1;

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
  CASE WHEN @Channel='MARKETER' THEN (SELECT MIN(SellerPartyID) FROM dbo.fn_CrmCommercialSalesBrands(@Actor) WHERE BrandID=q.BrandID) END AS OperationalSellerPartyID,
  CASE WHEN @Channel='MARKETER' THEN actor.PersonID ELSE p.PersonID END AS MarketerPersonID,
  COALESCE(NULLIF(TRIM(CASE WHEN @Channel='MARKETER' THEN CONCAT(actor.FirstName,N' ',actor.LastName)
      ELSE CONCAT(p.FirstName,N' ',p.LastName) END),N''),q.SupplierName) AS ResponsibleName
 FROM (SELECT DISTINCT BrandID,BrandName,SupplierPartyID,SupplierName FROM @Lines) q
 LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=@PartyID AND m.BrandID=q.BrandID AND m.IsActive=1
 LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 LEFT JOIN dbo.CrmPersons actor ON actor.PersonID=@Person AND @Channel='MARKETER'
 ORDER BY q.BrandName,q.BrandID;
 SELECT LineID,BrandID,Position,ProductID,UnitID,Quantity,ProductName,UnitName FROM @Lines ORDER BY LineID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceCheckoutReceipt @Actor int,@RequestID uniqueidentifier,@WithState bit=0
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Submission bigint,@Channel varchar(8),@Customer int,@Seller int,@InputHash char(64),@State varchar(8)='MISSING';
 SELECT @Submission=SubmissionID,@Channel=Channel,@Customer=CustomerPartyID,@Seller=OperationalSellerPartyID,@InputHash=InputHash
 FROM dbo.CommerceCheckoutSubmissions s
 WHERE s.ActorUserID=@Actor AND s.RequestID=@RequestID
 AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0);
 IF @Submission IS NOT NULL SET @State='FOUND';
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) SET @State='DENIED';
 IF @Channel='SHOP' AND EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND CrmPartyID IS NULL)
  AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1 AND PartyID=@Customer)
 BEGIN SET @Submission=NULL; SET @State='DENIED'; END;
 DECLARE @ReceiptOrders table (OrderID bigint PRIMARY KEY,BrandID int,SupplierPartyID int,ResponsibleName nvarchar(500),
   BrandName nvarchar(200),SupplierName nvarchar(500),PayableRial decimal(38,0),PricingSnapshot nvarchar(max),
   OperationalSellerPartyID int,OrderStatus varchar(16));
 IF @Submission IS NOT NULL AND @State='FOUND'
  INSERT @ReceiptOrders SELECT OrderID,BrandID,SupplierPartyID,ResponsibleName,BrandName,SupplierName,PayableRial,
      PricingSnapshot,OperationalSellerPartyID,OrderStatus
  FROM dbo.CommerceOrders WITH (FORCESEEK)
  WHERE SubmissionID=@Submission;
 IF @Submission IS NOT NULL AND @Channel IN ('MARKETER','PURCHASE')
 BEGIN
 IF EXISTS (
    SELECT 1 FROM @ReceiptOrders o
    OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') v
    CROSS APPLY (SELECT COALESCE(TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID')),o.BrandID) BrandID,
        COALESCE(TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.SupplierPartyID')),o.SupplierPartyID) SupplierID) b
    WHERE (
       (@Channel='MARKETER' AND NOT EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
         WHERE scope.SellerPartyID=COALESCE(o.OperationalSellerPartyID,@Seller) AND scope.BrandID=b.BrandID))
       OR (@Channel='PURCHASE' AND NOT EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
         WHERE scope.BuyerPartyID=@Customer AND scope.BrandID=b.BrandID AND scope.SupplierPartyID=b.SupplierID))
    )
 ) BEGIN SET @Submission=NULL; SET @State='DENIED'; END;
 END;
 IF @WithState=1
  SELECT @State AS ReceiptState,CASE WHEN @State='FOUND' THEN @Submission END AS SubmissionID,
    CASE WHEN @State='FOUND' THEN @InputHash END AS InputHash,
    CASE WHEN @State='FOUND' THEN (SELECT COUNT(*) FROM @ReceiptOrders) END AS OrderCount;
 SELECT @InputHash InputHash,CONVERT(varchar(20),o.OrderID) OrderID,COALESCE(labels.Brands,o.BrandName) BrandName,
   COALESCE(supplierLabels.Suppliers,o.SupplierName) SupplierName,o.ResponsibleName,
   COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),seller.TradeName,seller.OfficialName,o.SupplierName) OperationalSellerName,
   CONVERT(varchar(38),o.PayableRial) PayableRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial') GrossRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial') LineDiscountRial,
   JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial') OrderDiscountRial,
   (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount,
   (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='GIFT') GiftLineCount,
   gifts.Names AS GiftSummary,
   CASE WHEN @Channel='PURCHASE' THEN COALESCE(o.OrderStatus,'CONFIRMED') ELSE ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') END AS Status
 FROM @ReceiptOrders o
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=COALESCE(o.OperationalSellerPartyID,@Seller)
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),names.SupplierName),N'، ') WITHIN GROUP (ORDER BY names.SupplierName) Suppliers
   FROM (SELECT DISTINCT NULLIF(LTRIM(RTRIM(JSON_VALUE(seg.value,'$.group.SupplierName'))),N'') SupplierName
     FROM OPENJSON(CASE WHEN ISJSON(o.PricingSnapshot)=1 THEN o.PricingSnapshot ELSE N'{}' END,'$.segments') seg
     UNION SELECT NULLIF(LTRIM(RTRIM(o.SupplierName)),N'')) names) supplierLabels
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),JSON_VALUE(j.value,'$.group.BrandName')),N'، ')
    WITHIN GROUP (ORDER BY CONVERT(int,j.[key])) Brands FROM OPENJSON(o.PricingSnapshot,'$.segments') j) labels
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),CONCAT(a.Quantity,N' ',a.UnitName,N' ',a.ProductName)),N'، ') Names
    FROM OPENJSON(COALESCE(JSON_QUERY(o.PricingSnapshot,'$.segments'),N'['+o.PricingSnapshot+N']')) seg
    CROSS APPLY OPENJSON(seg.value,'$.awards') WITH (
        Quantity nvarchar(38) '$.GiftQuantity',UnitName nvarchar(200) '$.GiftUnit',
        ProductName nvarchar(200) '$.GiftProductName') a) gifts
 WHERE @State='FOUND'
 ORDER BY o.OrderID;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders
    @Actor int, @Mode varchar(8), @Channel varchar(8)=NULL,
    @Search nvarchar(150)=NULL, @FromDate date=NULL, @ThroughDate date=NULL,
    @Page int=1, @Size int=100, @OrderIDs nvarchar(max)=NULL, @Status varchar(16)=NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @Mode='IDENTITY'
    BEGIN
        SELECT PartyID,OfficialName,TradeName FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1;
        RETURN;
    END;

    IF @Mode='GALLERY'
    BEGIN
        DECLARE @Gallery int=(SELECT PartyID FROM dbo.fn_VisitorCustomerScope(@Actor) WHERE Managed=1);
        IF @Gallery IS NULL THROW 51330,'An active gallery purchasing account is required.',1;
        IF @Page NOT BETWEEN 1 AND 1000000 OR @Size NOT BETWEEN 1 AND 100
            OR (@OrderIDs IS NOT NULL AND ISNULL(ISJSON(@OrderIDs,ARRAY),0)<>1)
            OR (SELECT COUNT(*) FROM OPENJSON(@OrderIDs))>100
            THROW 51293,'Invalid gallery history filters.',1;

        DECLARE @GallerySearch nvarchar(150)=NULLIF(LTRIM(RTRIM(@Search)),N'');
        DECLARE @GalleryOrder nvarchar(150)=TRANSLATE(@GallerySearch,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
        SELECT o.OrderID,s.ActorUserID
        INTO #GalleryOrders
        FROM dbo.CommerceOrders o JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        LEFT JOIN dbo.Users u ON u.UserID=s.ActorUserID
        WHERE s.CustomerPartyID=@Gallery
          AND (@OrderIDs IS NULL OR EXISTS(SELECT 1 FROM OPENJSON(@OrderIDs) WHERE TRY_CONVERT(bigint,value)=o.OrderID))
          AND (@FromDate IS NULL OR s.CreatedAt>=@FromDate)
          AND (@ThroughDate IS NULL OR CONVERT(date,s.CreatedAt)<=@ThroughDate)
          AND (@Status IS NULL OR ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING')=@Status)
          AND (@GallerySearch IS NULL OR CHARINDEX(@GalleryOrder,CONVERT(varchar(20),o.OrderID))>0
                OR CHARINDEX(@GallerySearch,o.BrandName)>0
                OR CHARINDEX(@GallerySearch,CONCAT(u.FirstName,N' ',u.LastName))>0
                OR CHARINDEX(@GallerySearch,u.UserName)>0);

        SELECT COUNT(*) AS Total FROM #GalleryOrders;
        ;WITH PageOrders AS (
            SELECT OrderID,ActorUserID FROM #GalleryOrders ORDER BY OrderID DESC
            OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY
        )
        SELECT CONVERT(varchar(20),o.OrderID) AS OrderID,o.BrandName,COALESCE(supplierLabels.Suppliers,o.SupplierName) SupplierName,o.ResponsibleName,
            CONVERT(varchar(38),o.PayableRial) AS PayableRial,s.CreatedAt,s.Payment,s.Notes,o.PricingSnapshot,
            COALESCE(NULLIF(COALESCE(c.TradeName,N''),N''),c.OfficialName) AS CustomerName,
            CONVERT(varchar(20),s.CustomerPartyID) AS CustomerCode,
            COALESCE(NULLIF(LTRIM(RTRIM(CONCAT(u.FirstName,N' ',u.LastName))),N''),u.UserName) AS RegisteredByName,
            (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') AS ItemCount,
            ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') AS Status
        FROM PageOrders p JOIN dbo.CommerceOrders o ON o.OrderID=p.OrderID
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        LEFT JOIN dbo.Users u ON u.UserID=p.ActorUserID
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),names.SupplierName),N'، ') WITHIN GROUP (ORDER BY names.SupplierName) Suppliers
   FROM (SELECT DISTINCT NULLIF(LTRIM(RTRIM(JSON_VALUE(seg.value,'$.group.SupplierName'))),N'') SupplierName
     FROM OPENJSON(CASE WHEN ISJSON(o.PricingSnapshot)=1 THEN o.PricingSnapshot ELSE N'{}' END,'$.segments') seg
     UNION SELECT NULLIF(LTRIM(RTRIM(o.SupplierName)),N'')) names) supplierLabels
        ORDER BY o.OrderID DESC;
        RETURN;
    END;

    IF @Mode='MARKETER'
    BEGIN
        IF @Page IS NULL OR @Page<1 OR @Size IS NULL OR @Size NOT BETWEEN 1 AND 100
           OR (@OrderIDs IS NOT NULL AND ISNULL(ISJSON(@OrderIDs,ARRAY),0)<>1)
           OR (SELECT COUNT(*) FROM OPENJSON(@OrderIDs))>100
           OR (@Status IS NOT NULL AND @Status NOT IN ('PENDING','APPROVED','REJECTED'))
            THROW 51293,'Invalid marketer history filters.',1;

        DECLARE @SearchTerm nvarchar(150)=NULLIF(LTRIM(RTRIM(@Search)),N'');
        DECLARE @SearchCode nvarchar(150)=TRANSLATE(@SearchTerm,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
        SELECT o.OrderID
        INTO #MarketerOrderMatches
        FROM dbo.CommerceOrders o
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        WHERE s.Channel='MARKETER' AND s.ActorUserID=@Actor
          AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1
              AND u.IsLocked=0 AND u.CrmPersonID IS NOT NULL AND u.CrmPartyID IS NULL)
          AND EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
              WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID)
          AND NOT EXISTS (
              SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') v
              WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
                  WHERE scope.SellerPartyID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID)
                    AND scope.BrandID=TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID'))))
          AND (@Status IS NULL OR ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING')=@Status)
          AND (@OrderIDs IS NULL OR EXISTS (SELECT 1 FROM OPENJSON(@OrderIDs) requested
              WHERE TRY_CONVERT(bigint,requested.value)=o.OrderID))
          AND (@FromDate IS NULL OR s.CreatedAt>=@FromDate)
          AND (@ThroughDate IS NULL OR CONVERT(date,s.CreatedAt)<=@ThroughDate)
          AND (@SearchTerm IS NULL OR CHARINDEX(@SearchTerm,c.OfficialName)>0
              OR CHARINDEX(@SearchTerm,c.TradeName)>0 OR CHARINDEX(@SearchTerm,o.BrandName)>0
              OR CHARINDEX(@SearchCode,CONVERT(varchar(20),o.OrderID))>0);

        SELECT COUNT(*) AS Total FROM #MarketerOrderMatches;
        ;WITH PageOrders AS (
            SELECT OrderID FROM #MarketerOrderMatches
            ORDER BY OrderID DESC
            OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY
        )
        SELECT CONVERT(varchar(20),o.OrderID) AS OrderID,o.BrandName,COALESCE(supplierLabels.Suppliers,o.SupplierName) SupplierName,o.ResponsibleName,
            CONVERT(varchar(38),o.PayableRial) AS PayableRial,s.CreatedAt,s.Payment,s.Notes,o.PricingSnapshot,
            COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) AS CustomerName,
            CONVERT(varchar(20),s.CustomerPartyID) AS CustomerCode,
            COALESCE(NULLIF(seller.TradeName,N''),seller.OfficialName) AS OperationalSellerName,
            (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') AS ItemCount,
            ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') AS Status,
            h.ChangedAt StatusChangedAt,IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason
        FROM PageOrders p
        JOIN dbo.CommerceOrders o ON o.OrderID=p.OrderID
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        LEFT JOIN dbo.CrmParties seller ON seller.PartyID=s.OperationalSellerPartyID
        LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=o.StatusVersion
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),names.SupplierName),N'، ') WITHIN GROUP (ORDER BY names.SupplierName) Suppliers
   FROM (SELECT DISTINCT NULLIF(LTRIM(RTRIM(JSON_VALUE(seg.value,'$.group.SupplierName'))),N'') SupplierName
     FROM OPENJSON(CASE WHEN ISJSON(o.PricingSnapshot)=1 THEN o.PricingSnapshot ELSE N'{}' END,'$.segments') seg
     UNION SELECT NULLIF(LTRIM(RTRIM(o.SupplierName)),N'')) names) supplierLabels
        WHERE s.Channel='MARKETER' AND s.ActorUserID=@Actor
        ORDER BY o.OrderID DESC;
        RETURN;
    END;

    DECLARE @OwnParty int, @Active bit = 0, @CanViewAll bit = 0;
    SELECT @OwnParty = CrmPartyID, @Active = 1
    FROM dbo.Users
    WHERE UserID = @Actor AND IsActive = 1;

    IF @Mode = 'SUPPLIER' AND @Active = 1 AND EXISTS (
        SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND UserType=N'INTERNAL' AND IsLocked=0
    ) AND EXISTS (
        SELECT 1 FROM dbo.fn_UserHasPermission(@Actor, N'COMMERCE_ORDERS_VIEW_ALL')
    )
        SET @CanViewAll = 1;

    SELECT TOP (100)
        CONVERT(varchar(20), o.OrderID) OrderID, o.BrandName, COALESCE(supplierLabels.Suppliers,o.SupplierName) SupplierName, o.ResponsibleName,
        CONVERT(varchar(38), o.PayableRial) PayableRial, s.CreatedAt, s.Payment, s.Notes, o.PricingSnapshot,
        CASE WHEN s.Channel='PURCHASE' THEN COALESCE(o.OrderStatus,'CONFIRMED') ELSE ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING') END Status,h.ChangedAt StatusChangedAt,
        IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason,
        COALESCE(NULLIF(c.TradeName, N''), c.OfficialName) CustomerName
    FROM dbo.CommerceOrders o
    JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID = o.SubmissionID
    JOIN dbo.CrmParties c ON c.PartyID = s.CustomerPartyID
    LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=o.StatusVersion
 OUTER APPLY (SELECT STRING_AGG(CONVERT(nvarchar(max),names.SupplierName),N'، ') WITHIN GROUP (ORDER BY names.SupplierName) Suppliers
   FROM (SELECT DISTINCT NULLIF(LTRIM(RTRIM(JSON_VALUE(seg.value,'$.group.SupplierName'))),N'') SupplierName
     FROM OPENJSON(CASE WHEN ISJSON(o.PricingSnapshot)=1 THEN o.PricingSnapshot ELSE N'{}' END,'$.segments') seg
     UNION SELECT NULLIF(LTRIM(RTRIM(o.SupplierName)),N'')) names) supplierLabels
    WHERE @Active = 1 AND (@Channel IS NULL OR s.Channel=@Channel) AND (
        (@Mode = 'CUSTOMER' AND (
            (s.Channel<>'PURCHASE' AND @OwnParty=s.CustomerPartyID)
            OR (s.Channel='SHOP' AND s.ActorUserID=@Actor)
            OR (s.Channel='MARKETER' AND s.ActorUserID=@Actor AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
                WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID))
            OR (s.Channel='PURCHASE' AND s.ActorUserID=@Actor AND EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
                WHERE scope.BuyerPartyID=s.CustomerPartyID AND scope.BrandID=o.BrandID AND scope.SupplierPartyID=o.SupplierPartyID))
        ))
        OR (@Mode = 'SUPPLIER' AND (@CanViewAll = 1 OR EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
           WHERE scope.SellerPartyID=COALESCE(s.OperationalSellerPartyID,o.SupplierPartyID) AND scope.BrandID=o.BrandID)))
    )
    ORDER BY o.OrderID DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveParty
    @PartyID            INT           = NULL,
    @PartyNature        NVARCHAR(20),
    @OfficialName       NVARCHAR(200),
    @TradeName          NVARCHAR(200) = NULL,
    @RegistrationNumber NVARCHAR(50)  = NULL,
    @EconomicCode       NVARCHAR(50)  = NULL,
    @IdentifierNumber   NVARCHAR(20)  = NULL,
    @IdentifierDate     DATE          = NULL,
    @Description        NVARCHAR(MAX) = NULL,
    @DepartmentID       INT           = NULL,
    @PartyTypeID        INT           = NULL,
    @ActivityID         INT           = NULL,
    @UserID             INT,
    @AllowDuplicateName BIT           = 0, -- پچِ ۱۱۴: ۱ = کاربر هشدارِ نامِ تکراری را دیده و ثبت را تأیید کرده است
    -- پچِ ۱۱۹: قطعِ همکاری — NULL = بدونِ تغییر، ۱ = قطعِ همکاری در @CooperationEndedAt، ۰ = برقراریِ دوبارهٔ همکاری
    @CooperationEnded   BIT           = NULL,
    @CooperationEndedAt DATETIME2(0)  = NULL,
    -- پچِ ۱۲۴: شناسه ۱ و ۲ (متنی، اختیاری) — در فرم برایِ طرف‌حسابِ حقیقی
    @Identifier1        NVARCHAR(100) = NULL,
    @Identifier2        NVARCHAR(100) = NULL,
    @SetCommercialRole bit = 0,
    @CommercialRole varchar(100) = NULL,
    @ExpectedCommercialRole varchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @SetCommercialRole=1 AND (
        NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
        OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES')))
        THROW 51031,N'شما دسترسی لازم برای تغییر نقش تجاری را ندارید.',1;

    IF @SetCommercialRole=1 AND @CommercialRole IS NOT NULL AND (
        @CommercialRole COLLATE Latin1_General_100_BIN2 NOT IN ('SUPPLIER','SALES_AGENT','CUSTOMER')
        OR LEN(@CommercialRole)<>DATALENGTH(@CommercialRole))
    BEGIN SELECT 0 AS Success, N'نقش تجاری نامعتبر است.' AS Message; RETURN; END;

    IF @CooperationEnded = 1 AND @CooperationEndedAt IS NULL
    BEGIN SELECT 0 AS Success, N'تاریخ و ساعتِ قطعِ همکاری الزامی است.' AS Message; RETURN; END

    IF @PartyNature NOT IN (N'INDIVIDUAL', N'LEGAL')
    BEGIN SELECT 0 AS Success, N'ماهیتِ طرف‌حساب نامعتبر است.' AS Message; RETURN; END

    IF NULLIF(LTRIM(RTRIM(@OfficialName)), N'') IS NULL
    BEGIN SELECT 0 AS Success, N'نام الزامی است.' AS Message; RETURN; END

    IF @PartyNature = N'LEGAL' AND NULLIF(LTRIM(RTRIM(@IdentifierNumber)), N'') IS NOT NULL
       AND (LEN(LTRIM(RTRIM(@IdentifierNumber))) <> 11 OR LTRIM(RTRIM(@IdentifierNumber)) COLLATE Latin1_General_BIN LIKE N'%[^0-9]%')
    BEGIN SELECT 0 AS Success, N'شناسهٔ ملی باید دقیقاً ۱۱ رقم باشد.' AS Message; RETURN; END

    -- پچِ ۱۲۳: حقیقی هم می‌تواند کدِ ملی (اختیاری، ۱۰ رقم — بررسی در سرویس) در همین ستون داشته باشد
    SET @IdentifierNumber = NULLIF(LTRIM(RTRIM(@IdentifierNumber)), N'');

    IF @ActivityID IS NOT NULL AND @PartyTypeID IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.CrmActivities WHERE ActivityID = @ActivityID AND PartyTypeID = @PartyTypeID)
    BEGIN SELECT 0 AS Success, N'فعالیتِ انتخاب‌شده متعلق به نوعِ انتخاب‌شده نیست.' AS Message; RETURN; END

    IF @IdentifierNumber IS NOT NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties
        WHERE IdentifierNumber = @IdentifierNumber
          AND (@PartyID IS NULL OR PartyID <> @PartyID)
    )
    BEGIN SELECT 0 AS Success, N'طرف‌حسابی با این شناسه از قبل ثبت شده است.' AS Message; RETURN; END

    -- نامِ تکراری (بینِ همهٔ طرف‌حساب‌ها، فعال و غیرفعال؛ پس از یکسان‌سازی): بدونِ تأییدِ کاربر ثبت نمی‌شود و
    -- هشدار + تعداد و تا ۵ موردِ مشابه برمی‌گردد؛ با @AllowDuplicateName = 1 ثبت/ویرایش انجام می‌شود (پچِ ۱۱۴)
    DECLARE @DupParty NVARCHAR(200), @DupPartyActive BIT;
    SELECT TOP 1 @DupParty = OfficialName, @DupPartyActive = IsActive
    FROM dbo.CrmParties
    WHERE (@PartyID IS NULL OR PartyID <> @PartyID)
      AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)
    ORDER BY IsActive DESC, PartyID;
    IF @DupParty IS NOT NULL AND ISNULL(@AllowDuplicateName, 0) = 0
       /* ویرایش بدونِ تغییرِ نام (مثلاً رکوردی که قبلاً با تأیید ثبت شده) دوباره هشدار نمی‌دهد */
       AND (@PartyID IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)))
    BEGIN
        SELECT 0 AS Success, N'DUPLICATE_NAME' AS ErrorCode,
               N'طرف‌حسابی با نامِ «' + @DupParty + N'» از قبل ثبت شده است' + CASE WHEN @DupPartyActive = 0 THEN N' (غیرفعال)' ELSE N'' END + N'. آیا با همین نام ثبت شود؟' AS Message,
               (SELECT COUNT(*) FROM dbo.CrmParties WHERE (@PartyID IS NULL OR PartyID <> @PartyID) AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName)) AS DuplicateCount,
               (SELECT TOP 5 PartyID AS id, OfficialName AS name, CAST(IsActive AS BIT) AS isActive FROM dbo.CrmParties WHERE (@PartyID IS NULL OR PartyID <> @PartyID) AND dbo.fn_Crm_NormalizeName(OfficialName) = dbo.fn_Crm_NormalizeName(@OfficialName) ORDER BY IsActive DESC, PartyID FOR JSON PATH) AS Duplicates;
        RETURN;
    END

    IF @PartyID IS NULL
    BEGIN
        INSERT INTO dbo.CrmParties (
            PartyNature, OfficialName, TradeName, RegistrationNumber, EconomicCode, IdentifierNumber, IdentifierDate,
            Description, DepartmentID, PartyTypeID, ActivityID, IsActive,
            Date_InsertFirst, UserID_InsertFirst, CooperationEndedAt, Identifier1, Identifier2, CommercialRole
        )
        VALUES (
            @PartyNature, @OfficialName, @TradeName, @RegistrationNumber, @EconomicCode, @IdentifierNumber, @IdentifierDate,
            @Description, @DepartmentID, @PartyTypeID, @ActivityID, 1,
            SYSDATETIME(), @UserID, CASE WHEN @CooperationEnded = 1 THEN @CooperationEndedAt END, NULLIF(LTRIM(RTRIM(@Identifier1)), N''), NULLIF(LTRIM(RTRIM(@Identifier2)), N''), CASE WHEN @SetCommercialRole=1 THEN @CommercialRole END
        );

        SELECT 1 AS Success, N'طرف‌حساب ایجاد شد.' AS Message, CAST(SCOPE_IDENTITY() AS INT) AS PartyID;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID)
        BEGIN SELECT 0 AS Success, N'طرف‌حساب یافت نشد.' AS Message; RETURN; END

        DECLARE @ChangingRole bit=IIF(@SetCommercialRole=1 AND ISNULL(@CommercialRole,'')<>ISNULL(@ExpectedCommercialRole,''),1,0),
                @Own bit=0,@Lock int,@CurrentRole varchar(11),@Found bit=0,@Conflict nvarchar(500),
                @Resource nvarchar(255)=CONCAT(N'CrmPartyBrandCategory:',@PartyID);
        BEGIN TRY
            IF @ChangingRole=1
            BEGIN
                SET @Own=IIF(@@TRANCOUNT=0,1,0);
                IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION PartyCommercialRole;
                EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
                IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
                IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0)
                    OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_MANAGE_PARTIES'))
                    THROW 51031,N'شما دسترسی لازم برای تغییر نقش تجاری را ندارید.',1;
                EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
                IF @Lock<0 THROW 51026,N'سامانه مشغول است؛ دوباره تلاش کنید.',1;
                SELECT @CurrentRole=CommercialRole,@Found=1 FROM dbo.CrmParties WITH(UPDLOCK,HOLDLOCK) WHERE PartyID=@PartyID;
                IF @Found=0 OR ISNULL(@CurrentRole,'')<>ISNULL(@ExpectedCommercialRole,'')
                    SET @Conflict=N'نقش تجاری هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.';
                ELSE IF EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) WHERE pb.PartyID=@PartyID
                    AND pb.CommercialRelationship IS NOT NULL AND (@CommercialRole IS NULL OR pb.CommercialRelationship<>@CommercialRole))
                    SET @Conflict=N'ارتباط تجاری برند، حتی در وضعیت غیرفعال، با نقش جدید سازگار نیست. ابتدا ارتباط برند را به‌صورت مجاز تعیین تکلیف کنید.';
                ELSE IF ISNULL(@CommercialRole,'')<>'SUPPLIER' AND EXISTS(SELECT 1 FROM dbo.CommerceProducts p WITH(HOLDLOCK)
                    WHERE p.SupplierPartyID=@PartyID AND p.IsActive=1)
                    SET @Conflict=N'این طرف‌حساب تأمین‌کننده کالای فعال است؛ نقش تجاری جدید با کالاهای فعال سازگار نیست.';
                ELSE IF (IIF(@CurrentRole IS NULL OR @CurrentRole='CUSTOMER',1,0)<>IIF(@CommercialRole IS NULL OR @CommercialRole='CUSTOMER',1,0))
                    AND EXISTS(SELECT 1 FROM dbo.Users u WITH(HOLDLOCK) WHERE u.CrmPartyID=@PartyID AND u.IsActive=1)
                    SET @Conflict=N'حساب مستقیم فعال این طرف‌حساب با نقش تجاری جدید سازگار نیست. ابتدا وضعیت دسترسی آن را تعیین تکلیف کنید.';
                ELSE IF EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK)
                    JOIN dbo.CrmCommercialOperatorAccess a WITH(HOLDLOCK) ON a.RelationID=rel.RelationID AND a.IsActive=1
                    WHERE rel.PartyID=@PartyID AND rel.IsActive=1 AND (
                        @CommercialRole IS NULL OR IIF(@CurrentRole='CUSTOMER',1,0)<>IIF(@CommercialRole='CUSTOMER',1,0)
                        OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(HOLDLOCK) JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=rr.RoleID
                            WHERE rr.RelationID=rel.RelationID AND r.IsActive=1 AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR'))
                        OR EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WITH(HOLDLOCK) JOIN dbo.CrmContactRoles r WITH(HOLDLOCK) ON r.ContactRoleID=rr.RoleID
                            WHERE rr.RelationID=rel.RelationID AND r.IsActive=1 AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
                              AND NOT ((@CommercialRole IN('SUPPLIER','SALES_AGENT') AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR'))
                                    OR (@CommercialRole IN('CUSTOMER','SALES_AGENT') AND r.Code=N'PURCHASE_OPERATOR')))))
                    SET @Conflict=N'دسترسی سفارش‌گیری فعال یا نقش عملیاتی یکی از افراد مرتبط با نقش جدید ناسازگار است. ابتدا دسترسی ناسازگار را غیرفعال یا اصلاح کنید.';
                ELSE IF ISNULL(@CommercialRole,'') NOT IN('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(HOLDLOCK)
                    WHERE r.IsActive=1 AND r.DeletedAt IS NULL AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS(
                        SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) WHERE rel.PartyID=@PartyID AND rel.PersonID=r.CrmPersonID AND rel.IsActive=1))))
                    SET @Conflict=N'قواعد فعال مشتریان مجاز فروش با نقش تجاری جدید سازگار نیستند. ابتدا این قواعد را تعیین تکلیف کنید.';
                ELSE IF ISNULL(@CommercialRole,'') NOT IN('SUPPLIER','SALES_AGENT') AND EXISTS(SELECT 1 FROM dbo.CrmCustomerMarketers m WITH(HOLDLOCK)
                    JOIN dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK) ON rel.PersonID=m.CrmPersonID AND rel.IsActive=1
                    WHERE rel.PartyID=@PartyID AND m.IsActive=1)
                    SET @Conflict=N'تخصیص فعال بازاریاب مشتری با نقش تجاری جدید سازگار نیست. ابتدا تخصیص ناسازگار را تعیین تکلیف کنید.';
                                  ELSE IF @CurrentRole='SALES_AGENT' AND ISNULL(@CommercialRole,'')<>'SALES_AGENT' AND
                    (EXISTS(SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories WHERE PartyID=@PartyID)
                     OR EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAllowedCategories c JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=c.RelationID WHERE rel.PartyID=@PartyID))
                      SET @Conflict=N'ابتدا محدودیت گروه‌های کالایی نماینده و افراد مرتبط را تعیین تکلیف کنید.';
                  ELSE IF @CurrentRole='CUSTOMER' AND ISNULL(@CommercialRole,'')<>'CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmCustomerPurchasePolicies WITH(HOLDLOCK)
                    WHERE PartyID=@PartyID AND (RestrictBrands=1 OR RestrictCategories=1))
                    SET @Conflict=N'محدودیت خرید فعال مشتری با نقش تجاری جدید سازگار نیست. ابتدا محدودیت‌ها را تعیین تکلیف کنید.';
                -- Completed and historical orders and analytical records are never rewritten or used alone to reject a role change.
                IF @Conflict IS NOT NULL
                BEGIN
                    IF @Own=1 ROLLBACK; ELSE ROLLBACK TRANSACTION PartyCommercialRole;
                    SELECT 0 AS Success,@Conflict AS Message; RETURN;
                END;
            END;
            UPDATE dbo.CrmParties
        SET CommercialRole = CASE WHEN @SetCommercialRole=1 THEN @CommercialRole ELSE CommercialRole END,
            PartyNature = @PartyNature, OfficialName = @OfficialName, TradeName = @TradeName, RegistrationNumber = @RegistrationNumber,
            EconomicCode = @EconomicCode, IdentifierNumber = @IdentifierNumber, IdentifierDate = @IdentifierDate,
            Description = @Description, DepartmentID = @DepartmentID, PartyTypeID = @PartyTypeID, ActivityID = @ActivityID,
            Identifier1 = NULLIF(LTRIM(RTRIM(@Identifier1)), N''), Identifier2 = NULLIF(LTRIM(RTRIM(@Identifier2)), N''), -- پچِ ۱۲۴
            CooperationEndedAt = CASE WHEN @CooperationEnded IS NULL THEN CooperationEndedAt WHEN @CooperationEnded = 1 THEN @CooperationEndedAt END,
            Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID

        WHERE PartyID = @PartyID
          AND (@SetCommercialRole=0 OR CommercialRole=@ExpectedCommercialRole
                OR (CommercialRole IS NULL AND @ExpectedCommercialRole IS NULL));
            IF @@ROWCOUNT=0
            BEGIN
                IF @ChangingRole=1 BEGIN IF @Own=1 ROLLBACK; ELSE ROLLBACK TRANSACTION PartyCommercialRole; END;
                SELECT 0 AS Success,N'نقش تجاری هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.' AS Message; RETURN;
            END;
            IF @Own=1 COMMIT;
        END TRY
        BEGIN CATCH
            IF @ChangingRole=1 AND @Own=1 AND XACT_STATE()<>0 ROLLBACK;
            ELSE IF @ChangingRole=1 AND @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION PartyCommercialRole;
            THROW;
        END CATCH;

        SELECT 1 AS Success, N'طرف‌حساب ویرایش شد.' AS Message, @PartyID AS PartyID;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_DeleteRecord
    @EntityCode NVARCHAR(50),
    @RecordID   INT,
    @UserID     INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Map TABLE (Code NVARCHAR(50) NULL, TableName SYSNAME PRIMARY KEY, Label NVARCHAR(100));
    INSERT INTO @Map (Code, TableName, Label) VALUES
        (N'PARTY',                N'CrmParties',                      N'طرف‌حساب'),
        (N'PERSON',               N'CrmPersons',                      N'شخص'),
        (N'BRAND',                N'CrmBrands',                       N'برند'),
        (NULL,                   N'CrmPartyBrands',                  N'برندِ طرف‌حساب'),
        (N'PARTY_BRAND_CATEGORY', N'CrmPartyBrandCategories',         N'گروهِ کالاییِ برند'),
        (N'ADDRESS',              N'CrmAddresses',                    N'آدرس'),
        (N'CONTACT',              N'CrmContacts',                     N'اطلاعاتِ تماس'),
        (N'RELATION',             N'CrmPartyPersonRelations',         N'فرد مرتبط'),
        (N'CLASSIFICATION',       N'CrmPartyClassifications',         N'دسته‌بندیِ طرف‌حساب'),
        (N'INTERACTION',          N'CrmInteractions',                 N'تعامل'),
        (N'PRODUCT_CATEGORY',     N'CrmProductCategories',            N'گروهِ کالایی'),
        (N'DEPARTMENT',           N'CrmDepartments',                  N'دپارتمان'),
        (N'PARTY_TYPE',           N'CrmPartyTypes',                   N'نوع'),
        (N'ACTIVITY',             N'CrmActivities',                   N'فعالیت'),
        (N'TITLE',                N'CrmTitles',                       N'عنوان'),
        (N'POSITION',             N'CrmPositions',                    N'سمت'),
        (N'CONTACT_ROLE',         N'CrmContactRoles',                 N'نقش'),
        (N'CONTACT_TYPE',         N'CrmContactTypes',                 N'نوعِ تماس'),
        (N'ADDRESS_TITLE',        N'CrmAddressTitles',                N'عنوانِ آدرس'),
        (N'INTERACTION_TYPE',     N'CrmInteractionTypes',             N'نوعِ تعامل'),
        (N'OWNERSHIP_TYPE',       N'CrmOwnershipTypes',               N'نوعِ مالکیت'),
        (N'PROVINCE',             N'CrmProvinces',                    N'استان'),
        (N'COUNTY',               N'CrmCounties',                     N'شهرستان'),
        (N'CITY',                 N'CrmCities',                       N'شهر'),
        (N'NEIGHBORHOOD',         N'CrmNeighborhoods',                N'محله'),
        (N'MUNICIPAL_ZONE',       N'CrmMunicipalZones',               N'منطقهٔ شهرداری'),
        -- فقط برچسب (در پیامِ وابستگی‌ها)، از این مسیر حذف نمی‌شوند
        (NULL, N'CrmCommercialAgentCategoryPolicies', N'تنظیمات گروه نماینده'),
        (NULL, N'CrmCommercialAgentAllowedCategories', N'گروه‌های مجاز نماینده'),
        (NULL, N'CrmCommercialOperatorAllowedCategories', N'گروه‌های مجاز ویزیتور'),
        (NULL, N'CrmPartyImages',                  N'تصاویر'),
        (NULL, N'CrmPartyAttachments',             N'فایل‌هایِ پیوست'),
        (NULL, N'CrmInteractionAttachments',       N'پیوست‌هایِ تعامل'),
        (NULL, N'CrmPartyRoles',                   N'نقش‌هایِ طرف‌حساب'),
        (NULL, N'CrmPartyPositions',               N'سمت‌هایِ طرف‌حساب'),
        (NULL, N'CrmPartyPersonRelationRoles',     N'نقش‌هایِ فرد مرتبط'),
        (NULL, N'CrmPartyPersonRelationPositions', N'سمت‌هایِ فرد مرتبط'),
        (NULL, N'CrmPartySupplementaryInfo',       N'اطلاعاتِ تکمیلی'),
        (NULL, N'Projects',                        N'پروژه‌ها'),
        (NULL, N'ProjectContractors',              N'پیمانکارانِ پروژه');

    DECLARE @Table SYSNAME, @Label NVARCHAR(100);
    SELECT @Table = TableName, @Label = Label FROM @Map WHERE Code = @EntityCode;
    IF @Table IS NULL
    BEGIN SELECT 0 AS Success, N'نوعِ اطلاعاتِ انتخاب‌شده برایِ حذف معتبر نیست.' AS Message; RETURN; END

    DECLARE @TableID INT = OBJECT_ID(N'dbo.' + QUOTENAME(@Table));
    DECLARE @Pk SYSNAME = (
        SELECT TOP 1 c.name
        FROM sys.indexes i
        JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
        JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
        WHERE i.object_id = @TableID AND i.is_primary_key = 1
    );

    DECLARE @Sql NVARCHAR(MAX), @Cnt INT;
    SET @Sql = N'SELECT @c = COUNT(*) FROM dbo.' + QUOTENAME(@Table) + N' WHERE ' + QUOTENAME(@Pk) + N' = @id';
    EXEC sp_executesql @Sql, N'@c INT OUTPUT, @id INT', @c = @Cnt OUTPUT, @id = @RecordID;
    IF @Cnt = 0
    BEGIN SELECT 0 AS Success, N'«' + @Label + N'» یافت نشد.' AS Message; RETURN; END

    -- انتخاب‌هایِ متعلق به خودِ رکورد که همراهش حذف می‌شوند
    -- OwnedWhere (اختیاری، با alias ِ t): فقط ردیف‌هایِ منطبق متعلق‌اند و بقیه وابستگی حساب می‌شوند
    DECLARE @Owned TABLE (TableName SYSNAME, ColName SYSNAME, OwnedWhere NVARCHAR(400) NULL);
    DECLARE @OrphanPartyBrand NVARCHAR(400) = N't.CommercialRelationship IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = t.PartyBrandID)';
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmPartyRoles', N'PartyID', NULL), (N'CrmPartyPositions', N'PartyID', NULL),
                                  (N'CrmPartySupplementaryInfo', N'PartyID', NULL), (N'CrmPartyBrands', N'PartyID', @OrphanPartyBrand);
    IF @EntityCode = N'PARTY'
        INSERT INTO @Owned VALUES (N'CrmCommercialAgentCategoryPolicies',N'PartyID',N'NOT EXISTS (SELECT 1 FROM dbo.CrmCommercialAgentAllowedCategories x WHERE x.PartyID=t.PartyID)');
    IF @EntityCode = N'BRAND'
        INSERT INTO @Owned VALUES (N'CrmPartyBrands', N'BrandID', @OrphanPartyBrand);
    IF @EntityCode = N'RELATION'
        INSERT INTO @Owned VALUES (N'CrmPartyPersonRelationRoles', N'RelationID', NULL), (N'CrmPartyPersonRelationPositions', N'RelationID', NULL);

    -- ردیفِ «برندِ طرف‌حساب»: ارتباطِ داخلیِ Party↔Brand اگر بعد از حذف بی‌ردیف شود، همراهش حذف می‌شود
    DECLARE @ParentPartyBrandID INT = NULL;
    IF @EntityCode = N'PARTY_BRAND_CATEGORY'
        SELECT @ParentPartyBrandID = PartyBrandID FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID = @RecordID;

    -- وابستگی‌ها: همهٔ FKهایِ ارجاع‌دهنده به این جدول، به‌جز انتخاب‌هایِ متعلق
    DECLARE @Deps TABLE (TableName SYSNAME, Cnt INT);
    DECLARE @Child SYSNAME, @Col SYSNAME, @OwnedWhere NVARCHAR(400), @IsOwned BIT;
    DECLARE fk CURSOR LOCAL FAST_FORWARD FOR
        SELECT x.Child, x.Col, o.OwnedWhere, CASE WHEN o.TableName IS NULL THEN 0 ELSE 1 END
        FROM (
            SELECT DISTINCT OBJECT_NAME(fkc.parent_object_id) AS Child, COL_NAME(fkc.parent_object_id, fkc.parent_column_id) AS Col
            FROM sys.foreign_key_columns fkc
            WHERE fkc.referenced_object_id = @TableID
              AND COL_NAME(fkc.referenced_object_id,fkc.referenced_column_id) = @Pk
        ) x
        LEFT JOIN @Owned o ON o.TableName = x.Child AND o.ColName = x.Col
        WHERE o.TableName IS NULL OR o.OwnedWhere IS NOT NULL;
    OPEN fk;
    FETCH NEXT FROM fk INTO @Child, @Col, @OwnedWhere, @IsOwned;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Sql = N'SELECT @c = COUNT(*) FROM dbo.' + QUOTENAME(@Child) + N' t WHERE t.' + QUOTENAME(@Col) + N' = @id'
                 + CASE WHEN @IsOwned = 1 THEN N' AND NOT (' + @OwnedWhere + N')' ELSE N'' END;
        EXEC sp_executesql @Sql, N'@c INT OUTPUT, @id INT', @c = @Cnt OUTPUT, @id = @RecordID;
        IF @Cnt > 0
        BEGIN
            IF EXISTS (SELECT 1 FROM @Deps WHERE TableName = @Child)
                UPDATE @Deps SET Cnt = Cnt + @Cnt WHERE TableName = @Child;
            ELSE
                INSERT INTO @Deps (TableName, Cnt) VALUES (@Child, @Cnt);
        END
        FETCH NEXT FROM fk INTO @Child, @Col, @OwnedWhere, @IsOwned;
    END
    CLOSE fk;
    DEALLOCATE fk;

    IF EXISTS (SELECT 1 FROM @Deps)
    BEGIN
        DECLARE @List NVARCHAR(MAX) = (
            SELECT STRING_AGG(ISNULL(m.Label, d.TableName) + N' (' + CAST(d.Cnt AS NVARCHAR(10)) + N')', N'، ')
            FROM @Deps d LEFT JOIN @Map m ON m.TableName = d.TableName
        );
        SELECT 0 AS Success,
               N'این «' + @Label + N'» قابلِ حذف نیست چون در این بخش‌ها استفاده شده است: ' + @List
               + N'. ابتدا آن‌ها را حذف کنید یا به‌جایِ حذف، رکورد را غیرفعال کنید.' AS Message;
        RETURN;
    END

    DECLARE @PreviousDeleteActor sql_variant = SESSION_CONTEXT(N'CrmDeleteActor');
    BEGIN TRY
        BEGIN TRAN;
        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@UserID;

        DECLARE @OT SYSNAME, @OC SYSNAME, @OW NVARCHAR(400);
        DECLARE own CURSOR LOCAL FAST_FORWARD FOR SELECT TableName, ColName, OwnedWhere FROM @Owned;
        OPEN own;
        FETCH NEXT FROM own INTO @OT, @OC, @OW;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @Sql = N'DELETE t FROM dbo.' + QUOTENAME(@OT) + N' t WHERE t.' + QUOTENAME(@OC) + N' = @id'
                     + CASE WHEN @OW IS NOT NULL THEN N' AND (' + @OW + N')' ELSE N'' END;
            EXEC sp_executesql @Sql, N'@id INT', @id = @RecordID;
            FETCH NEXT FROM own INTO @OT, @OC, @OW;
        END
        CLOSE own;
        DEALLOCATE own;

        SET @Sql = N'DELETE FROM dbo.' + QUOTENAME(@Table) + N' WHERE ' + QUOTENAME(@Pk) + N' = @id';
        EXEC sp_executesql @Sql, N'@id INT', @id = @RecordID;

        IF @ParentPartyBrandID IS NOT NULL
            DELETE FROM dbo.CrmPartyBrands
            WHERE PartyBrandID = @ParentPartyBrandID AND CommercialRelationship IS NULL
              AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories x WHERE x.PartyBrandID = @ParentPartyBrandID);

        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@PreviousDeleteActor;
        COMMIT TRAN;
        SELECT 1 AS Success, N'«' + @Label + N'» حذف شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        EXEC sys.sp_set_session_context @key=N'CrmDeleteActor', @value=@PreviousDeleteActor;
        SELECT 0 AS Success, N'خطا در حذفِ «' + @Label + N'»: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO
