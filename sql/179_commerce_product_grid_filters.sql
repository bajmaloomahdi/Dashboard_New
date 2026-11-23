-- Requires patch 177.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceProducts
    @Search nvarchar(200)=NULL,@Party int=NULL,@Brand int=NULL,@Category int=NULL,@Active bit=NULL,
    @Page int=1,@Size int=20,@Sort varchar(12)='name',@Descending bit=0,
    @GridFilters nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Pattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Search,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    DECLARE @Code nvarchar(200)=NULLIF(TRIM(JSON_VALUE(@GridFilters,'$.code')),N'');
    DECLARE @Name nvarchar(200)=NULLIF(TRIM(JSON_VALUE(@GridFilters,'$.name')),N'');
    DECLARE @CodePattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Code,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    DECLARE @NamePattern nvarchar(402)=N'%'+REPLACE(REPLACE(REPLACE(REPLACE(@Name,N'~',N'~~'),N'%',N'~%'),N'_',N'~_'),N'[',N'~[')+N'%';
    SELECT p.ProductID,p.ProductCode,p.Name,p.IsActive,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName,
        b.Name BrandName,c.DisplayName CategoryName INTO #Matches
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    LEFT JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID
    LEFT JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    LEFT JOIN dbo.CrmProductCategories c ON c.ProductCategoryID=p.ProductCategoryID
    WHERE (@Search IS NULL OR p.Name LIKE @Pattern ESCAPE N'~' OR p.ProductCode LIKE @Pattern ESCAPE N'~')
      AND (@Party IS NULL OR p.SupplierPartyID=@Party) AND (@Brand IS NULL OR b.BrandID=@Brand)
      AND (@Category IS NULL OR p.ProductCategoryID=@Category) AND (@Active IS NULL OR p.IsActive=@Active)
      AND (@Code IS NULL OR p.ProductCode LIKE @CodePattern ESCAPE N'~')
      AND (@Name IS NULL OR p.Name LIKE @NamePattern ESCAPE N'~')
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.party'))
           OR p.SupplierPartyID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@GridFilters,'$.party')))
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.brand'))
           OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@GridFilters,'$.brand')))
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.category'))
           OR p.ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@GridFilters,'$.category')))
      AND (NOT EXISTS (SELECT 1 FROM OPENJSON(@GridFilters,'$.active'))
           OR p.IsActive IN (SELECT TRY_CONVERT(bit,value) FROM OPENJSON(@GridFilters,'$.active')));
    SELECT COUNT(*) Total FROM #Matches;
    SELECT * FROM #Matches
    ORDER BY CASE WHEN @Descending=0 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END,
             CASE WHEN @Descending=1 THEN CASE @Sort WHEN 'code' THEN ProductCode WHEN 'supplier' THEN SupplierName WHEN 'brand' THEN BrandName WHEN 'category' THEN CategoryName WHEN 'active' THEN CONVERT(nvarchar(1),IsActive) ELSE Name END END DESC,
             ProductID
    OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
END
GO
