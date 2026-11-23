-- Order-customer access uses existing CRM brands, parties, classifications and person identities.
IF OBJECT_ID('dbo.CrmCustomerMarketers','U') IS NULL
BEGIN
    CREATE TABLE dbo.CrmCustomerMarketers (
        AssignmentID int IDENTITY PRIMARY KEY,
        BrandID int NOT NULL REFERENCES dbo.CrmBrands(BrandID),
        PartyID int NOT NULL REFERENCES dbo.CrmParties(PartyID),
        CrmPersonID int NOT NULL REFERENCES dbo.CrmPersons(PersonID),
        IsActive bit NOT NULL,
        CreatedBy int NOT NULL REFERENCES dbo.Users(UserID),
        CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
        UpdatedBy int NULL REFERENCES dbo.Users(UserID), UpdatedAt datetime2 NULL
    );
    CREATE UNIQUE INDEX UX_CrmCustomerMarketers_Active ON dbo.CrmCustomerMarketers(BrandID,PartyID) WHERE IsActive=1;
END;
IF OBJECT_ID('dbo.CrmOrderCustomerRules','U') IS NULL
BEGIN
    CREATE TABLE dbo.CrmOrderCustomerRules (
        RuleID int IDENTITY PRIMARY KEY,
        CrmPersonID int NOT NULL REFERENCES dbo.CrmPersons(PersonID),
        BrandID int NOT NULL REFERENCES dbo.CrmBrands(BrandID),
        AccessMode varchar(10) NOT NULL CHECK(AccessMode IN ('OWN','CLASSIFIED','ALL')),
        IsActive bit NOT NULL, DeletedAt datetime2 NULL,
        CreatedBy int NOT NULL REFERENCES dbo.Users(UserID), CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
        UpdatedBy int NULL REFERENCES dbo.Users(UserID), UpdatedAt datetime2 NULL
    );
    CREATE UNIQUE INDEX UX_CrmOrderCustomerRules_Mode ON dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,AccessMode) WHERE DeletedAt IS NULL;
    CREATE TABLE dbo.CrmOrderCustomerRuleTypes (
        RuleID int NOT NULL REFERENCES dbo.CrmOrderCustomerRules(RuleID),
        PartyTypeID int NOT NULL REFERENCES dbo.CrmPartyTypes(PartyTypeID), PRIMARY KEY(RuleID,PartyTypeID)
    );
    CREATE TABLE dbo.CrmOrderCustomerRuleActivities (
        RuleID int NOT NULL REFERENCES dbo.CrmOrderCustomerRules(RuleID),
        ActivityID int NOT NULL REFERENCES dbo.CrmActivities(ActivityID), PRIMARY KEY(RuleID,ActivityID)
    );
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_RequireOrderCustomerManager @Actor int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID JOIN dbo.RolePermissions rp ON rp.RoleID=r.RoleID
        JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID
        WHERE ur.UserID=@Actor AND ur.IsActive=1 AND r.IsActive=1 AND rp.IsActive=1 AND rp.CanAccess=1 AND p.IsActive=1
          AND p.PermissionCode=N'CRM_MANAGE_PARTIES') THROW 51240,'Permission denied.',1;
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
        (SELECT PartyTypeID FROM dbo.CrmOrderCustomerRuleTypes t WHERE t.RuleID=r.RuleID FOR JSON PATH) Types,
        (SELECT ActivityID FROM dbo.CrmOrderCustomerRuleActivities a WHERE a.RuleID=r.RuleID FOR JSON PATH) Activities
    FROM dbo.CrmOrderCustomerRules r JOIN dbo.CrmBrands b ON b.BrandID=r.BrandID
    WHERE r.CrmPersonID=@PersonID AND r.DeletedAt IS NULL ORDER BY b.Name,r.AccessMode;
    SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
    SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
    SELECT a.ActivityID,a.PartyTypeID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
    WHERE a.IsActive=1 AND t.IsActive=1 ORDER BY a.DisplayName;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveOrderCustomerRule
    @Actor int,@PersonID int,@PartyID int,@RuleID int=NULL,@BrandID int=NULL,@Mode varchar(10)=NULL,
    @Types nvarchar(max)=N'[]',@Activities nvarchar(max)=N'[]',@Active bit=1,@Action varchar(8)='SAVE'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    BEGIN TRAN;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyPersonRelations WITH(HOLDLOCK) WHERE PersonID=@PersonID AND PartyID=@PartyID AND IsActive=1)
        THROW 51241,'Invalid active CRM relationship.',1;
    IF @RuleID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules WITH(UPDLOCK,HOLDLOCK)
        WHERE RuleID=@RuleID AND CrmPersonID=@PersonID AND DeletedAt IS NULL) THROW 51241,'Rule not found.',1;
    IF @Action='DELETE' AND @RuleID IS NOT NULL
        UPDATE dbo.CrmOrderCustomerRules SET DeletedAt=SYSDATETIME(),IsActive=0,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    ELSE IF @Action='TOGGLE' AND @RuleID IS NOT NULL
        UPDATE dbo.CrmOrderCustomerRules SET IsActive=@Active,UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
    ELSE IF @Action='SAVE'
    BEGIN
        IF @Mode IS NULL OR @Mode NOT IN ('OWN','CLASSIFIED','ALL')
          OR NOT EXISTS(SELECT 1 FROM dbo.CrmBrands WHERE BrandID=@BrandID AND IsActive=1)
          OR ISNULL(ISJSON(@Types,ARRAY),0)<>1 OR ISNULL(ISJSON(@Activities,ARRAY),0)<>1
            THROW 51241,'Invalid brand or access criteria.',1;
        IF (@Mode='CLASSIFIED' AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Types)) AND NOT EXISTS(SELECT 1 FROM OPENJSON(@Activities)))
          OR (@Mode<>'CLASSIFIED' AND (EXISTS(SELECT 1 FROM OPENJSON(@Types)) OR EXISTS(SELECT 1 FROM OPENJSON(@Activities))))
          OR EXISTS(SELECT 1 FROM OPENJSON(@Types) j WHERE j.type<>2 OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
          OR EXISTS(SELECT 1 FROM OPENJSON(@Activities) j WHERE j.type<>2 OR NOT EXISTS(SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID WHERE a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1 AND t.IsActive=1))
            THROW 51241,'Invalid classification selection.',1;
        IF @RuleID IS NULL
        BEGIN
            INSERT dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,AccessMode,IsActive,CreatedBy) VALUES(@PersonID,@BrandID,@Mode,@Active,@Actor);
            SET @RuleID=CONVERT(int,SCOPE_IDENTITY());
        END
        ELSE UPDATE dbo.CrmOrderCustomerRules SET BrandID=@BrandID,AccessMode=@Mode,IsActive=@Active,
            UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE RuleID=@RuleID;
        DELETE dbo.CrmOrderCustomerRuleTypes WHERE RuleID=@RuleID;
        DELETE dbo.CrmOrderCustomerRuleActivities WHERE RuleID=@RuleID;
        INSERT dbo.CrmOrderCustomerRuleTypes SELECT DISTINCT @RuleID,TRY_CONVERT(int,value) FROM OPENJSON(@Types);
        INSERT dbo.CrmOrderCustomerRuleActivities SELECT DISTINCT @RuleID,TRY_CONVERT(int,value) FROM OPENJSON(@Activities);
    END
    ELSE THROW 51241,'Invalid action.',1;
    COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_GetCustomerMarketers @Actor int,@PartyID int
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    SELECT b.BrandID,b.Name,m.AssignmentID,m.CrmPersonID,TRIM(CONCAT(p.FirstName,N' ',p.LastName)) PersonName
    FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    LEFT JOIN dbo.CrmCustomerMarketers m ON m.BrandID=b.BrandID AND m.PartyID=pb.PartyID AND m.IsActive=1
    LEFT JOIN dbo.CrmPersons p ON p.PersonID=m.CrmPersonID
    WHERE pb.PartyID=@PartyID AND pb.IsActive=1 ORDER BY b.Name;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_Crm_SaveCustomerMarketer
    @Actor int,@PartyID int,@BrandID int,@PersonID int=NULL,@ExpectedAssignmentID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    EXEC dbo.sp_Crm_RequireOrderCustomerManager @Actor;
    BEGIN TRAN;
    IF NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
        JOIN dbo.CrmParties p ON p.PartyID=pb.PartyID AND p.IsActive=1
        WHERE pb.BrandID=@BrandID AND pb.PartyID=@PartyID AND pb.IsActive=1)
        THROW 51241,'Customer and brand are not linked.',1;
    IF @PersonID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmPersons WITH(HOLDLOCK)
        WHERE PersonID=@PersonID AND IsActive=1 AND CooperationEndedAt IS NULL)
        THROW 51241,'Inactive or unknown marketer.',1;
    DECLARE @Current int,@CurrentPerson int;
    SELECT @Current=AssignmentID,@CurrentPerson=CrmPersonID FROM dbo.CrmCustomerMarketers WITH(UPDLOCK,HOLDLOCK)
    WHERE BrandID=@BrandID AND PartyID=@PartyID AND IsActive=1;
    IF ISNULL(@Current,0)<>ISNULL(@ExpectedAssignmentID,0) THROW 51242,'Assignment changed concurrently.',1;
    IF ISNULL(@CurrentPerson,0)<>ISNULL(@PersonID,0)
    BEGIN
        UPDATE dbo.CrmCustomerMarketers SET IsActive=0,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE AssignmentID=@Current;
        IF @PersonID IS NOT NULL INSERT dbo.CrmCustomerMarketers(BrandID,PartyID,CrmPersonID,IsActive,CreatedBy)
            VALUES(@BrandID,@PartyID,@PersonID,1,@Actor);
    END;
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
    FROM dbo.CrmParties p JOIN dbo.CrmPartyBrands pb ON pb.PartyID=p.PartyID AND pb.BrandID=@BrandID AND pb.IsActive=1
    JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
    LEFT JOIN dbo.CrmCustomerMarketers m ON m.PartyID=p.PartyID AND m.BrandID=@BrandID AND m.IsActive=1
    WHERE p.IsActive=1 AND p.CooperationEndedAt IS NULL AND (@PartyID IS NULL OR p.PartyID=@PartyID)
      AND (@Search IS NULL OR CHARINDEX(@Search,p.OfficialName)>0 OR CHARINDEX(@Search,p.TradeName)>0)
      AND EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRules r WHERE r.CrmPersonID=@PersonID AND r.BrandID=@BrandID AND r.IsActive=1 AND r.DeletedAt IS NULL AND (
        r.AccessMode='ALL' OR (r.AccessMode='OWN' AND (m.AssignmentID IS NULL OR m.CrmPersonID=@PersonID))
        OR (r.AccessMode='CLASSIFIED'
           AND (NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes t WHERE t.RuleID=r.RuleID)
             OR EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleTypes t JOIN dbo.CrmPartyClassifications c ON c.PartyTypeID=t.PartyTypeID
                        JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=t.PartyTypeID AND ct.IsActive=1 WHERE t.RuleID=r.RuleID AND c.PartyID=p.PartyID AND c.IsActive=1))
           AND (NOT EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities a WHERE a.RuleID=r.RuleID)
             OR EXISTS(SELECT 1 FROM dbo.CrmOrderCustomerRuleActivities a JOIN dbo.CrmPartyClassifications c ON c.ActivityID=a.ActivityID
                        JOIN dbo.CrmActivities ca ON ca.ActivityID=a.ActivityID AND ca.IsActive=1 JOIN dbo.CrmPartyTypes ct ON ct.PartyTypeID=ca.PartyTypeID AND ct.IsActive=1
                        WHERE a.RuleID=r.RuleID AND c.PartyID=p.PartyID AND c.IsActive=1)))))
    ORDER BY DisplayName,p.PartyID;
END
GO
