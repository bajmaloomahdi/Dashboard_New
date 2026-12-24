-- Patch 264: rename an existing packaging template without changing its structure.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
ALTER PROCEDURE dbo.sp_SavePackagingTemplate
    @TemplateID int=NULL,@Name nvarchar(120)=NULL,@IsActive bit,
    @Levels nvarchar(max)=NULL,@UserID int,
    @RenameOnly bit=0,@ExpectedVersion varchar(64)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @RenameOnly=1
    BEGIN
        DECLARE @Whitespace nvarchar(10)=N' '+NCHAR(9)+NCHAR(10)+NCHAR(11)+NCHAR(12)+NCHAR(13)+NCHAR(160);
        SET @Name=NULLIF(TRIM(@Whitespace FROM @Name),N'');
        IF @TemplateID IS NULL OR @Name IS NULL OR @IsActive IS NOT NULL OR @Levels IS NOT NULL OR @ExpectedVersion IS NULL
            THROW 51100,'Rename requires an existing template, name, and version.',1;
    END
    ELSE SET @Name=NULLIF(TRIM(@Name),N'');

    DECLARE @levelsTable table(Position int,PackagingTypeID int,Factor int);
    IF @Levels IS NOT NULL
    BEGIN
        IF ISJSON(@Levels,ARRAY)<>1 THROW 51100,'Invalid levels.',1;
        INSERT @levelsTable
        SELECT CONVERT(int,j.[key])+1,TRY_CONVERT(int,JSON_VALUE(j.value,'$.packagingTypeId')),
               TRY_CONVERT(int,JSON_VALUE(j.value,'$.factor'))
        FROM OPENJSON(@Levels) j;
        IF (SELECT COUNT(*) FROM @levelsTable) NOT BETWEEN 1 AND 7
           OR EXISTS(SELECT 1 FROM @levelsTable WHERE PackagingTypeID IS NULL OR Factor IS NULL OR Factor NOT BETWEEN 1 AND 1000000)
           OR EXISTS(SELECT 1 FROM @levelsTable GROUP BY PackagingTypeID HAVING COUNT(*)>1)
           THROW 51100,'Invalid levels.',1;
        DECLARE @total decimal(38,0)=1,@factor int,@position int=1;
        WHILE @position <= (SELECT COUNT(*) FROM @levelsTable)
        BEGIN
            SELECT @factor=Factor FROM @levelsTable WHERE Position=@position;
            SET @total=@total*@factor;
            IF @total>1000000000000 THROW 51100,'Conversion total exceeds limit.',1;
            SET @position+=1;
        END;
    END;
    BEGIN TRAN;
    IF @RenameOnly=1
    BEGIN
        DECLARE @AccessLock int;
        EXEC @AccessLock=sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
            @LockOwner='Transaction', @LockTimeout=10000;
        IF @AccessLock<0 THROW 51640,'Access policy lock unavailable.',1;
        IF NOT EXISTS (
            SELECT 1
            FROM dbo.Users u
            JOIN dbo.UserRoles ur ON ur.UserID=u.UserID AND ur.IsActive=1
            JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
            JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
            JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
            WHERE u.UserID=@UserID AND u.IsActive=1 AND u.IsLocked=0
              AND TRIM(N'/' FROM m.Url) COLLATE Latin1_General_100_BIN2=N'commerce/packaging'
        ) THROW 51105,'Packaging management is not permitted.',1;
    END;

    DECLARE @locked bit,@exists bit,@base int,@previousUpdate datetime2(0),@nextUpdate datetime2(0);
    IF @TemplateID IS NOT NULL
    BEGIN
        SELECT @exists=1,@locked=CASE WHEN FirstUsedAt IS NULL THEN 0 ELSE 1 END,
               @previousUpdate=UpdatedAt
        FROM dbo.PackagingTemplates WITH(UPDLOCK,HOLDLOCK) WHERE TemplateID=@TemplateID;
        IF @exists IS NULL THROW 51102,'Template not found.',1;
        IF @RenameOnly=1
        BEGIN
            DECLARE @currentVersion varchar(19)=COALESCE(CONVERT(varchar(19),@previousUpdate,126),'0');
            IF DATALENGTH(@ExpectedVersion)<>DATALENGTH(@currentVersion) OR @ExpectedVersion<>@currentVersion
                THROW 51106,'Template version is stale.',1;
        END;
        IF ISNULL(@RenameOnly,0)=0 AND @locked=1 AND (@Name IS NOT NULL OR @Levels IS NOT NULL)
            THROW 51103,'Template is locked.',1;
    END;
    IF @TemplateID IS NULL OR @Levels IS NOT NULL
    BEGIN
        IF @Name IS NULL OR @Levels IS NULL THROW 51100,'Name and levels are required.',1;
        SELECT @base=PackagingTypeID FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
        IF @base IS NULL OR EXISTS(
            SELECT 1 FROM @levelsTable l LEFT JOIN dbo.PackagingTypes p WITH(HOLDLOCK) ON p.PackagingTypeID=l.PackagingTypeID
            WHERE p.PackagingTypeID IS NULL OR p.IsActive=0 OR p.IsBase=1
        ) THROW 51100,'Invalid packaging type.',1;
    END;
    IF @Name IS NOT NULL AND EXISTS(
        SELECT 1 FROM dbo.PackagingTemplates WITH(UPDLOCK,HOLDLOCK)
        WHERE Name=@Name AND (@TemplateID IS NULL OR TemplateID<>@TemplateID)
    ) THROW 51101,'Duplicate template name.',1;
    -- UpdatedAt is the existing version source. Advance it even when two saves occur in the same second.
    SET @nextUpdate=SYSDATETIME();
    IF @nextUpdate<=@previousUpdate SET @nextUpdate=DATEADD(second,1,@previousUpdate);

    IF @RenameOnly=1
    BEGIN
        UPDATE dbo.PackagingTemplates
        SET Name=@Name,UpdatedBy=@UserID,UpdatedAt=@nextUpdate
        WHERE TemplateID=@TemplateID;
    END
    ELSE IF @TemplateID IS NULL
    BEGIN
        DECLARE @createdAt datetime2(0)=SYSDATETIME();
        INSERT dbo.PackagingTemplates(Name,IsActive,UpdatedBy,UpdatedAt,CreatedBy,CreatedAt)
        VALUES(@Name,@IsActive,@UserID,@createdAt,@UserID,@createdAt);
        SET @TemplateID=SCOPE_IDENTITY();
    END
    ELSE
        UPDATE dbo.PackagingTemplates SET Name=COALESCE(@Name,Name),IsActive=@IsActive,
               UpdatedBy=@UserID,UpdatedAt=@nextUpdate WHERE TemplateID=@TemplateID;
    IF @Levels IS NOT NULL
    BEGIN
        DELETE dbo.PackagingTemplateLevels WHERE TemplateID=@TemplateID;
        INSERT dbo.PackagingTemplateLevels VALUES(@TemplateID,0,@base,1);
        INSERT dbo.PackagingTemplateLevels SELECT @TemplateID,Position,PackagingTypeID,Factor FROM @levelsTable;
    END;
    COMMIT;
END
GO
