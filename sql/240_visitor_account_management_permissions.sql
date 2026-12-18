-- Requires 236 through 239. Grant only the system administrator role, without copying CRM permissions.
SET NOCOUNT ON;
IF @@TRANCOUNT=0 THROW 51640,'Run this batch within the patch transaction.',1;
DECLARE @Lock int;
EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
IF @Lock<0 THROW 51640,'Access policy lock unavailable.',1;
DECLARE @Admin int;
SELECT @Admin=RoleID FROM dbo.Roles WHERE RoleCode=101 AND REPLACE(REPLACE(RoleName,N'ي',N'ی'),N'ك',N'ک')=N'مدیر سیستم';
IF @Admin IS NULL THROW 51702,N'نقش سیستمی مدیر قابل شناسایی نیست.',1;
DECLARE @Permissions table(Code nvarchar(100) PRIMARY KEY,Title nvarchar(100));
INSERT @Permissions VALUES
(N'VISITOR_ACCOUNT_VIEW',N'مشاهده حساب سفارش‌گیری'),
(N'VISITOR_ACCOUNT_CREATE',N'ایجاد حساب سفارش‌گیری'),
(N'VISITOR_ACCOUNT_EDIT_ACCESS',N'ویرایش دسترسی سفارش‌گیری'),
(N'VISITOR_ACCOUNT_TOGGLE_ACCESS',N'فعال و غیرفعال کردن دسترسی سفارش‌گیری'),
(N'VISITOR_ACCOUNT_RESET_PASSWORD',N'بازنشانی رمز عبور حساب سفارش‌گیری');
DECLARE @Existing int=(SELECT COUNT(*) FROM @Permissions x JOIN dbo.Permissions p ON p.PermissionCode=x.Code);
IF @Existing NOT IN (0,5) THROW 51702,N'تعریف مجوزهای حساب سفارش‌گیری ناقص است.',1;
IF @Existing=0
BEGIN
 INSERT dbo.Permissions(PermissionCode,PermissionName,PermissionGroup,IsActive)
 SELECT Code,Title,N'حساب سفارش‌گیری',1 FROM @Permissions;
 INSERT dbo.RolePermissions(RoleID,PermissionID,CanAccess,IsActive)
 SELECT @Admin,p.PermissionID,1,1 FROM @Permissions x JOIN dbo.Permissions p ON p.PermissionCode=x.Code;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialOperatorAccess
 @Actor int,@RelationID int,@Active bit,@AllBrands bit=1,@RoleIDs nvarchar(max)=N'[]',
 @PartyBrandIDs nvarchar(max)=N'[]',@ExpectedVersion varchar(18)=NULL,@EditSettings bit=NULL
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
                THEN 1 ELSE 0 END) AS ActiveElsewhere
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCommercialUserAccount @Actor int,@RelationID int,@OperationContext bit=0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @CanView bit=IIF(EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')),1,0);
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR (@CanView=0 AND (ISNULL(@OperationContext,0)=0 OR NOT EXISTS(
        SELECT 1 FROM (VALUES(N'VISITOR_ACCOUNT_CREATE'),(N'VISITOR_ACCOUNT_EDIT_ACCESS'),(N'VISITOR_ACCOUNT_TOGGLE_ACCESS'),(N'VISITOR_ACCOUNT_RESET_PASSWORD')) p(Code)
        CROSS APPLY dbo.fn_UserHasPermission(@Actor,p.Code))))
        THROW 51701,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;

    SELECT rel.PartyID, rel.PersonID, rel.IsActive AS RelationActive,
           u.UserID, CASE WHEN @CanView=1 THEN u.UserName END AS UserName, CASE WHEN @CanView=1 THEN u.IsActive END AS AccountActive, CASE WHEN @CanView=1 THEN u.IsLocked END AS IsLocked,
           CAST(CASE WHEN @CanView=1 AND u.UserID IS NOT NULL AND EXISTS(
                 SELECT 1 FROM dbo.fn_UserHasPermission(u.UserID,N'VISITOR_MANAGED_ORDER')
               ) THEN 1 ELSE 0 END AS bit) AS ManagedAccess
    FROM dbo.CrmPartyPersonRelations rel
    LEFT JOIN dbo.Users u ON u.CrmPersonID=rel.PersonID AND u.CrmPartyID IS NULL
    WHERE rel.RelationID=@RelationID;

    EXEC dbo.sp_Crm_GetCommercialOperatorAccess @Actor=@Actor,@RelationID=@RelationID,@OperationContext=@OperationContext;
END;

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveOrderCustomerRule
    @Actor int,@PersonID int,@PartyID int,@RuleID int=NULL,@BrandID int=NULL,@Mode varchar(10)=NULL,
    @Types nvarchar(max)=N'[]',@Activities nvarchar(max)=N'[]',@Active bit=1,@Action varchar(8)='SAVE',@Customers nvarchar(max)=N'[]',@CriterionKind varchar(8)=NULL,@CriterionID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;
    DECLARE @OwnRuleTransaction bit=IIF(@@TRANCOUNT=0,1,0);
    BEGIN TRY
    IF @OwnRuleTransaction=1 BEGIN TRAN; ELSE SAVE TRANSACTION VisitorCustomerRule;
    DECLARE @PermissionLock int,@PersonLock nvarchar(255)=CONCAT(N'Raga360:visitor-operator:',@PersonID);
    EXEC @PermissionLock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
    IF @PermissionLock<0 THROW 51302,N'سامانه مشغول است.',1;
    EXEC @PermissionLock=sys.sp_getapplock @Resource=@PersonLock,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
    IF @PermissionLock<0 THROW 51302,N'سامانه مشغول است.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) THROW 51240,N'مجوز مدیریت مشتریان لازم است.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS'))
    BEGIN
        IF NOT (@Action='SAVE' AND @RuleID IS NULL AND @Active=1
          AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE'))
          AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
          AND NOT EXISTS(SELECT 1 FROM dbo.Users WITH(HOLDLOCK) WHERE CrmPersonID=@PersonID)
          AND NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess cfg JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=cfg.RelationID WHERE rel.PersonID=@PersonID AND rel.PartyID=@PartyID)
          AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE CrmPersonID=@PersonID AND ScopeSupplierPartyID=@PartyID AND DeletedAt IS NULL AND AccessMode=@Mode AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL))))
          THROW 51240,N'مجوز ویرایش مشتریان لازم است.',1;
    END;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WITH(HOLDLOCK) WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;

    IF @Action='ASSIGN'
    BEGIN
        UPDATE r SET ScopeSupplierPartyID=@PartyID,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor
        FROM dbo.CrmOrderCustomerRules r WITH(UPDLOCK,HOLDLOCK)
        WHERE r.RuleID=@RuleID AND r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND r.ScopeSupplierPartyID IS NULL
          AND EXISTS (
              SELECT 1 FROM dbo.CrmPartyPersonRelations rel
              JOIN dbo.CrmCommercialOperatorAccess cfg ON cfg.RelationID=rel.RelationID AND cfg.IsActive=1
              JOIN dbo.CrmParties seller ON seller.PartyID=rel.PartyID AND seller.IsActive=1 AND seller.CooperationEndedAt IS NULL
              JOIN dbo.CrmPartyBrands pb ON pb.PartyID=seller.PartyID AND pb.IsActive=1 AND pb.BrandID=r.BrandID
                  AND pb.CommercialRelationship=seller.CommercialRole
              JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
              WHERE rel.PersonID=@PersonID AND rel.PartyID=@PartyID AND rel.IsActive=1);
        IF @@ROWCOUNT<>1 THROW 51241,'Legacy rule requires a valid operational seller for this brand.',1;
        IF @OwnRuleTransaction=1 COMMIT;
        RETURN;
    END;
    IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(UPDLOCK,HOLDLOCK)
        WHERE r.RuleID=@RuleID AND r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND r.ScopeSupplierPartyID=@PartyID) THROW 51241,'Rule not found.',1;
    IF @Action IN ('REMOVE','SETITEM') AND @RuleID IS NOT NULL
    BEGIN
        IF @CriterionKind='CUSTOMER' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='SELECTED')
            UPDATE dbo.CrmOrderCustomerRuleParties SET IsActive=CASE WHEN @Action='REMOVE' THEN 0 ELSE @Active END,
                DeletedAt=CASE WHEN @Action='REMOVE' THEN SYSDATETIME() ELSE NULL END
            WHERE RuleID=@RuleID AND PartyID=@CriterionID AND DeletedAt IS NULL;
        ELSE IF @CriterionKind='TYPE' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='CLASSIFIED')
            UPDATE dbo.CrmOrderCustomerRuleTypes SET IsActive=CASE WHEN @Action='REMOVE' THEN 0 ELSE @Active END,
                DeletedAt=CASE WHEN @Action='REMOVE' THEN SYSDATETIME() ELSE NULL END
            WHERE RuleID=@RuleID AND PartyTypeID=@CriterionID AND DeletedAt IS NULL;
        ELSE IF @CriterionKind='ACTIVITY' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='CLASSIFIED')
            UPDATE dbo.CrmOrderCustomerRuleActivities SET IsActive=CASE WHEN @Action='REMOVE' THEN 0 ELSE @Active END,
                DeletedAt=CASE WHEN @Action='REMOVE' THEN SYSDATETIME() ELSE NULL END
            WHERE RuleID=@RuleID AND ActivityID=@CriterionID AND DeletedAt IS NULL;
        ELSE THROW 51241,'Invalid access criterion.',1;
        IF @@ROWCOUNT=0 THROW 51241,'Access criterion not found.',1;
        UPDATE dbo.CrmOrderCustomerRules SET UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    END
    ELSE IF @Action='DELETE' AND @RuleID IS NOT NULL
        UPDATE dbo.CrmOrderCustomerRules SET DeletedAt=SYSDATETIME(),IsActive=0,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    ELSE IF @Action='TOGGLE' AND @RuleID IS NOT NULL
    BEGIN
        IF @Active=1 AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND AccessMode='OWN') THROW 51241,'Replace the legacy access mode.',1;
        UPDATE dbo.CrmOrderCustomerRules SET IsActive=@Active,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    END
    ELSE IF @Action='SAVE'
    BEGIN
        IF @Mode IS NULL OR @Mode NOT IN ('SELECTED','CLASSIFIED','ALL')
          OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.BrandID=@BrandID AND b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1))
          OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
            THROW 51241,'Invalid brand or access criteria.',1;
        IF (@Mode='CLASSIFIED' AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Types)) AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Activities)))
          OR (@Mode<>'CLASSIFIED' AND (EXISTS(SELECT 1 FROM OPENJSON(@Types)) OR EXISTS(SELECT 1 FROM OPENJSON(@Activities))))
          OR EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE j.type<>2 OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
          OR EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE j.type<>2 OR NOT EXISTS(SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID WHERE a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1 AND t.IsActive=1))
            THROW 51241,'Invalid classification selection.',1;
        IF ISNULL(ISJSON(@Customers,ARRAY),0)<>1 THROW 51241,'Invalid customer list.',1;
        IF (@Mode='SELECTED' AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Customers)))
           OR (@Mode<>'SELECTED' AND EXISTS(SELECT 1 FROM OPENJSON(@Customers)))
           OR EXISTS(SELECT 1 FROM OPENJSON(@Customers) j WHERE j.type<>2 OR NOT EXISTS (
               SELECT 1 FROM dbo.CrmParties p WITH(HOLDLOCK)
               WHERE p.PartyID=TRY_CONVERT(int,j.value) AND p.PartyID<>@PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL))
            THROW 51241,'Invalid selected customers.',1;
        IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL AND ScopeSupplierPartyID=@PartyID)) AND AccessMode=@Mode)
            THROW 51241,'Existing rule brand and mode cannot be changed.',1;
        IF @RuleID IS NULL AND (@BrandID IS NULL OR @Mode IN ('SELECTED','CLASSIFIED'))
            SELECT @RuleID=RuleID,@Active=IsActive FROM dbo.CrmOrderCustomerRules WITH(UPDLOCK,HOLDLOCK)
            WHERE CrmPersonID=@PersonID AND ScopeSupplierPartyID=@PartyID AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL)) AND AccessMode=@Mode AND DeletedAt IS NULL;
        IF @RuleID IS NULL
        BEGIN
            INSERT dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,ScopeSupplierPartyID,AccessMode,IsActive,CreatedBy) VALUES(@PersonID,@BrandID,@PartyID,@Mode,@Active,@Actor);
            SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
        END
        ELSE UPDATE dbo.CrmOrderCustomerRules SET IsActive=@Active,
            UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
        UPDATE x SET IsActive=1,DeletedAt=NULL FROM dbo.CrmOrderCustomerRuleParties x
        WHERE x.RuleID=@RuleID AND x.DeletedAt IS NOT NULL
            AND EXISTS(SELECT 1 FROM OPENJSON(@Customers) j WHERE TRY_CONVERT(int,j.value)=x.PartyID);
        INSERT dbo.CrmOrderCustomerRuleParties(RuleID,PartyID)
        SELECT DISTINCT @RuleID,TRY_CONVERT(int,j.value) FROM OPENJSON(@Customers) j
        WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleParties x WHERE x.RuleID=@RuleID AND x.PartyID=TRY_CONVERT(int,j.value));
        UPDATE x SET IsActive=1,DeletedAt=NULL FROM dbo.CrmOrderCustomerRuleTypes x
        WHERE x.RuleID=@RuleID AND x.DeletedAt IS NOT NULL
            AND EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE TRY_CONVERT(int,j.value)=x.PartyTypeID);
        INSERT dbo.CrmOrderCustomerRuleTypes(RuleID,PartyTypeID)
        SELECT DISTINCT @RuleID,TRY_CONVERT(int,j.value) FROM OPENJSON(@Types) j
        WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes x WHERE x.RuleID=@RuleID AND x.PartyTypeID=TRY_CONVERT(int,j.value));
        UPDATE x SET IsActive=1,DeletedAt=NULL FROM dbo.CrmOrderCustomerRuleActivities x
        WHERE x.RuleID=@RuleID AND x.DeletedAt IS NOT NULL
            AND EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE TRY_CONVERT(int,j.value)=x.ActivityID);
        INSERT dbo.CrmOrderCustomerRuleActivities(RuleID,ActivityID)
        SELECT DISTINCT @RuleID,TRY_CONVERT(int,j.value) FROM OPENJSON(@Activities) j
        WHERE NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities x WHERE x.RuleID=@RuleID AND x.ActivityID=TRY_CONVERT(int,j.value));
    END
    ELSE THROW 51241,'Invalid action.',1;
    IF @OwnRuleTransaction=1 COMMIT;
    END TRY BEGIN CATCH
      IF @OwnRuleTransaction=1 AND XACT_STATE()<>0 ROLLBACK;
      ELSE IF @OwnRuleTransaction=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorCustomerRule;
      THROW;
    END CATCH;
END;

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCommercialUserAccount
    @Actor int,@RelationID int,@ExpectedUserID int=NULL,@UserName nvarchar(100)=NULL,
    @PasswordHash nvarchar(255)=NULL,@Active bit,@AllBrands bit=1,
    @RoleIDs nvarchar(max)=N'[]',@PartyBrandIDs nvarchar(max)=N'[]',@ExpectedVersion varchar(18)=NULL,
    @EditSettings bit=NULL,@CustomerRule nvarchar(max)=NULL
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
            SET @Active=0; SET @EditSettings=0; SET @CustomerRule=NULL;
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
            @ExpectedVersion=@ExpectedVersion,@EditSettings=@EditSettings;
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

CREATE OR ALTER PROCEDURE dbo.sp_Crm_ResetCommercialUserPassword
    @Actor int,@RelationID int,@UserID int,@PasswordHash nvarchar(255)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;

    DECLARE @OwnResetTransaction bit=IIF(@@TRANCOUNT=0,1,0);
    BEGIN TRY
        IF @OwnResetTransaction=1 BEGIN TRANSACTION; ELSE SAVE TRANSACTION VisitorAccountReset;
        DECLARE @Lock int;
        EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51703,N'حساب هم‌زمان در حال ویرایش است.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_RESET_PASSWORD'))
        THROW 51701,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;
        DECLARE @Person int=(SELECT PersonID FROM dbo.CrmPartyPersonRelations WHERE RelationID=@RelationID),@Resource nvarchar(255);
        SET @Resource=CONCAT(N'Raga360:visitor-operator:',@Person);
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=5000;
        IF @Lock<0 THROW 51703,N'حساب هم‌زمان در حال ویرایش است.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations rel WITH(HOLDLOCK)
            JOIN dbo.CrmParties p ON p.PartyID=rel.PartyID AND p.CommercialRole IN ('CUSTOMER','SUPPLIER','SALES_AGENT')
            JOIN dbo.Users u WITH(UPDLOCK,HOLDLOCK) ON u.CrmPersonID=rel.PersonID AND u.CrmPartyID IS NULL
            WHERE rel.RelationID=@RelationID AND rel.IsActive=1 AND u.UserID=@UserID
                AND NOT EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess other WHERE other.PersonID=rel.PersonID AND other.RelationID<>rel.RelationID AND other.IsActive=1))
            THROW 51702,N'حساب به این فرد مرتبط تعلق ندارد.',1;
        DECLARE @Result table(Success int, Message nvarchar(500));
        INSERT @Result EXEC dbo.sp_ResetUserPassword @UserID=@UserID,@PasswordHash=@PasswordHash,@ModifyUser=@Actor;
        IF NOT EXISTS(SELECT 1 FROM @Result WHERE Success=1)
            THROW 51702,N'بازنشانی رمز انجام نشد.',1;
        IF @OwnResetTransaction=1 COMMIT;
        SELECT Success,Message FROM @Result;
    END TRY
    BEGIN CATCH
        IF @OwnResetTransaction=1 AND XACT_STATE()<>0 ROLLBACK;
        ELSE IF @OwnResetTransaction=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorAccountReset;
        THROW;
    END CATCH;
END;

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetOrderCustomerRules @Actor int,@PersonID int,@PartyID int ,@OperationContext bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR
      (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')) AND
        (ISNULL(@OperationContext,0)=0 OR (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')) AND NOT (
           EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')) AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
           AND NOT EXISTS(SELECT 1 FROM dbo.Users WHERE CrmPersonID=@PersonID)))))
        THROW 51240,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    SELECT r.RuleID,r.BrandID,COALESCE(b.Name,N'همه برندها') BrandName,r.AccessMode,r.IsActive,CONVERT(bit,CASE WHEN r.ScopeSupplierPartyID IS NULL THEN 1 ELSE 0 END) AS RequiresSeller,
        (SELECT t.PartyTypeID,t.IsActive,ct.DisplayName FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID WHERE t.RuleID=r.RuleID AND t.DeletedAt IS NULL FOR JSON PATH) Types,
        (SELECT a.ActivityID,a.IsActive,ca.DisplayName FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID WHERE a.RuleID=r.RuleID AND a.DeletedAt IS NULL FOR JSON PATH) Activities,
        (SELECT x.PartyID,x.IsActive,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmOrderCustomerRuleParties x JOIN dbo.CrmParties p ON p.PartyID=x.PartyID WHERE x.RuleID=r.RuleID AND x.DeletedAt IS NULL AND x.PartyID<>@PartyID FOR JSON PATH) Customers
    FROM dbo.CrmOrderCustomerRules r LEFT JOIN dbo.CrmBrands b ON b.BrandID=r.BrandID
    WHERE r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND (r.ScopeSupplierPartyID=@PartyID OR (r.ScopeSupplierPartyID IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1))) ORDER BY b.Name,r.AccessMode;
    SELECT b.BrandID,b.Name FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1 ORDER BY b.Name;
    SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
    SELECT a.ActivityID,a.PartyTypeID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
    WHERE a.IsActive=1 AND t.IsActive=1 ORDER BY a.DisplayName;
END

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_ListOrderRuleCandidates @Actor int,@PartyID int,@PersonID int,@BrandID int=NULL,@Search nvarchar(150)=NULL ,@OperationContext bit=0
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0) OR
      (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_VIEW')) AND
        (ISNULL(@OperationContext,0)=0 OR (NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_EDIT_ACCESS')) AND NOT (
           EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_CREATE')) AND EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'VISITOR_ACCOUNT_TOGGLE_ACCESS'))
           AND NOT EXISTS(SELECT 1 FROM dbo.Users WHERE CrmPersonID=@PersonID)))))
        THROW 51240,N'مجوز لازم برای حساب سفارش‌گیری وجود ندارد.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PartyID=@PartyID AND PersonID=@PersonID AND IsActive=1)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1 WHERE pb.PartyID=@PartyID AND pb.BrandID=@BrandID AND pb.IsActive=1))
 THROW 51241,'Invalid source party or brand.',1;
 SELECT TOP(50) p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmParties p
 WHERE p.PartyID<>@PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 AND (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
 ORDER BY DisplayName,p.PartyID;
END

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveRelationRoles
    @RelationID  INT,
    @RoleIDsCsv  NVARCHAR(MAX) = NULL, -- e.g. '1,2,3' یا NULL/خالی برایِ پاک‌کردنِ همه
    @UserID      INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;

    IF NOT EXISTS (SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE RelationID = @RelationID)
    BEGIN SELECT 0 AS Success, N'رابطه یافت نشد.' AS Message; RETURN; END

    DECLARE @Roles TABLE (RoleID INT);
    INSERT INTO @Roles (RoleID)
    SELECT DISTINCT CAST(value AS INT) FROM STRING_SPLIT(ISNULL(@RoleIDsCsv, N''), ',') WHERE NULLIF(LTRIM(RTRIM(value)), N'') IS NOT NULL;

    IF EXISTS (SELECT 1 FROM @Roles r WHERE NOT EXISTS (SELECT 1 FROM dbo.CrmContactRoles cr WHERE cr.ContactRoleID = r.RoleID))
    BEGIN SELECT 0 AS Success, N'یک یا چند نقشِ انتخاب‌شده نامعتبر است.' AS Message; RETURN; END

    BEGIN TRY
        BEGIN TRAN;
        DECLARE @LockedRelation int;
        SELECT @LockedRelation=RelationID FROM dbo.CrmPartyPersonRelations WITH(UPDLOCK,HOLDLOCK) WHERE RelationID=@RelationID;
        IF EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=@RelationID)
           AND (EXISTS(SELECT x.RoleID FROM @Roles x JOIN dbo.CrmContactRoles r ON r.ContactRoleID=x.RoleID WHERE r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
                 EXCEPT SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr WHERE rr.RelationID=@RelationID)
                OR EXISTS(SELECT rr.RoleID FROM dbo.CrmPartyPersonRelationRoles rr JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID WHERE rr.RelationID=@RelationID AND r.Code IN(N'101',N'MARKETER',N'SALES_OPERATOR',N'PURCHASE_OPERATOR')
                 EXCEPT SELECT RoleID FROM @Roles))
        BEGIN
            COMMIT TRAN;
            THROW 51300,N'نقش عملیاتی را از فرم حساب سفارش‌گیری تغییر دهید.',1;
        END;

        DELETE FROM dbo.CrmPartyPersonRelationRoles
        WHERE RelationID = @RelationID AND RoleID NOT IN (SELECT RoleID FROM @Roles);

        INSERT INTO dbo.CrmPartyPersonRelationRoles (RelationID, RoleID, Date_InsertFirst, UserID_InsertFirst)
        SELECT @RelationID, r.RoleID, SYSDATETIME(), @UserID
        FROM @Roles r
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.CrmPartyPersonRelationRoles rr WHERE rr.RelationID = @RelationID AND rr.RoleID = r.RoleID
        );

        COMMIT TRAN;
        SELECT 1 AS Success, N'نقش‌ها به‌روزرسانی شد.' AS Message;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER()=51300 THROW;
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SELECT 0 AS Success, N'خطا در ذخیرهٔ نقش‌ها: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END

GO

CREATE OR ALTER PROCEDURE dbo.sp_Crm_ToggleRelationActive
    @RelationID INT,
    @UserID     INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @Own bit=IIF(@@TRANCOUNT=0,1,0),@Lock int,@Current bit;
    BEGIN TRY
    IF @Own=1 BEGIN TRAN; ELSE SAVE TRANSACTION VisitorRelationToggle;
    EXEC @Lock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy',@LockMode='Shared',@LockOwner='Transaction',@LockTimeout=10000;
    IF @Lock<0 THROW 51302,N'سامانه مشغول است.',1;
    SELECT @Current=IsActive FROM dbo.CrmPartyPersonRelations WITH(UPDLOCK,HOLDLOCK) WHERE RelationID=@RelationID;
    IF EXISTS(SELECT 1 FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=@RelationID AND IsActive=1)
      AND (NOT EXISTS(SELECT 1 FROM dbo.Users WHERE UserID=@UserID AND IsActive=1 AND IsLocked=0) OR NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'VISITOR_ACCOUNT_TOGGLE_ACCESS')))
      THROW 51300,N'مجوز تغییر وضعیت سفارش‌گیری لازم است.',1;

    IF @Current IS NULL
    BEGIN IF @Own=1 COMMIT; SELECT 0 AS Success,N'رابطه یافت نشد.' AS Message; RETURN; END

    UPDATE dbo.CrmPartyPersonRelations
    SET IsActive = CASE WHEN IsActive = 1 THEN 0 ELSE 1 END,
        Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE RelationID = @RelationID;

    IF @Own=1 COMMIT;
    SELECT 1 AS Success,
           CASE WHEN @Current = 1 THEN N'وضعیتِ رابطه غیرفعال شد.' ELSE N'وضعیتِ رابطه فعال شد.' END AS Message;
    END TRY BEGIN CATCH
      IF @Own=1 AND XACT_STATE()<>0 ROLLBACK;
      ELSE IF @Own=0 AND XACT_STATE()=1 ROLLBACK TRANSACTION VisitorRelationToggle;
      THROW;
    END CATCH;
END;

GO
