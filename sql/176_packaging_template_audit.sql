-- Requires patch 175. Existing creation data is unknown and remains NULL.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID('dbo.PackagingTemplates','U') IS NULL
    THROW 51104, 'PackagingTemplates is missing. Install patch 175 first.', 1;
IF COL_LENGTH('dbo.PackagingTemplates','CreatedBy') IS NULL
    ALTER TABLE dbo.PackagingTemplates ADD CreatedBy int NULL;
IF COL_LENGTH('dbo.PackagingTemplates','CreatedAt') IS NULL
    ALTER TABLE dbo.PackagingTemplates ADD CreatedAt datetime2(0) NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetPackagingTemplates
AS
BEGIN
    SET NOCOUNT ON;
    SELECT t.TemplateID,t.Name,t.IsActive,t.FirstUsedAt,t.CreatedAt,t.UpdatedAt,
        NULLIF(TRIM(CONCAT(creator.FirstName,N' ',creator.LastName)),N'') AS CreatedByName,
        NULLIF(TRIM(CONCAT(editor.FirstName,N' ',editor.LastName)),N'') AS UpdatedByName,
        (SELECT l.PackagingTypeID,l.Factor,p.Name
         FROM dbo.PackagingTemplateLevels l JOIN dbo.PackagingTypes p ON p.PackagingTypeID=l.PackagingTypeID
         WHERE l.TemplateID=t.TemplateID ORDER BY l.Position FOR JSON PATH) AS Levels
    FROM dbo.PackagingTemplates t
    LEFT JOIN dbo.Users creator ON creator.UserID=t.CreatedBy
    LEFT JOIN dbo.Users editor ON editor.UserID=t.UpdatedBy
    ORDER BY t.Name;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SavePackagingTemplate
    @TemplateID int=NULL,@Name nvarchar(120)=NULL,@IsActive bit,
    @Levels nvarchar(max)=NULL,@UserID int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @Name=NULLIF(TRIM(@Name),N'');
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
    DECLARE @locked bit,@exists bit,@base int;
    IF @TemplateID IS NOT NULL
    BEGIN
        SELECT @exists=1,@locked=CASE WHEN FirstUsedAt IS NULL THEN 0 ELSE 1 END
        FROM dbo.PackagingTemplates WITH(UPDLOCK,HOLDLOCK) WHERE TemplateID=@TemplateID;
        IF @exists IS NULL THROW 51102,'Template not found.',1;
        IF @locked=1 AND (@Name IS NOT NULL OR @Levels IS NOT NULL) THROW 51103,'Template is locked.',1;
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
    IF @TemplateID IS NULL
    BEGIN
        DECLARE @createdAt datetime2(0)=SYSDATETIME();
        INSERT dbo.PackagingTemplates(Name,IsActive,UpdatedBy,UpdatedAt,CreatedBy,CreatedAt)
        VALUES(@Name,@IsActive,@UserID,@createdAt,@UserID,@createdAt);
        SET @TemplateID=SCOPE_IDENTITY();
    END
    ELSE
        UPDATE dbo.PackagingTemplates SET Name=COALESCE(@Name,Name),IsActive=@IsActive,
               UpdatedBy=@UserID,UpdatedAt=SYSDATETIME() WHERE TemplateID=@TemplateID;
    IF @Levels IS NOT NULL
    BEGIN
        DELETE dbo.PackagingTemplateLevels WHERE TemplateID=@TemplateID;
        INSERT dbo.PackagingTemplateLevels VALUES(@TemplateID,0,@base,1);
        INSERT dbo.PackagingTemplateLevels SELECT @TemplateID,Position,PackagingTypeID,Factor FROM @levelsTable;
    END;
    COMMIT;
END
GO
