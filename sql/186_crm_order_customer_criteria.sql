-- Requires patch 185.
IF COL_LENGTH('dbo.CrmOrderCustomerRuleParties','IsActive') IS NULL
    ALTER TABLE dbo.CrmOrderCustomerRuleParties ADD IsActive bit NOT NULL CONSTRAINT DF_OrderRuleParties_Active DEFAULT (1), DeletedAt datetime2 NULL;

IF COL_LENGTH('dbo.CrmOrderCustomerRuleTypes','IsActive') IS NULL
    ALTER TABLE dbo.CrmOrderCustomerRuleTypes ADD IsActive bit NOT NULL CONSTRAINT DF_OrderRuleTypes_Active DEFAULT (1), DeletedAt datetime2 NULL;

IF COL_LENGTH('dbo.CrmOrderCustomerRuleActivities','IsActive') IS NULL
    ALTER TABLE dbo.CrmOrderCustomerRuleActivities ADD IsActive bit NOT NULL CONSTRAINT DF_OrderRuleActivities_Active DEFAULT (1), DeletedAt datetime2 NULL;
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
    IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WITH(UPDLOCK,HOLDLOCK)
        WHERE RuleID=@RuleID AND CrmPersonID=@PersonID AND DeletedAt IS NULL AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=CrmOrderCustomerRules.BrandID AND pb.IsActive=1)) THROW 51241,'Rule not found.',1;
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
          OR NOT EXISTS(SELECT 1 FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.BrandID=@BrandID AND b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1)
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
        IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WHERE RuleID=@RuleID AND BrandID=@BrandID AND AccessMode=@Mode)
            THROW 51241,'Existing rule brand and mode cannot be changed.',1;
        IF @RuleID IS NULL AND @Mode IN ('SELECTED','CLASSIFIED')
            SELECT @RuleID=RuleID,@Active=IsActive FROM dbo.CrmOrderCustomerRules WITH(UPDLOCK,HOLDLOCK)
            WHERE CrmPersonID=@PersonID AND BrandID=@BrandID AND AccessMode=@Mode AND DeletedAt IS NULL;
        IF @RuleID IS NULL
        BEGIN
            INSERT dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,AccessMode,IsActive,CreatedBy) VALUES(@PersonID,@BrandID,@Mode,@Active,@Actor);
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
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetAuthorizedOrderCustomers
    @Actor int,@BrandID int,@PartyID int=NULL,@Search nvarchar(150)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @PersonID int;
    SELECT @PersonID=p.PersonID FROM dbo.Users u JOIN dbo.CrmPersons p ON p.PersonID=u.CrmPersonID
    WHERE u.UserID=@Actor AND u.IsActive=1 AND p.IsActive=1 AND p.CooperationEndedAt IS NULL;
    SELECT TOP(50) p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName
    FROM dbo.CrmParties p JOIN dbo.CrmBrands b ON b.BrandID=@BrandID AND b.IsActive=1
    WHERE p.IsActive=1 AND p.CooperationEndedAt IS NULL AND (@PartyID IS NULL OR p.PartyID=@PartyID)
      AND (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
      AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WHERE r.CrmPersonID=@PersonID AND r.BrandID=@BrandID AND r.IsActive=1 AND r.DeletedAt IS NULL
        AND (r.AccessMode='SELECTED' OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=p.PartyID AND pb.BrandID=@BrandID AND pb.IsActive=1)) AND (
        r.AccessMode='ALL' OR (r.AccessMode='SELECTED' AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleParties x WHERE x.RuleID=r.RuleID AND x.PartyID=p.PartyID AND x.IsActive=1 AND x.DeletedAt IS NULL))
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
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetOrderCustomerRules @Actor int,@PersonID int,@PartyID int
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    SELECT r.RuleID,r.BrandID,b.Name BrandName,r.AccessMode,r.IsActive,
        (SELECT t.PartyTypeID,t.IsActive,ct.DisplayName FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID WHERE t.RuleID=r.RuleID AND t.DeletedAt IS NULL FOR JSON PATH) Types,
        (SELECT a.ActivityID,a.IsActive,ca.DisplayName FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID WHERE a.RuleID=r.RuleID AND a.DeletedAt IS NULL FOR JSON PATH) Activities,
        (SELECT x.PartyID,x.IsActive,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmOrderCustomerRuleParties x JOIN dbo.CrmParties p ON p.PartyID=x.PartyID WHERE x.RuleID=r.RuleID AND x.DeletedAt IS NULL AND x.PartyID<>@PartyID FOR JSON PATH) Customers
    FROM dbo.CrmOrderCustomerRules r JOIN dbo.CrmBrands b ON b.BrandID=r.BrandID
    WHERE r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL AND EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WHERE pb.PartyID=@PartyID AND pb.BrandID=r.BrandID AND pb.IsActive=1) ORDER BY b.Name,r.AccessMode;
    SELECT b.BrandID,b.Name FROM dbo.CrmBrands b JOIN dbo.CrmPartyBrands pb ON pb.BrandID=b.BrandID WHERE b.IsActive=1 AND pb.PartyID=@PartyID AND pb.IsActive=1 ORDER BY b.Name;
    SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
    SELECT a.ActivityID,a.PartyTypeID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
    WHERE a.IsActive=1 AND t.IsActive=1 ORDER BY a.DisplayName;
END
GO
