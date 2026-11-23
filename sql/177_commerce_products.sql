-- Requires the existing CRM brand/category schema and commerce packaging
-- menu, types and templates (173–175). Patch 176 is independent.
IF OBJECT_ID('dbo.CommerceProducts','U') IS NULL
CREATE TABLE dbo.CommerceProducts (
    ProductID int IDENTITY PRIMARY KEY,
    SupplierPartyID int NOT NULL REFERENCES dbo.CrmParties(PartyID),
    ProductCode nvarchar(80) NOT NULL,
    Name nvarchar(200) NOT NULL,
    ShortName nvarchar(100) NULL,
    Barcode nvarchar(100) NULL,
    Description nvarchar(2000) NULL,
    PartyBrandID int NULL REFERENCES dbo.CrmPartyBrands(PartyBrandID),
    ProductCategoryID int NULL REFERENCES dbo.CrmProductCategories(ProductCategoryID),
    IsActive bit NOT NULL,
    TemplateID int NULL REFERENCES dbo.PackagingTemplates(TemplateID),
    CreatedBy int NOT NULL, CreatedAt datetime2 NOT NULL,
    UpdatedBy int NULL, UpdatedAt datetime2 NULL,
    CONSTRAINT UQ_CommerceProducts_Supplier_Code UNIQUE (SupplierPartyID,ProductCode)
);
IF OBJECT_ID('dbo.CommerceProductPackagingLevels','U') IS NULL
CREATE TABLE dbo.CommerceProductPackagingLevels (
    ProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID),
    Position int NOT NULL CHECK (Position BETWEEN 0 AND 7),
    PackagingTypeID int NOT NULL REFERENCES dbo.PackagingTypes(PackagingTypeID),
    Factor int NOT NULL CHECK (Factor BETWEEN 1 AND 1000000),
    CanOrder bit NOT NULL,
    PRIMARY KEY (ProductID,Position),
    UNIQUE (ProductID,PackagingTypeID)
);
IF OBJECT_ID('dbo.CommerceProductFiles','U') IS NULL
BEGIN
    CREATE TABLE dbo.CommerceProductFiles (
        FileID int IDENTITY PRIMARY KEY,
        ProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID),
        IsImage bit NOT NULL,
        IsPrimary bit NOT NULL DEFAULT 0,
        SortOrder int NOT NULL DEFAULT 0 CHECK (SortOrder BETWEEN 0 AND 10),
        OriginalName nvarchar(255) NOT NULL,
        StorageKey varchar(180) NOT NULL UNIQUE,
        MimeType varchar(120) NOT NULL,
        SizeBytes int NOT NULL,
        CreatedBy int NOT NULL, CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
        CONSTRAINT CK_CommerceProductFiles_PrimaryImage CHECK (IsPrimary=0 OR IsImage=1)
    );
    CREATE UNIQUE INDEX UX_CommerceProductFiles_Primary ON dbo.CommerceProductFiles(ProductID) WHERE IsPrimary=1;
    CREATE INDEX IX_CommerceProductFiles_Product ON dbo.CommerceProductFiles(ProductID,IsImage,SortOrder);
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProducts
    @Search nvarchar(200)=NULL,@Party int=NULL,@Brand int=NULL,@Category int=NULL,@Active bit=NULL,
    @Page int=1,@Size int=20,@Sort varchar(12)='name',@Descending bit=0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Pattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Search,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    SELECT p.ProductID,p.ProductCode,p.Name,p.IsActive,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName,
        b.Name BrandName,c.DisplayName CategoryName INTO #Matches
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID
    LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID
    WHERE (@Search IS NULL OR p.Name LIKE @Pattern ESCAPE N'~' OR p.ProductCode LIKE @Pattern ESCAPE N'~')
      AND (@Party IS NULL OR p.SupplierPartyID=@Party) AND (@Brand IS NULL OR b.BrandID=@Brand)
      AND (@Category IS NULL OR p.ProductCategoryID=@Category) AND (@Active IS NULL OR p.IsActive=@Active);
    SELECT COUNT(*) Total FROM #Matches;
    SELECT * FROM #Matches
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             ProductID
    OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProduct @ProductID int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.*,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName,
        NULLIF(TRIM(CONCAT(c.FirstName,N' ',c.LastName)),N'') CreatedByName,
        NULLIF(TRIM(CONCAT(e.FirstName,N' ',e.LastName)),N'') UpdatedByName
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    LEFT JOIN dbo.Users c ON c.UserID=p.CreatedBy LEFT JOIN dbo.Users e ON e.UserID=p.UpdatedBy
    WHERE p.ProductID=@ProductID;
    SELECT l.Position,l.PackagingTypeID,t.Name,l.Factor,l.CanOrder
    FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes t ON t.PackagingTypeID=l.PackagingTypeID
    WHERE l.ProductID=@ProductID ORDER BY l.Position DESC;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (30) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,OfficialName)>0 OR CHARINDEX(@Search,TradeName)>0)
    ORDER BY label,PartyID;
    SELECT pb.PartyBrandID value,b.Name label FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@Party AND pb.IsActive=1 AND b.IsActive=1 ORDER BY b.Name;
    SELECT c.ProductCategoryID value,c.DisplayName label FROM dbo.CrmProductCategories c WHERE c.IsActive=1
      AND (@PartyBrand IS NULL OR EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
        WHERE pc.ProductCategoryID=c.ProductCategoryID AND pc.IsActive=1 AND pb.IsActive=1 AND pb.PartyID=@Party AND pb.PartyBrandID=@PartyBrand))
    ORDER BY c.DisplayName;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceProduct
    @ProductID int,@Party int,@Code nvarchar(80),@Name nvarchar(200),@ShortName nvarchar(100),@Barcode nvarchar(100),
    @Description nvarchar(2000),@PartyBrand int,@Category int,@Active bit,@Actor int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @Code=TRIM(@Code);
    SET @Name=TRIM(@Name);
    IF NULLIF(@Code,N'') IS NULL OR NULLIF(@Name,N'') IS NULL THROW 51170,'Required fields.',1;
    BEGIN TRAN;
    IF @ProductID IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND IsActive=1)
        THROW 51171,'Invalid supplier.',1;
    IF @ProductID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party)
        THROW 51171,'Supplier cannot be changed.',1;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND b.IsActive=1)
        THROW 51172,'Invalid brand.',1;
    IF @Category IS NOT NULL AND (
        NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=@Category AND IsActive=1)
        OR (@PartyBrand IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories WITH(HOLDLOCK)
                    WHERE PartyBrandID=@PartyBrand AND ProductCategoryID=@Category AND IsActive=1)))
        THROW 51172,'Invalid category.',1;
    IF @ProductID IS NULL
    BEGIN
        INSERT dbo.CommerceProducts(SupplierPartyID,ProductCode,Name,ShortName,Barcode,Description,PartyBrandID,ProductCategoryID,IsActive,CreatedBy,CreatedAt)
        VALUES (@Party,@Code,@Name,@ShortName,@Barcode,@Description,@PartyBrand,@Category,@Active,@Actor,SYSDATETIME());
        SET @ProductID=CONVERT(int,SCOPE_IDENTITY());
        INSERT dbo.CommerceProductPackagingLevels(ProductID,Position,PackagingTypeID,Factor,CanOrder)
        SELECT @ProductID,0,PackagingTypeID,1,1 FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
        IF @@ROWCOUNT<>1 THROW 51173,'Base unit is missing.',1;
    END
    ELSE
        UPDATE dbo.CommerceProducts SET ProductCode=@Code,Name=@Name,ShortName=@ShortName,Barcode=@Barcode,Description=@Description,
            PartyBrandID=@PartyBrand,ProductCategoryID=@Category,IsActive=@Active,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME()
        WHERE ProductID=@ProductID;
    COMMIT;
    SELECT @ProductID ProductID;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SetCommerceProductPackaging
    @ProductID int,@TemplateID int,@Replace bit,@Orderable nvarchar(max),@Actor int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF ISNULL(ISJSON(@Orderable,ARRAY),0)<>1 THROW 51173,'Invalid orderable levels.',1;
    BEGIN TRAN;
    IF NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID)
        THROW 51174,'Product not found.',1;
    DECLARE @Levels TABLE(Position int PRIMARY KEY, PackagingTypeID int, Factor int);
    IF @Replace=0
        INSERT @Levels SELECT Position,PackagingTypeID,Factor FROM dbo.CommerceProductPackagingLevels WHERE ProductID=@ProductID;
    ELSE IF @TemplateID IS NULL
        INSERT @Levels SELECT 0,PackagingTypeID,1 FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.PackagingTemplates WITH(UPDLOCK,HOLDLOCK) WHERE TemplateID=@TemplateID AND IsActive=1)
            THROW 51173,'Invalid packaging template.',1;
        INSERT @Levels SELECT Position,PackagingTypeID,Factor FROM dbo.PackagingTemplateLevels WHERE TemplateID=@TemplateID;
        UPDATE dbo.PackagingTemplates SET FirstUsedAt=SYSDATETIME(),FirstUsedBy=@Actor
        WHERE TemplateID=@TemplateID AND FirstUsedAt IS NULL;
    END;
    IF NOT EXISTS (SELECT 1 FROM @Levels l JOIN dbo.PackagingTypes t ON t.PackagingTypeID=l.PackagingTypeID
                   WHERE l.Position=0 AND l.Factor=1 AND t.IsBase=1)
        OR EXISTS (SELECT 1 FROM OPENJSON(@Orderable) j WHERE j.type<>2 OR NOT EXISTS (SELECT 1 FROM @Levels l WHERE l.Position=TRY_CONVERT(int,j.value)))
        THROW 51173,'Invalid packaging levels.',1;
    DELETE FROM dbo.CommerceProductPackagingLevels WHERE ProductID=@ProductID;
    INSERT dbo.CommerceProductPackagingLevels(ProductID,Position,PackagingTypeID,Factor,CanOrder)
    SELECT @ProductID,l.Position,l.PackagingTypeID,l.Factor,
        CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(@Orderable) j WHERE TRY_CONVERT(int,j.value)=l.Position) THEN 1 ELSE 0 END
    FROM @Levels l;
    UPDATE dbo.CommerceProducts SET TemplateID=CASE WHEN @Replace=1 THEN @TemplateID ELSE TemplateID END,
        UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE ProductID=@ProductID;
    COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProductFiles @ProductID int,@FileID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND (@FileID IS NULL OR FileID=@FileID)
    ORDER BY IsImage DESC,SortOrder,FileID;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommerceProductFile
    @ProductID int,@Action varchar(12),@Actor int,@FileID int=NULL,@IsImage bit=NULL,
    @OriginalName nvarchar(255)=NULL,@StorageKey varchar(180)=NULL,@Mime varchar(120)=NULL,@Size int=NULL,@Images nvarchar(max)=NULL,@Primary int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    IF NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID)
        THROW 51174,'Product not found.',1;
    DECLARE @Removed varchar(180);
    IF @Action='add'
    BEGIN
        DECLARE @Count int=(SELECT COUNT(*) FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND IsImage=1);
        IF @IsImage=1 AND @Count>=10 THROW 51175,'Too many images.',1;
        INSERT dbo.CommerceProductFiles(ProductID,IsImage,IsPrimary,SortOrder,OriginalName,StorageKey,MimeType,SizeBytes,CreatedBy)
        VALUES (@ProductID,@IsImage,IIF(@IsImage=1 AND @Count=0,1,0),IIF(@IsImage=1,@Count+1,0),@OriginalName,@StorageKey,@Mime,@Size,@Actor);
    END
    ELSE IF @Action='delete'
    BEGIN
        DECLARE @WasPrimary bit;
        SELECT @Removed=StorageKey,@WasPrimary=IsPrimary FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND FileID=@FileID;
        IF @Removed IS NULL THROW 51174,'File not found.',1;
        DELETE FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND FileID=@FileID;
        IF @WasPrimary=1
            UPDATE dbo.CommerceProductFiles SET IsPrimary=1 WHERE FileID=(SELECT TOP(1) FileID FROM dbo.CommerceProductFiles
                WHERE ProductID=@ProductID AND IsImage=1 ORDER BY SortOrder,FileID);
        ;WITH Images AS (SELECT SortOrder,ROW_NUMBER() OVER(ORDER BY SortOrder,FileID) Position FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND IsImage=1)
        UPDATE Images SET SortOrder=Position;
    END
    ELSE IF @Action='images'
    BEGIN
        IF ISNULL(ISJSON(@Images,ARRAY),0)<>1 THROW 51175,'Invalid image order.',1;
        DECLARE @Orders TABLE(FileID int PRIMARY KEY,Position int);
        INSERT @Orders SELECT TRY_CONVERT(int,value),CONVERT(int,[key])+1 FROM OPENJSON(@Images);
        IF @Primary IS NULL OR NOT EXISTS (SELECT 1 FROM @Orders WHERE FileID=@Primary)
          OR (SELECT COUNT(*) FROM @Orders)<>(SELECT COUNT(*) FROM dbo.CommerceProductFiles WHERE ProductID=@ProductID AND IsImage=1)
          OR EXISTS (SELECT 1 FROM @Orders o WHERE NOT EXISTS (SELECT 1 FROM dbo.CommerceProductFiles f WHERE f.ProductID=@ProductID AND f.FileID=o.FileID AND f.IsImage=1))
            THROW 51175,'Invalid image order.',1;
        UPDATE dbo.CommerceProductFiles SET IsPrimary=0 WHERE ProductID=@ProductID AND IsPrimary=1;
        UPDATE f SET SortOrder=o.Position,IsPrimary=IIF(f.FileID=@Primary,1,0)
        FROM dbo.CommerceProductFiles f JOIN @Orders o ON o.FileID=f.FileID WHERE f.ProductID=@ProductID;
    END
    ELSE THROW 51175,'Invalid file action.',1;
    UPDATE dbo.CommerceProducts SET UpdatedBy=@Actor,UpdatedAt=SYSDATETIME() WHERE ProductID=@ProductID;
    COMMIT;
    SELECT @Removed StorageKey;
END
GO
DECLARE @Parent int=(SELECT ParentID FROM dbo.Menu WHERE Url=N'/commerce/packaging' AND IsActive=1);
IF @Parent IS NULL THROW 51176,'Commerce menu is missing.',1;
IF NOT EXISTS (SELECT 1 FROM dbo.Menu WHERE Url=N'/commerce/products')
    EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'تعریف کالا',@MenuKind=N'PAGE',@Url=N'/commerce/products',@Icon=N'AppstoreOutlined',@SortOrder=2;
DECLARE @Menu int=(SELECT MenuID FROM dbo.Menu WHERE Url=N'/commerce/products' AND ParentID=@Parent AND IsActive=1);
IF @Menu IS NULL THROW 51176,'Product menu is missing.',1;
INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT 1,@Menu,1,1 WHERE EXISTS (SELECT 1 FROM dbo.Roles WHERE RoleID=1 AND IsActive=1)
AND NOT EXISTS (SELECT 1 FROM dbo.RoleMenus WHERE RoleID=1 AND MenuID=@Menu);
GO
