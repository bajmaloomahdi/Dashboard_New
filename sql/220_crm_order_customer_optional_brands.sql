-- Requires Patch 219. NULL BrandID applies to active brands of the original supplier.
ALTER TABLE dbo.CrmOrderCustomerRules ADD ScopeSupplierPartyID int NULL
 CONSTRAINT FK_CrmOrderCustomerRules_ScopeSupplier REFERENCES dbo.CrmParties(PartyID);
GO
DROP INDEX UX_CrmOrderCustomerRules_Mode ON dbo.CrmOrderCustomerRules;
ALTER TABLE dbo.CrmOrderCustomerRules ALTER COLUMN BrandID int NULL;
ALTER TABLE dbo.CrmOrderCustomerRules ADD CONSTRAINT CK_CrmOrderCustomerRules_BrandScope
 CHECK ((BrandID IS NOT NULL AND ScopeSupplierPartyID IS NULL) OR (BrandID IS NULL AND ScopeSupplierPartyID IS NOT NULL));
CREATE UNIQUE INDEX UX_CrmOrderCustomerRules_Mode ON dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,AccessMode)
 WHERE DeletedAt IS NULL AND BrandID IS NOT NULL;
CREATE UNIQUE INDEX UX_CrmOrderCustomerRules_AllBrands ON dbo.CrmOrderCustomerRules(CrmPersonID,ScopeSupplierPartyID,AccessMode)
 WHERE DeletedAt IS NULL AND BrandID IS NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetOrderCustomerRules @Actor int,@PersonID int,@PartyID int
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    SELECT r.RuleID,r.BrandID,COALESCE(b.Name,N'همه برندها') BrandName,r.AccessMode,r.IsActive,
        (SELECT t.PartyTypeID,t.IsActive,ct.DisplayName FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID WHERE t.RuleID=r.RuleID AND t.DeletedAt IS NULL FOR JSON PATH) Types,
        (SELECT a.ActivityID,a.IsActive,ca.DisplayName FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID WHERE a.RuleID=r.RuleID AND a.DeletedAt IS NULL FOR JSON PATH) Activities,
        (SELECT x.PartyID,x.IsActive,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmOrderCustomerRuleParties x JOIN dbo.CrmParties p ON p.PartyID=x.PartyID WHERE x.RuleID=r.RuleID AND x.DeletedAt IS NULL AND x.PartyID<>@PartyID FOR JSON PATH) Customers
    FROM dbo.CrmOrderCustomerRules r LEFT JOIN dbo.CrmBrands b ON b.BrandID=r.BrandID
    WHERE r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND ((r.BrandID IS NULL AND r.ScopeSupplierPartyID=@PartyID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1)) ORDER BY b.Name,r.AccessMode;
    SELECT b.BrandID,b.Name FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1 ORDER BY b.Name;
    SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
    SELECT a.ActivityID,a.PartyTypeID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
    WHERE a.IsActive=1 AND t.IsActive=1 ORDER BY a.DisplayName;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveOrderCustomerRule
    @Actor int,@PersonID int,@PartyID int,@RuleID int=NULL,@BrandID int=NULL,@Mode varchar(10)=NULL,
    @Types nvarchar(max)=N'[]',@Activities nvarchar(max)=N'[]',@Active bit=1,@Action varchar(8)='SAVE',@Customers nvarchar(max)=N'[]',@CriterionKind varchar(8)=NULL,@CriterionID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    BEGIN TRAN;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WITH(HOLDLOCK) WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WITH(UPDLOCK,HOLDLOCK)
        WHERE r.RuleID=@RuleID AND r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND ((r.BrandID IS NULL AND r.ScopeSupplierPartyID=@PartyID) OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1))) THROW 51241,'Rule not found.',1;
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
            WHERE CrmPersonID=@PersonID AND (BrandID=@BrandID OR (BrandID IS NULL AND @BrandID IS NULL AND ScopeSupplierPartyID=@PartyID)) AND AccessMode=@Mode AND DeletedAt IS NULL;
        IF @RuleID IS NULL
        BEGIN
            INSERT dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,ScopeSupplierPartyID,AccessMode,IsActive,CreatedBy) VALUES(@PersonID,@BrandID,CASE WHEN @BrandID IS NULL THEN @PartyID END,@Mode,@Active,@Actor);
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
    COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_ListOrderRuleCandidates @Actor int,@PartyID int,@PersonID int,@BrandID int=NULL,@Search nvarchar(150)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
 IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PartyID=@PartyID AND PersonID=@PersonID AND IsActive=1)
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1 WHERE pb.PartyID=@PartyID AND pb.BrandID=@BrandID AND pb.IsActive=1))
 THROW 51241,'Invalid source party or brand.',1;
 SELECT TOP(50) p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmParties p
 WHERE p.PartyID<>@PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 AND (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
 ORDER BY DisplayName,p.PartyID;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetAuthorizedOrderCustomers
    @Actor int,@BrandID int,@PartyID int=NULL,@Search nvarchar(150)=NULL,@RequireSupplierScope bit=0,@SupplierID int=NULL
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
      AND EXISTS(
        SELECT 1 FROM dbo.CrmOrderCustomerRules r
        JOIN dbo.CrmBrands b ON b.IsActive=1 AND (r.BrandID=b.BrandID OR r.BrandID IS NULL)
        WHERE r.CrmPersonID=@PersonID AND r.IsActive=1 AND r.DeletedAt IS NULL AND (@BrandID IS NULL OR b.BrandID=@BrandID)
          AND ((r.BrandID IS NOT NULL AND @RequireSupplierScope=0 AND @BrandID IS NOT NULL AND @SupplierID IS NULL)
            OR EXISTS(SELECT 1 FROM dbo.fn_CommerceMarketerBrands(@Actor) scope
              WHERE scope.BrandID=b.BrandID AND (@SupplierID IS NULL OR scope.SupplierPartyID=@SupplierID)
              AND (r.BrandID IS NOT NULL OR scope.SupplierPartyID=r.ScopeSupplierPartyID)))
          AND (r.AccessMode<>'ALL' OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=p.PartyID AND pb.BrandID=b.BrandID AND pb.IsActive=1))
          AND (r.AccessMode='ALL' OR (r.AccessMode='SELECTED' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleParties x WHERE x.RuleID=r.RuleID AND x.PartyID=p.PartyID AND x.IsActive=1 AND x.DeletedAt IS NULL))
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
  DECLARE @Brand int,@Supplier int;
  DECLARE @Allowed table(PartyID int,DisplayName nvarchar(500));
  DECLARE brands CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT BrandID,SupplierPartyID FROM @Lines ORDER BY BrandID;
  OPEN brands;
  FETCH NEXT FROM brands INTO @Brand,@Supplier;
  WHILE @@FETCH_STATUS=0
  BEGIN
   DELETE FROM @Allowed;
   INSERT @Allowed EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@Brand,@PartyID=@PartyID,@Search=NULL,@RequireSupplierScope=1,@SupplierID=@Supplier;
   IF NOT EXISTS(SELECT 1 FROM @Allowed WHERE PartyID=@PartyID)
    THROW 51330,'The customer is outside the marketer scope for a brand.',1;
   FETCH NEXT FROM brands INTO @Brand,@Supplier;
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
