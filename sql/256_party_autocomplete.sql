-- Patch 256: scoped and bounded party autocomplete, with matching write validation.
ALTER PROCEDURE dbo.sp_SearchCrmPartiesForContractor
    @SearchText nvarchar(200)=NULL, @Size int=50, @RequireOngoingCooperation bit=0
AS
BEGIN
    SET NOCOUNT ON;
    -- عمداً فقط همین چند ستونِ لازم برایِ Autocomplete — نه کلِ خروجیِ sp_Crm_GetParties
    -- (بدونِ Countِ برند/آدرس/تماس و…)، چون این مسیر مخصوصِ کاربرانی است که دسترسیِ
    -- کاملِ CRM را ندارند و فقط حقِ انتخابِ طرف‌حساب برایِ پیمانکارِ پروژه را دارند.
    IF @Size IS NULL OR @Size NOT BETWEEN 1 AND 50 THROW 51293,'Invalid party search size.',1;
    DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@SearchText),N'');
    SELECT TOP (@Size)
        p.PartyID,
        p.OfficialName,
        p.TradeName,
        p.IdentifierNumber,
        p.PartyNature,
        p.IsActive
    FROM dbo.CrmParties p
    WHERE p.IsActive = 1
      AND (ISNULL(@RequireOngoingCooperation,0)=0 OR p.CooperationEndedAt IS NULL)
      AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.IdentifierNumber,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),p.PartyID))>0)
    ORDER BY p.OfficialName,p.PartyID;
END
GO

ALTER PROCEDURE dbo.sp_Crm_ListOrderRuleCandidates @Actor int,@PartyID int,@PersonID int,@BrandID int=NULL,@Search nvarchar(150)=NULL ,@OperationContext bit=0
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
 OR (@BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1 WHERE pb.PartyID=@PartyID AND pb.BrandID=@BrandID AND pb.IsActive=1 AND pb.CommercialRelationship IN ('SUPPLIER','SALES_AGENT')))
 THROW 51241,'Invalid source party or brand.',1;
 DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
 SELECT TOP(50) p.PartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) DisplayName FROM dbo.CrmParties p
 WHERE p.PartyID<>@PartyID AND p.IsActive=1 AND p.CooperationEndedAt IS NULL
 AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),p.PartyID))>0)
 ORDER BY DisplayName,p.PartyID;
END
GO

ALTER PROCEDURE dbo.sp_GetCommerceProductLookups @Search nvarchar(150)=NULL,@Party int=NULL,@PartyBrand int=NULL,@Actor int=NULL,@SuppliersOnly bit=0,@PartySize int=30
AS
BEGIN
    SET NOCOUNT ON;
    IF @Actor IS NOT NULL AND dbo.fn_CommerceProductHasAccess(@Actor,N'COMMERCE_PRODUCT_VIEW')=0 THROW 51177,'Product permission denied.',1;
    IF @PartySize IS NULL OR @PartySize NOT BETWEEN 1 AND 50 THROW 51293,'Invalid party search size.',1;
    DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
    SELECT TOP (@PartySize) PartyID value,COALESCE(NULLIF(TradeName,N''),OfficialName) label FROM dbo.CrmParties
    WHERE IsActive=1 AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),PartyID))>0)
      AND (CommercialRole IS NULL OR CommercialRole='SUPPLIER' OR EXISTS (
          SELECT 1 FROM dbo.CrmPartyBrands legacy WHERE legacy.PartyID=CrmParties.PartyID
              AND legacy.IsActive=1 AND (legacy.CommercialRelationship IS NULL OR (CrmParties.CommercialRole='SALES_AGENT' AND legacy.CommercialRelationship='SUPPLIER'))))
    ORDER BY label,PartyID;
    IF @SuppliersOnly=1 RETURN;
    IF @Actor IS NULL
    BEGIN
    SELECT pb.PartyBrandID value,b.Name label FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID
    WHERE pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1 ORDER BY b.Name;
    END
    ELSE
    BEGIN
      SELECT pb.PartyBrandID value,b.Name label,pb.BrandID,pb.CommercialRelationship,pb.IsActive LinkActive,b.IsActive BrandActive,
        party.CommercialRole,party.IsActive SupplierActive,party.CooperationEndedAt,
        CONVERT(varchar(18),CONVERT(binary(8),pb.CommercialVersion),1) CommercialVersion,
        CONVERT(bit,CASE WHEN NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,N'CRM_MANAGE_PARTIES')) THEN 0 ELSE 1 END) CanManageRelationship,
        CONVERT(bit,CASE WHEN pb.IsActive=1 AND b.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER') THEN 1 ELSE 0 END) Selectable
      FROM dbo.CrmPartyBrands pb JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID JOIN dbo.CrmParties party ON party.PartyID=pb.PartyID
      WHERE pb.PartyID=@Party AND ((pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER') AND b.IsActive=1) OR pb.PartyBrandID=@PartyBrand)
      ORDER BY b.Name,pb.PartyBrandID;
    END;
    SELECT c.ProductCategoryID value,c.DisplayName label FROM dbo.CrmProductCategories c WHERE c.IsActive=1
      AND (@PartyBrand IS NULL OR EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrandCategories pc JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=pc.PartyBrandID
        WHERE pc.ProductCategoryID=c.ProductCategoryID AND pc.IsActive=1 AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND pb.PartyID=@Party AND pb.PartyBrandID=@PartyBrand))
    ORDER BY c.DisplayName;
    SELECT BrandID value,Name label FROM dbo.CrmBrands ORDER BY Name;
END
GO

-- Requires patch 192.
ALTER PROCEDURE dbo.sp_GetCommerceOrderSimulationLookups
 @Actor int,@ProductSearch nvarchar(150)=NULL,@PartySearch nvarchar(150)=NULL,@Selected nvarchar(max)=N'[]',@BrandID int=NULL,@CustomersOnly bit=0,@PartySize int=50
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceOrderSimulation @Actor;
 IF @PartySize IS NULL OR @PartySize NOT BETWEEN 1 AND 50 THROW 51293,'Invalid party search size.',1;
 DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@PartySearch),N'');
 IF @CustomersOnly=1
 BEGIN
 SELECT TOP(@PartySize) PartyID,COALESCE(NULLIF(TradeName,N''),OfficialName) DisplayName FROM dbo.CrmParties
 WHERE IsActive=1 AND CooperationEndedAt IS NULL AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),PartyID))>0)
 ORDER BY DisplayName,PartyID;
   RETURN;
 END;
 SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM dbo.CommerceProducts p WHERE p.IsActive=1
 AND (@BrandID IS NULL OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands b JOIN dbo.CrmBrands m ON m.BrandID=b.BrandID AND m.IsActive=1
 WHERE b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 AND b.BrandID=@BrandID))
 AND (@ProductSearch IS NULL OR CHARINDEX(@ProductSearch,p.Name)>0 OR CHARINDEX(@ProductSearch,p.ProductCode)>0)
 AND EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID
 WHERE l.ProductID=p.ProductID AND l.CanOrder=1 AND u.IsActive=1)
 ORDER BY p.Name,p.ProductID;
 SELECT TOP(@PartySize) PartyID,COALESCE(NULLIF(TradeName,N''),OfficialName) DisplayName FROM dbo.CrmParties
 WHERE IsActive=1 AND CooperationEndedAt IS NULL AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),PartyID))>0)
 ORDER BY DisplayName,PartyID;
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT l.ProductID,l.PackagingTypeID,u.Name FROM dbo.CommerceProductPackagingLevels l
 JOIN dbo.CommerceProducts p ON p.ProductID=l.ProductID AND p.IsActive=1
 JOIN dbo.PackagingTypes u ON u.PackagingTypeID=l.PackagingTypeID AND u.IsActive=1
 WHERE l.CanOrder=1 AND l.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 AND (@BrandID IS NULL OR EXISTS(SELECT 1 FROM dbo.CrmPartyBrands b JOIN dbo.CrmBrands m ON m.BrandID=b.BrandID AND m.IsActive=1
 WHERE b.PartyBrandID=p.PartyBrandID AND b.IsActive=1 AND b.BrandID=@BrandID))
 ORDER BY l.ProductID,l.Position;
END;
GO

ALTER PROCEDURE dbo.sp_Crm_GetAuthorizedOrderCustomers
    @Actor int,@BrandID int,@PartyID int=NULL,@Search nvarchar(150)=NULL,
    @RequireSupplierScope bit=0,@SupplierID int=NULL,@Size int=50
AS
BEGIN
    SET NOCOUNT ON;
    IF @Size IS NULL OR @Size NOT BETWEEN 1 AND 50 THROW 51293,'Invalid customer search size.',1;
    DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
    SELECT DISTINCT TOP (@Size) eligible.PartyID,eligible.DisplayName
    FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@BrandID,@PartyID) eligible
    JOIN dbo.CrmParties p ON p.PartyID=eligible.PartyID
    WHERE (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),p.PartyID))>0)
        AND (@SupplierID IS NULL OR EXISTS (SELECT 1 FROM dbo.CrmPartyBrands supply
            WHERE supply.BrandID=eligible.BrandID AND supply.PartyID=@SupplierID
                AND supply.IsActive=1 AND supply.CommercialRelationship='SUPPLIER'))
    ORDER BY eligible.DisplayName,eligible.PartyID;
END;
GO

ALTER PROCEDURE dbo.sp_GetCommerceMarketerCheckoutOptions
 @Actor int,@BrandID int=NULL,@CustomerSearch nvarchar(150)=NULL,@ProductSearch nvarchar(150)=NULL,@CustomerPartyID int=NULL,@CustomersOnly bit=0,@PartySize int=50
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Scope table(PartyBrandID int PRIMARY KEY,BrandID int,SupplierPartyID int,BrandName nvarchar(200));
 INSERT @Scope SELECT PartyBrandID,BrandID,SellerPartyID,BrandName FROM dbo.fn_CrmCommercialSalesBrands(@Actor);
 IF @BrandID IS NOT NULL AND NOT EXISTS(SELECT 1 FROM @Scope WHERE BrandID=@BrandID)
  THROW 51335,'A brand is outside the order entry scope.',1;

 IF @CustomersOnly=1
 BEGIN
   EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=@Actor,@BrandID=@BrandID,@Search=@CustomerSearch,@RequireSupplierScope=1,@Size=@PartySize;
   RETURN;
 END;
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

ALTER PROCEDURE dbo.sp_GetVisitorAuthorizedCustomers
    @Actor int,@Brand int=NULL,@Search nvarchar(150)=NULL,@Recent nvarchar(max)=NULL,@Size int=50
AS
BEGIN
    SET NOCOUNT ON;
    IF @Size IS NULL OR @Size NOT BETWEEN 1 AND 50 THROW 51293,'Invalid customer search size.',1;
    DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
    ;WITH Customers AS (
        SELECT DISTINCT TOP (@Size) eligible.PartyID,eligible.DisplayName,recent.Position
        FROM dbo.fn_CrmCommercialSalesCustomers(@Actor,@Brand,NULL) eligible
        JOIN dbo.CrmParties p ON p.PartyID=eligible.PartyID
        OUTER APPLY(SELECT MIN(TRY_CONVERT(int,[key])) Position FROM OPENJSON(@Recent)
            WHERE TRY_CONVERT(int,value)=eligible.PartyID) recent
        WHERE (@Recent IS NULL OR recent.Position IS NOT NULL)
            AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),p.PartyID))>0)
        ORDER BY recent.Position,eligible.DisplayName,eligible.PartyID
    )
    SELECT c.PartyID,CONVERT(varchar(20),c.PartyID) AS CustomerCode,c.DisplayName,address.AddressText,contact.ContactValue
    FROM Customers c
    OUTER APPLY(SELECT TOP(1) a.AddressText FROM dbo.CrmAddresses a
        WHERE a.PartyID=c.PartyID AND a.IsActive=1 ORDER BY a.AddressID) address
    OUTER APPLY(SELECT TOP(1) d.ContactValue FROM dbo.CrmContacts d
        WHERE d.PartyID=c.PartyID AND d.IsActive=1 ORDER BY d.IsPrimary DESC,d.ContactID) contact
    ORDER BY c.Position,c.DisplayName,c.PartyID;
END;
GO

ALTER PROCEDURE dbo.sp_GetCommerceGiftLookups @Actor int,@Search nvarchar(150)=NULL,@Category int=NULL,@Selected nvarchar(max)=N'[]',@Brand int=NULL,@IncludeSelected bit=0,@BrandList nvarchar(max)=NULL,@CategoryList nvarchar(max)=NULL,@SupplierList nvarchar(max)=NULL,@IncludeSuppliers bit=0,@SuppliersOnly bit=0,@PartySize int=50
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceGiftPermission @Actor,N'COMMERCE_GIFT_VIEW';
 IF @SuppliersOnly=1
 BEGIN
   IF @PartySize IS NULL OR @PartySize NOT BETWEEN 1 AND 50 THROW 51293,'Invalid party search size.',1;
   DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
  SELECT TOP (@PartySize) s.PartyID SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name
  FROM dbo.CrmParties s WHERE s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1)
  AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(s.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(s.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),s.PartyID))>0)
  ORDER BY Name,s.PartyID;
   RETURN;
 END;
 DECLARE @Suppliers TABLE(ID int PRIMARY KEY);
 IF @SupplierList IS NOT NULL
 BEGIN
  IF ISNULL(ISJSON(@SupplierList,ARRAY),0)<>1 THROW 51271,'Invalid supplier selections.',1;
  INSERT @Suppliers SELECT DISTINCT s.PartyID FROM OPENJSON(@SupplierList) j JOIN dbo.CrmParties s ON s.PartyID=TRY_CONVERT(int,j.value)
  WHERE j.type=2 AND s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1);
  IF (SELECT COUNT(*) FROM @Suppliers)<>(SELECT COUNT(*) FROM OPENJSON(@SupplierList))
    OR (SELECT COUNT(*) FROM @Suppliers)>100 THROW 51271,'Invalid supplier selections.',1;
 END;
 ;WITH Categories AS(
 SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category OR ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@CategoryList))
 UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Categories parent ON parent.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 SELECT p.ProductID,p.Name,p.ProductCode INTO #EligibleProducts FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.IsActive=1 AND (NOT EXISTS(SELECT 1 FROM @Suppliers) OR p.SupplierPartyID IN (SELECT ID FROM @Suppliers)) AND ((@Brand IS NULL AND NOT EXISTS(SELECT 1 FROM OPENJSON(@BrandList))) OR b.BrandID=@Brand OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@BrandList)))
 AND ((@Category IS NULL AND NOT EXISTS(SELECT 1 FROM OPENJSON(@CategoryList))) OR p.ProductCategoryID IN (SELECT ProductCategoryID FROM Categories))
 OPTION(MAXRECURSION 32767);
 ;WITH Candidates AS (
  SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
  WHERE @Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
  ORDER BY p.Name,p.ProductID
 )
 SELECT ProductID,Name,ProductCode FROM Candidates
 UNION
 SELECT p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
 WHERE @IncludeSelected=1 AND p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 ORDER BY Name,ProductID;

 ;WITH BrandCategoryIDs AS (
  SELECT p.ProductCategoryID FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
  WHERE p.IsActive=1 AND (b.BrandID=@Brand OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@BrandList)))
  UNION
  SELECT c.ProductCategoryID FROM dbo.CrmPartyBrandCategories c
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=c.PartyBrandID AND b.IsActive=1
  WHERE c.IsActive=1 AND (b.BrandID=@Brand OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@BrandList)))
 ), Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN BrandCategoryIDs x ON x.ProductCategoryID=c.ProductCategoryID WHERE c.IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Ancestors a ON a.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories c WHERE c.IsActive=1
 AND ((@Brand IS NULL AND NOT EXISTS(SELECT 1 FROM OPENJSON(@BrandList))) OR EXISTS(SELECT 1 FROM Ancestors a WHERE a.ProductCategoryID=c.ProductCategoryID))
 ORDER BY DisplayName OPTION(MAXRECURSION 32767);
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
 SELECT a.ActivityID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE a.IsActive=1 ORDER BY a.DisplayName;
 SELECT p.ProductID,u.PackagingTypeID,u.Name,u.IsBase
 FROM dbo.CommerceProducts p CROSS JOIN dbo.PackagingTypes u
 WHERE p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected)) AND u.IsActive=1
 AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=u.PackagingTypeID))
 ORDER BY u.IsBase DESC,u.Name;
 IF @IncludeSuppliers=1
  SELECT s.PartyID SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name
  FROM dbo.CrmParties s WHERE s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1)
  ORDER BY Name,s.PartyID;
END;
GO

ALTER PROCEDURE dbo.sp_GetCommerceDiscountLookups @Actor int,@Search nvarchar(150)=NULL,@Category int=NULL,@Selected nvarchar(max)=N'[]',@Brand int=NULL,@IncludeSelected bit=0,@BrandList nvarchar(max)=NULL,@CategoryList nvarchar(max)=NULL,@SupplierList nvarchar(max)=NULL,@IncludeSuppliers bit=0,@SuppliersOnly bit=0,@PartySize int=50
AS
BEGIN
 SET NOCOUNT ON;
 EXEC dbo.sp_RequireCommerceDiscountPermission @Actor,N'COMMERCE_DISCOUNT_VIEW';
 IF @SuppliersOnly=1
 BEGIN
   IF @PartySize IS NULL OR @PartySize NOT BETWEEN 1 AND 50 THROW 51293,'Invalid party search size.',1;
   DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@Search),N'');
  SELECT TOP (@PartySize) s.PartyID SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name
  FROM dbo.CrmParties s WHERE s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1)
  AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(s.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(s.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),s.PartyID))>0)
  ORDER BY Name,s.PartyID;
   RETURN;
 END;
 DECLARE @Suppliers TABLE(ID int PRIMARY KEY);
 IF @SupplierList IS NOT NULL
 BEGIN
  IF ISNULL(ISJSON(@SupplierList,ARRAY),0)<>1 THROW 51281,'Invalid supplier selections.',1;
  INSERT @Suppliers SELECT DISTINCT s.PartyID FROM OPENJSON(@SupplierList) j JOIN dbo.CrmParties s ON s.PartyID=TRY_CONVERT(int,j.value)
  WHERE j.type=2 AND s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1);
  IF (SELECT COUNT(*) FROM @Suppliers)<>(SELECT COUNT(*) FROM OPENJSON(@SupplierList))
    OR (SELECT COUNT(*) FROM @Suppliers)>100 THROW 51281,'Invalid supplier selections.',1;
 END;
 ;WITH Categories AS(
 SELECT ProductCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category OR ProductCategoryID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@CategoryList))
 UNION ALL
 SELECT c.ProductCategoryID FROM dbo.CrmProductCategories c JOIN Categories parent ON parent.ProductCategoryID=c.ParentCategoryID WHERE c.IsActive=1
 )
 SELECT p.ProductID,p.Name,p.ProductCode INTO #EligibleProducts FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.IsActive=1 AND (NOT EXISTS(SELECT 1 FROM @Suppliers) OR p.SupplierPartyID IN (SELECT ID FROM @Suppliers)) AND ((@Brand IS NULL AND NOT EXISTS(SELECT 1 FROM OPENJSON(@BrandList))) OR b.BrandID=@Brand OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@BrandList)))
 AND ((@Category IS NULL AND NOT EXISTS(SELECT 1 FROM OPENJSON(@CategoryList))) OR p.ProductCategoryID IN (SELECT ProductCategoryID FROM Categories))
 OPTION(MAXRECURSION 32767);
 ;WITH Candidates AS (
  SELECT TOP(50) p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
  WHERE @Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0
  ORDER BY p.Name,p.ProductID
 )
 SELECT ProductID,Name,ProductCode FROM Candidates
 UNION
 SELECT p.ProductID,p.Name,p.ProductCode FROM #EligibleProducts p
 WHERE @IncludeSelected=1 AND p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected))
 ORDER BY Name,ProductID;

 ;WITH BrandCategoryIDs AS (
  SELECT p.ProductCategoryID FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
  WHERE p.IsActive=1 AND (b.BrandID=@Brand OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@BrandList)))
  UNION
  SELECT c.ProductCategoryID FROM dbo.CrmPartyBrandCategories c
  JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=c.PartyBrandID AND b.IsActive=1
  WHERE c.IsActive=1 AND (b.BrandID=@Brand OR b.BrandID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@BrandList)))
 ), Ancestors AS (
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN BrandCategoryIDs x ON x.ProductCategoryID=c.ProductCategoryID WHERE c.IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Ancestors a ON a.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 SELECT ProductCategoryID,ParentCategoryID,DisplayName FROM dbo.CrmProductCategories c WHERE c.IsActive=1
 AND ((@Brand IS NULL AND NOT EXISTS(SELECT 1 FROM OPENJSON(@BrandList))) OR EXISTS(SELECT 1 FROM Ancestors a WHERE a.ProductCategoryID=c.ProductCategoryID))
 ORDER BY DisplayName OPTION(MAXRECURSION 32767);
 SELECT BrandID,Name FROM dbo.CrmBrands WHERE IsActive=1 ORDER BY Name;
 SELECT PartyTypeID,DisplayName FROM dbo.CrmPartyTypes WHERE IsActive=1 ORDER BY DisplayName;
 SELECT a.ActivityID,a.DisplayName FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE a.IsActive=1 ORDER BY a.DisplayName;
 SELECT p.ProductID,u.PackagingTypeID,u.Name,u.IsBase
 FROM dbo.CommerceProducts p CROSS JOIN dbo.PackagingTypes u
 WHERE p.ProductID IN (SELECT TRY_CONVERT(int,value) FROM OPENJSON(@Selected)) AND u.IsActive=1
 AND (u.IsBase=1 OR EXISTS(SELECT 1 FROM dbo.CommerceProductPackagingLevels l WHERE l.ProductID=p.ProductID AND l.PackagingTypeID=u.PackagingTypeID))
 ORDER BY u.IsBase DESC,u.Name;
 IF @IncludeSuppliers=1
  SELECT s.PartyID SupplierPartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) Name
  FROM dbo.CrmParties s WHERE s.IsActive=1 AND s.CooperationEndedAt IS NULL AND EXISTS(
  SELECT 1 FROM dbo.CommerceProducts p
  JOIN dbo.CrmPartyBrands pb ON pb.PartyBrandID=p.PartyBrandID AND pb.PartyID=p.SupplierPartyID AND pb.IsActive=1
    AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship='SUPPLIER')
  JOIN dbo.CrmBrands b ON b.BrandID=pb.BrandID AND b.IsActive=1
  WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1)
  ORDER BY Name,s.PartyID;
END;
GO

-- Requires patch 242. The order-page contract remains three result sets.
-- Exact-ID lookups can omit list-only filter options; defaults preserve existing callers.
ALTER PROCEDURE dbo.sp_GetCommerceOrderPage
 @Actor int,@Mode varchar(8),@Filters nvarchar(max)=N'{}',@Page int=1,@Size int=25,
 @Sort varchar(20)='order',@Direction varchar(4)='desc',@IncludeOptions bit=1,@PartyOptionKind varchar(10)=NULL,
 @PartyOptionSearch nvarchar(150)=NULL,@PartyOptionSize int=50,@SelectedPartyOptionsOnly bit=0
AS
BEGIN
 SET NOCOUNT ON;
 IF @Mode NOT IN ('RECEIVED','SHOP') OR @Page NOT BETWEEN 1 AND 1000000 OR @Size NOT BETWEEN 1 AND 100
   OR ISNULL(ISJSON(@Filters,OBJECT),0)<>1 OR @Direction NOT IN ('asc','desc')
   THROW 51293,'Invalid order filters.',1;

 DECLARE @Type nvarchar(10),@OwnParty int;
 SELECT @Type=UserType,@OwnParty=CrmPartyID FROM dbo.Users WHERE UserID=@Actor AND IsActive=1 AND IsLocked=0;
 IF @Type IS NULL OR (@Mode='SHOP' AND (@Type<>'PARTY' OR @OwnParty IS NULL))
   THROW 51330,'Order list access is not available.',1;

 -- Materialize the received-order scope once for this request, retaining the existing
 -- distinction between a forbidden internal viewer and a seller with an empty scope.
 DECLARE @SellerScope table(SellerID int NULL,AllSellers bit NOT NULL);
 DECLARE @AllSellers bit=0;
 IF @Mode='RECEIVED'
 BEGIN
   IF NOT EXISTS (
      SELECT 1 FROM dbo.UserRoles ur JOIN dbo.Roles r ON r.RoleID=ur.RoleID AND r.IsActive=1
      JOIN dbo.RoleMenus rm ON rm.RoleID=r.RoleID AND rm.IsActive=1 AND rm.CanView=1
      JOIN dbo.Menu m ON m.MenuID=rm.MenuID AND m.IsActive=1 AND m.IsVisible=1
      WHERE ur.UserID=@Actor AND ur.IsActive=1 AND m.Url IN ('/commerce/received-orders','commerce/received-orders')
   ) THROW 51330,'Received order menu access is required.',1;
   INSERT @SellerScope(SellerID,AllSellers) SELECT SellerID,AllSellers FROM dbo.fn_CommerceReceivedOrderScope(@Actor);
   IF @Type='INTERNAL' AND NOT EXISTS(SELECT 1 FROM @SellerScope)
     THROW 51330,'Explicit internal order permission is required.',1;
   IF EXISTS(SELECT 1 FROM @SellerScope WHERE AllSellers=1) SET @AllSellers=1;
 END;

 DECLARE @HasIds bit=CASE WHEN EXISTS(SELECT 1 FROM OPENJSON(@Filters,'$.ids')) THEN 1 ELSE 0 END;
 DECLARE @Requested table(OrderID bigint PRIMARY KEY);
 IF @HasIds=1
   INSERT @Requested(OrderID) SELECT DISTINCT TRY_CONVERT(bigint,value) FROM OPENJSON(@Filters,'$.ids')
   WHERE TRY_CONVERT(bigint,value) IS NOT NULL;

 -- Only the requested keys are needed for receipt/detail requests. List options deliberately
 -- use the complete authorized key set, even when filters (including ids) narrow the list.
 CREATE TABLE #OrderScope(OrderID bigint NOT NULL PRIMARY KEY);
 IF @HasIds=1 AND ISNULL(@IncludeOptions,1)=0
 BEGIN
   IF @Mode='SHOP'
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.CustomerPartyID=@OwnParty AND s.Channel IN ('SHOP','MARKETER');
   ELSE IF @AllSellers=1
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER');
   ELSE
     INSERT #OrderScope SELECT o.OrderID FROM @Requested r JOIN dbo.CommerceOrders o ON o.OrderID=r.OrderID
       JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER') AND EXISTS(SELECT 1 FROM @SellerScope v
         WHERE v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
 END
 ELSE
 BEGIN
   IF @Mode='SHOP'
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.CustomerPartyID=@OwnParty AND s.Channel IN ('SHOP','MARKETER');
   ELSE IF @AllSellers=1
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER');
   ELSE
     INSERT #OrderScope SELECT o.OrderID FROM dbo.CommerceCheckoutSubmissions s JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
       WHERE s.Channel IN ('SHOP','MARKETER') AND EXISTS(SELECT 1 FROM @SellerScope v
         WHERE v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
 END;

 IF @PartyOptionKind IS NOT NULL
 BEGIN
   IF @PartyOptionKind NOT IN ('customers','sellers','agents','suppliers')
      OR (@Mode='SHOP' AND @PartyOptionKind<>'sellers')
      OR @PartyOptionSize IS NULL OR @PartyOptionSize NOT BETWEEN 1 AND 50
     THROW 51293,'Invalid order party option filters.',1;
   DECLARE @PartyQuery nvarchar(400)=NULLIF(dbo.fn_Crm_NormalizeName(@PartyOptionSearch),N'');
   ;WITH PartyChoices AS (
     SELECT s.CustomerPartyID ID, COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) Label
     FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
     JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
     JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
     WHERE @PartyOptionKind='customers'
     UNION ALL
     SELECT ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName)
     FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
     JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
     CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
     LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID
     WHERE @PartyOptionKind='sellers' OR (@PartyOptionKind='agents' AND s.Channel='MARKETER' AND (
       EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(SupplierID int '$.group.SupplierPartyID') seg WHERE seg.SupplierID<>ids.SellerID)
       OR (JSON_QUERY(o.PricingSnapshot,'$.segments') IS NULL AND o.SupplierPartyID<>ids.SellerID)))
     UNION ALL
     SELECT COALESCE(b.SupplierID,o.SupplierPartyID),COALESCE(b.SupplierName,o.SupplierName)
     FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
     OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') WITH (
       SupplierID int '$.group.SupplierPartyID',SupplierName nvarchar(500) '$.group.SupplierName') b
     WHERE @PartyOptionKind='suppliers'
   ), UniqueParties AS (
     SELECT ID,MAX(Label) Label FROM PartyChoices GROUP BY ID
   )
   SELECT TOP (@PartyOptionSize) @PartyOptionKind Kind,o.ID,o.Label
   FROM UniqueParties o LEFT JOIN dbo.CrmParties p ON p.PartyID=o.ID
   WHERE o.ID IS NOT NULL AND (@PartyQuery IS NULL OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(o.Label,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.OfficialName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,LOWER(REPLACE(TRANSLATE(p.TradeName,NCHAR(8204)+NCHAR(160)+NCHAR(9)+N'يىك۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'   ییک01234567890123456789'),N' ',N'')))>0
        OR CHARINDEX(@PartyQuery,CONVERT(nvarchar(20),o.ID))>0)
   ORDER BY o.Label,o.ID;
   RETURN;
 END;

 DECLARE @Search nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.search')),N''),
    @Number nvarchar(150)=NULLIF(TRIM(JSON_VALUE(@Filters,'$.order')),N''),
    @From date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.from')),
    @Through date=TRY_CONVERT(date,JSON_VALUE(@Filters,'$.through')),
    @Status nvarchar(4000)=JSON_VALUE(@Filters,'$.status');
 DECLARE @SearchCode nvarchar(150)=TRANSLATE(@Search,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
 SET @Number=TRANSLATE(@Number,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');

 -- Parse the supplied multiselects once. Retain even invalid values so a nonempty
 -- filter can never accidentally become an unrestricted filter.
 DECLARE @Selections table(Kind varchar(16) NOT NULL,TextValue nvarchar(max),IntValue int NULL);
 INSERT @Selections(Kind,TextValue,IntValue)
 SELECT k.Kind,j.value,TRY_CONVERT(int,j.value)
 FROM (VALUES ('statuses'),('customers'),('sellers'),('agents'),('marketers'),('channels'),('brands'),('suppliers')) k(Kind)
 CROSS APPLY OPENJSON(@Filters,'$.'+k.Kind) j;

 -- Separate the key lookup from the optional filters. In particular, keep the exact-id
 -- seek plan independent of a wide list plan and of the number of multiselects.
 CREATE TABLE #Candidates(
   OrderID bigint NOT NULL, CustomerID int NOT NULL, CustomerName nvarchar(200) COLLATE DATABASE_DEFAULT NULL,
   SellerID int NOT NULL, OperationalSellerName nvarchar(4000) COLLATE DATABASE_DEFAULT NULL, SellerRole varchar(11) COLLATE DATABASE_DEFAULT NULL,
   MarketerPersonID int NULL, Channel varchar(8) COLLATE DATABASE_DEFAULT NOT NULL, CreatedAt datetime2(7) NOT NULL,
   PayableRial decimal(38,0) NOT NULL, StatusVersion int NOT NULL, Status varchar(16) COLLATE DATABASE_DEFAULT NOT NULL,
   BrandID int NOT NULL, SupplierID int NOT NULL
 );
 IF @HasIds=1
   INSERT #Candidates
 SELECT o.OrderID,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName),
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName),
    seller.CommercialRole,o.MarketerPersonID,s.Channel,s.CreatedAt,o.PayableRial,o.StatusVersion,
    ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),o.BrandID,o.SupplierPartyID
 FROM @Requested r JOIN #OrderScope v ON v.OrderID=r.OrderID
 JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;
 ELSE
   INSERT #Candidates
 SELECT o.OrderID,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName),
    ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName),
    seller.CommercialRole,o.MarketerPersonID,s.Channel,s.CreatedAt,o.PayableRial,o.StatusVersion,
    ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),o.BrandID,o.SupplierPartyID
 FROM #OrderScope v
 JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY (SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;

 -- Filter only the narrow, authorized candidate rows. An inactive multiselect never
 -- scans its selection table per order; an active one cannot broaden the result.
 SELECT c.*,CAST(NULL AS nvarchar(max)) Segments INTO #Matching
 FROM #Candidates c
 WHERE (@Search IS NULL OR CHARINDEX(@SearchCode,CONVERT(varchar(20),c.OrderID))>0 OR CHARINDEX(@Search,c.OperationalSellerName)>0)
 AND (@Number IS NULL OR CHARINDEX(@Number,CONVERT(varchar(20),c.OrderID))>0)
 AND (@From IS NULL OR c.CreatedAt>=@From) AND (@Through IS NULL OR CONVERT(date,c.CreatedAt)<=@Through)
 AND (@Status IS NULL OR @Status=c.Status);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='statuses')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='statuses' AND TextValue=m.Status);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='customers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='customers' AND IntValue=m.CustomerID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='sellers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='sellers' AND IntValue=m.SellerID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='agents')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='agents' AND IntValue=m.SellerID)
       OR NOT EXISTS(SELECT 1 FROM dbo.CommerceOrders o WHERE o.OrderID=m.OrderID AND m.Channel='MARKETER' AND (
          EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(SupplierID int '$.group.SupplierPartyID') seg WHERE seg.SupplierID<>m.SellerID)
          OR (JSON_QUERY(o.PricingSnapshot,'$.segments') IS NULL AND o.SupplierPartyID<>m.SellerID)));
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='marketers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='marketers' AND IntValue=m.MarketerPersonID);
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='channels')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM @Selections WHERE Kind='channels' AND TextValue=m.Channel);

 -- Segment JSON is only loaded for surviving candidates when a segment filter is present.
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind IN ('brands','suppliers'))
   UPDATE m SET Segments=JSON_QUERY(o.PricingSnapshot,'$.segments')
   FROM #Matching m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID;
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='brands')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM (VALUES(1)) v(n)
       OUTER APPLY OPENJSON(m.Segments) WITH(BrandID int '$.group.BrandID') b
       JOIN @Selections j ON j.Kind='brands' AND j.IntValue=COALESCE(b.BrandID,m.BrandID));
 IF EXISTS(SELECT 1 FROM @Selections WHERE Kind='suppliers')
   DELETE m FROM #Matching m WHERE NOT EXISTS(SELECT 1 FROM (VALUES(1)) v(n)
       OUTER APPLY OPENJSON(m.Segments) WITH(SupplierID int '$.group.SupplierPartyID') b
       JOIN @Selections j ON j.Kind='suppliers' AND j.IntValue=COALESCE(b.SupplierID,m.SupplierID));

 SELECT COUNT(*) Total FROM #Matching;
 WITH Sorted AS (
  SELECT m.OrderID,m.CustomerID,m.CustomerName,m.SellerID,m.OperationalSellerName,m.CreatedAt,m.PayableRial,m.StatusVersion,m.Status,ROW_NUMBER() OVER(ORDER BY
    CASE WHEN @Direction='asc' AND @Sort='order' THEN m.OrderID END,
    CASE WHEN @Direction='desc' AND @Sort='order' THEN m.OrderID END DESC,
    CASE WHEN @Direction='asc' AND @Sort='date' THEN m.CreatedAt END,
    CASE WHEN @Direction='desc' AND @Sort='date' THEN m.CreatedAt END DESC,
    CASE WHEN @Direction='asc' AND @Sort='payable' THEN m.PayableRial END,
    CASE WHEN @Direction='desc' AND @Sort='payable' THEN m.PayableRial END DESC,
    CASE WHEN @Direction='asc' THEN CASE @Sort WHEN 'customer' THEN m.CustomerName WHEN 'seller' THEN m.OperationalSellerName END END,
    CASE WHEN @Direction='desc' THEN CASE @Sort WHEN 'customer' THEN m.CustomerName WHEN 'seller' THEN m.OperationalSellerName END END DESC,
    m.OrderID DESC) AS Position FROM #Matching m
 )
 SELECT * INTO #PageOrders FROM Sorted WHERE Position BETWEEN (CONVERT(bigint,@Page)-1)*@Size+1 AND CONVERT(bigint,@Page)*@Size;

 -- All expensive detail work is now limited to the requested page.
 SELECT CONVERT(varchar(20),m.OrderID) OrderID,CONVERT(varchar(20),m.CustomerID) CustomerCode,
    m.CustomerName,m.SellerID,m.OperationalSellerName,COALESCE(names.Suppliers,o.SupplierName) SupplierName,COALESCE(names.Brands,o.BrandName) BrandName,
    IIF(o.MarketerPersonID IS NULL,NULL,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),o.ResponsibleName)) MarketerName,o.ResponsibleName,
    s.Channel,m.CreatedAt,s.Payment,(SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') ItemCount,
    CONVERT(varchar(38),TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.GrossRial'))) GrossRial,
    CONVERT(varchar(38),TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.LineDiscountRial'))+
      TRY_CONVERT(decimal(38,0),JSON_VALUE(o.PricingSnapshot,'$.summary.OrderDiscountRial'))) DiscountRial,CONVERT(varchar(38),m.PayableRial) PayableRial,
    m.Status,s.Notes,o.PricingSnapshot,
    h.ChangedAt StatusChangedAt,IIF(h.NewStatus='REJECTED',h.Reason,NULL) RejectionReason
 FROM #PageOrders m JOIN dbo.CommerceOrders o ON o.OrderID=m.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 LEFT JOIN dbo.CrmPersons person ON person.PersonID=o.MarketerPersonID
 LEFT JOIN dbo.CommerceOrderStatusHistory h ON h.OrderID=o.OrderID AND h.StatusVersion=m.StatusVersion
 OUTER APPLY(SELECT
    (SELECT STRING_AGG(CONVERT(nvarchar(max),BrandName),N'، ') WITHIN GROUP (ORDER BY BrandName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.BrandName') BrandName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) brands) Brands,
    (SELECT STRING_AGG(CONVERT(nvarchar(max),SupplierName),N'، ') WITHIN GROUP (ORDER BY SupplierName)
     FROM (SELECT DISTINCT JSON_VALUE(seg.value,'$.group.SupplierName') SupplierName FROM OPENJSON(o.PricingSnapshot,'$.segments') seg) suppliers) Suppliers
 ) names
 ORDER BY m.Position;

 -- Options are a separate lightweight projection over the full authorized scope.
 -- The third result-set schema is preserved even when explicitly omitted.
 IF ISNULL(@IncludeOptions,1)=0
 BEGIN
   SELECT CAST(NULL AS varchar(10)) Kind,CAST(NULL AS int) ID,CAST(NULL AS nvarchar(max)) Label WHERE 1=0;
   RETURN;
 END;
 IF @Mode='SHOP'
 BEGIN
   SELECT 'sellers' Kind,ids.SellerID ID,
      MAX(COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName)) Label
   FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
   JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
   CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
   JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
   LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID
   WHERE ISNULL(@SelectedPartyOptionsOnly,0)=0 OR EXISTS(
     SELECT 1 FROM @Selections f WHERE f.Kind='sellers' AND f.IntValue=ids.SellerID)
   GROUP BY ids.SellerID ORDER BY Label,ID;
   RETURN;
 END;
 -- Party facets do not require inspecting the person table for every order. The
 -- marketer lookup is limited to rows that actually have a marketer.
 SELECT ids.SellerID,COALESCE(JSON_VALUE(o.PricingSnapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),seller.OfficialName,o.SupplierName) SellerName,
       CONVERT(bit,CASE WHEN s.Channel='MARKETER' AND (
         EXISTS(SELECT 1 FROM OPENJSON(o.PricingSnapshot,'$.segments') WITH(SupplierID int '$.group.SupplierPartyID') seg WHERE seg.SupplierID<>ids.SellerID)
         OR (JSON_QUERY(o.PricingSnapshot,'$.segments') IS NULL AND o.SupplierPartyID<>ids.SellerID)) THEN 1 ELSE 0 END) HasAgencySale,s.CustomerPartyID,COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) CustomerName,o.MarketerPersonID,o.ResponsibleName
 INTO #OptionParties
 FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
 JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
 CROSS APPLY(SELECT COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID) SellerID) ids
 JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
 LEFT JOIN dbo.CrmParties seller ON seller.PartyID=ids.SellerID;
 WITH Options AS (
   SELECT x.Kind,x.ID,x.Label FROM #OptionParties p
   CROSS APPLY(VALUES ('sellers',p.SellerID,p.SellerName),('agents',p.SellerID,p.SellerName),
       ('customers',p.CustomerPartyID,p.CustomerName)) x(Kind,ID,Label)
   WHERE x.Kind<>'agents' OR p.HasAgencySale=1
   UNION ALL
   SELECT 'marketers',p.MarketerPersonID,COALESCE(NULLIF(TRIM(CONCAT(person.FirstName,N' ',person.LastName)),N''),p.ResponsibleName)
   FROM #OptionParties p LEFT JOIN dbo.CrmPersons person ON person.PersonID=p.MarketerPersonID
   WHERE p.MarketerPersonID IS NOT NULL
   UNION ALL
   SELECT x.Kind,x.ID,x.Label FROM #OrderScope v JOIN dbo.CommerceOrders o ON o.OrderID=v.OrderID
   JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
   JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
   OUTER APPLY OPENJSON(o.PricingSnapshot,'$.segments') WITH (
      BrandID int '$.group.BrandID',BrandName nvarchar(200) '$.group.BrandName',
      SupplierID int '$.group.SupplierPartyID',SupplierName nvarchar(500) '$.group.SupplierName') b
   CROSS APPLY(VALUES('brands',COALESCE(b.BrandID,o.BrandID),COALESCE(b.BrandName,o.BrandName)),
       ('suppliers',COALESCE(b.SupplierID,o.SupplierPartyID),COALESCE(b.SupplierName,o.SupplierName))) x(Kind,ID,Label)
 )
 SELECT Kind,ID,MAX(Label) Label FROM Options o
 WHERE ISNULL(@SelectedPartyOptionsOnly,0)=0 OR o.Kind NOT IN ('customers','sellers','agents','suppliers')
    OR EXISTS(SELECT 1 FROM @Selections f WHERE f.Kind=o.Kind AND f.IntValue=o.ID)
 GROUP BY Kind,ID ORDER BY Kind,Label,ID;
END;
GO

-- پچِ ۱۳۸: ثبتِ ارتباط‌هایِ رویداد (جایگزینیِ کاملِ هر نوع). NULL = همان قبلی بماند، '' = خالی؛ MESSAGE دست نمی‌خورد.
-- پروژه فقط اگر کاربر سازنده یا عضوِ فعالِ آن است؛ اعتبار طرف‌حساب جدید پیش از تغییر ارتباط‌ها بررسی می‌شود.
ALTER PROCEDURE dbo.sp_Calendar_SetEventLinks
    @EventID    BIGINT,
    @UserID     INT,
    @PartyIDs   NVARCHAR(MAX) = NULL,
    @PersonIDs  NVARCHAR(MAX) = NULL,
    @ProjectIDs NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Creator INT, @Owner INT, @Unit INT;
    SELECT @Creator = CreatedByUserID, @Owner = OwnerUserID, @Unit = OrganizationalUnitID FROM dbo.CalendarEvents WHERE EventID = @EventID AND IsActive = 1;
    IF @Creator IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'رویداد یافت نشد.' AS Message; RETURN; END
    IF @UserID <> @Creator AND @UserID <> @Owner
       AND NOT (@Unit IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.fn_UserActiveUnits(@UserID) uu WHERE uu.UnitID = @Unit)
                AND EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID, N'CALENDAR_UNIT_MANAGE')))
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'فقط ایجادکننده یا مالکِ رویداد می‌تواند این کار را انجام دهد.' AS Message; RETURN; END
    IF @PartyIDs IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.fn_UserHasPermission(@UserID,N'CRM_VIEW'))
    BEGIN SELECT CAST(0 AS bit) AS Success, N'مجوز انتخاب طرف‌حساب وجود ندارد.' AS Message; RETURN; END;

    BEGIN TRAN;
    IF @PartyIDs IS NOT NULL AND EXISTS (
        SELECT 1 FROM STRING_SPLIT(@PartyIDs, ',') s
        LEFT JOIN dbo.CrmParties p WITH(HOLDLOCK) ON p.PartyID=TRY_CONVERT(int,NULLIF(TRIM(s.value),N''))
        WHERE p.PartyID IS NULL OR (p.IsActive<>1 AND NOT EXISTS (
            SELECT 1 FROM dbo.CalendarEventLinks l WITH(UPDLOCK,HOLDLOCK)
            WHERE l.EventID=@EventID AND l.LinkType='PARTY' AND l.EntityID=p.PartyID AND l.IsActive=1))
    )
    BEGIN
        COMMIT;
        SELECT CAST(0 AS bit) AS Success, N'طرف‌حساب انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message;
        RETURN;
    END;
    DECLARE @Want TABLE (LinkType VARCHAR(20) NOT NULL, EntityID BIGINT NOT NULL, PRIMARY KEY (LinkType, EntityID));
    IF @PartyIDs IS NOT NULL
        INSERT INTO @Want SELECT DISTINCT 'PARTY', p.PartyID FROM STRING_SPLIT(@PartyIDs, ',') s
        INNER JOIN dbo.CrmParties p ON p.PartyID = TRY_CAST(LTRIM(RTRIM(s.value)) AS INT);
    IF @PersonIDs IS NOT NULL
        INSERT INTO @Want SELECT DISTINCT 'PERSON', p.PersonID FROM STRING_SPLIT(@PersonIDs, ',') s
        INNER JOIN dbo.CrmPersons p ON p.PersonID = TRY_CAST(LTRIM(RTRIM(s.value)) AS INT);
    IF @ProjectIDs IS NOT NULL
        INSERT INTO @Want SELECT DISTINCT 'PROJECT', p.ProjectID FROM STRING_SPLIT(@ProjectIDs, ',') s
        INNER JOIN dbo.Projects p ON p.ProjectID = TRY_CAST(LTRIM(RTRIM(s.value)) AS BIGINT)
        WHERE p.UserID_InsertFirst = @UserID
           OR EXISTS (SELECT 1 FROM dbo.ProjectMembers pm WHERE pm.ProjectID = p.ProjectID AND pm.UserID = @UserID AND pm.IsActive = 1)
           -- پروژه‌ای که از قبل وصل است و کاربر عضوش نیست، با ویرایشِ همین رویداد جدا نمی‌شود
           OR EXISTS (SELECT 1 FROM dbo.CalendarEventLinks x WHERE x.EventID = @EventID AND x.LinkType = 'PROJECT' AND x.EntityID = p.ProjectID AND x.IsActive = 1);

    -- نوع‌هایی که فرستاده شده‌اند: بقیه غیرفعال، موجودها فعال، تازه‌ها درج
    UPDATE l SET IsActive = 0, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    FROM dbo.CalendarEventLinks l
    WHERE l.EventID = @EventID AND l.IsActive = 1
      AND ((l.LinkType = 'PARTY' AND @PartyIDs IS NOT NULL) OR (l.LinkType = 'PERSON' AND @PersonIDs IS NOT NULL) OR (l.LinkType = 'PROJECT' AND @ProjectIDs IS NOT NULL))
      AND NOT EXISTS (SELECT 1 FROM @Want w WHERE w.LinkType = l.LinkType AND w.EntityID = l.EntityID);
    UPDATE l SET IsActive = 1, Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    FROM dbo.CalendarEventLinks l INNER JOIN @Want w ON w.LinkType = l.LinkType AND w.EntityID = l.EntityID
    WHERE l.EventID = @EventID AND l.IsActive = 0;
    INSERT INTO dbo.CalendarEventLinks (EventID, LinkType, EntityID, UserID_InsertFirst)
    SELECT @EventID, w.LinkType, w.EntityID, @UserID FROM @Want w
    WHERE NOT EXISTS (SELECT 1 FROM dbo.CalendarEventLinks l WHERE l.EventID = @EventID AND l.LinkType = w.LinkType AND l.EntityID = w.EntityID);
    COMMIT;
    SELECT CAST(1 AS BIT) AS Success, N'ارتباط‌هایِ رویداد ثبت شد.' AS Message;
END
GO

ALTER PROCEDURE dbo.sp_SaveProjectOwner
    @ProjectID    BIGINT,
    @OwnerPartyID INT = NULL,
    @OwnerBrandID INT = NULL,
    @UserID       INT
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.Projects WHERE ProjectID = @ProjectID)
    BEGIN SELECT 0 AS Success, N'پروژه یافت نشد.' AS Message; RETURN; END

    UPDATE dbo.Projects
    SET OwnerPartyID = @OwnerPartyID, OwnerBrandID = @OwnerBrandID,
        Date_LastUpdate = SYSDATETIME(), UserID_LastUpdate = @UserID
    WHERE ProjectID = @ProjectID
      AND (@OwnerPartyID IS NULL OR OwnerPartyID=@OwnerPartyID OR EXISTS (
          SELECT 1 FROM dbo.CrmParties p WITH(HOLDLOCK) WHERE p.PartyID=@OwnerPartyID AND p.IsActive=1));
    IF @@ROWCOUNT=0
    BEGIN SELECT 0 AS Success, N'طرف‌حساب انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END;

    SELECT 1 AS Success, N'مالکِ پروژه ذخیره شد.' AS Message;
END
GO

ALTER PROCEDURE dbo.sp_AddProjectContractor
    @ProjectID  BIGINT,
    @PartyID    INT,
    @CreateUser INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.Projects WHERE ProjectID = @ProjectID)
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'پروژه یافت نشد.' AS Message;
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.CrmParties WHERE PartyID = @PartyID AND IsActive=1)
           AND NOT EXISTS (SELECT 1 FROM dbo.ProjectContractors WHERE ProjectID=@ProjectID AND PartyID=@PartyID AND IsActive=1)
        BEGIN
            SELECT CAST(0 AS BIT) AS Success, N'طرف‌حساب انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message;
            RETURN;
        END

        /* اگر قبلاً حذف (IsActive=0) شده بود، دوباره فعالش می‌کنیم — همان ردیف، نه ردیفِ تازه */
        IF EXISTS (SELECT 1 FROM dbo.ProjectContractors WHERE ProjectID = @ProjectID AND PartyID = @PartyID)
        BEGIN
            UPDATE dbo.ProjectContractors
            SET IsActive          = 1,
                Date_LastUpdate   = SYSDATETIME(),
                UserID_LastUpdate = @CreateUser
            WHERE ProjectID = @ProjectID AND PartyID = @PartyID
              AND (IsActive=1 OR EXISTS (
                  SELECT 1 FROM dbo.CrmParties p WITH(HOLDLOCK) WHERE p.PartyID=@PartyID AND p.IsActive=1));
            IF @@ROWCOUNT=0
            BEGIN SELECT CAST(0 AS bit) AS Success, N'طرف‌حساب انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END;

            SELECT CAST(1 AS BIT) AS Success, N'پیمانکار دوباره به پروژه اضافه شد.' AS Message;
            RETURN;
        END

        INSERT INTO dbo.ProjectContractors
            (ProjectID, PartyID, Date_InsertFirst, UserID_InsertFirst)
        SELECT @ProjectID, p.PartyID, SYSDATETIME(), @CreateUser
        FROM dbo.CrmParties p WITH(HOLDLOCK)
        WHERE p.PartyID=@PartyID AND p.IsActive=1;
        IF @@ROWCOUNT=0
        BEGIN SELECT CAST(0 AS bit) AS Success, N'طرف‌حساب انتخاب‌شده یافت نشد یا غیرفعال است.' AS Message; RETURN; END;

        SELECT CAST(1 AS BIT) AS Success, N'پیمانکار با موفقیت اضافه شد.' AS Message;
    END TRY
    BEGIN CATCH
        SELECT CAST(0 AS BIT) AS Success, N'خطا در افزودن پیمانکار: ' + ERROR_MESSAGE() AS Message;
    END CATCH
END
GO

ALTER PROCEDURE dbo.sp_SaveCommerceProduct
    @ProductID int,@Party int,@Code nvarchar(80),@Name nvarchar(200),@ShortName nvarchar(100),@Barcode nvarchar(100),
    @Description nvarchar(2000),@PartyBrand int,@Category int,@Active bit,@Actor int,@MinimumPurchaseQuantity int=NULL,@SetMinimum bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @PermissionCode nvarchar(100) = CASE WHEN @ProductID IS NULL THEN N'COMMERCE_PRODUCT_CREATE' ELSE N'COMMERCE_PRODUCT_EDIT' END;
    DECLARE @AccessLock int;
    EXEC @AccessLock = sys.sp_getapplock @Resource=N'Raga360:AccessPolicy', @LockMode='Shared',
        @LockOwner='Transaction', @LockTimeout=10000;
    IF @AccessLock < 0 THROW 51640, 'Access policy lock unavailable.', 1;
    IF dbo.fn_CommerceProductHasAccess(@Actor,@PermissionCode)=0
        THROW 51177,'Commerce product permission denied.',1;
    SET @Code=TRIM(@Code);
    SET @Name=TRIM(@Name);
    IF NULLIF(@Code,N'') IS NULL OR NULLIF(@Name,N'') IS NULL THROW 51170,'Required fields.',1;
    IF @MinimumPurchaseQuantity<=0 THROW 51170,'Invalid minimum purchase quantity.',1;
    IF @ProductID IS NULL AND @PartyBrand IS NULL AND EXISTS (
        SELECT 1 FROM dbo.CrmParties WITH(HOLDLOCK) WHERE PartyID=@Party AND CommercialRole='SALES_AGENT')
        BEGIN
            COMMIT;
            SELECT 0 AS Success, N'نماینده فروش نمی‌تواند تأمین‌کننده کالای بدون برند باشد.' AS Message;
            RETURN;
        END;
    IF @ProductID IS NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmParties s WITH(HOLDLOCK) WHERE s.PartyID=@Party AND s.IsActive=1
          AND (s.CommercialRole IS NULL OR s.CommercialRole='SUPPLIER' OR EXISTS (
              SELECT 1 FROM dbo.CrmPartyBrands legacy WITH(HOLDLOCK)
              WHERE legacy.PartyID=s.PartyID AND legacy.IsActive=1
                AND (legacy.CommercialRelationship IS NULL OR
                     (s.CommercialRole='SALES_AGENT' AND legacy.CommercialRelationship='SUPPLIER'))))
    )
        THROW 51171,'Invalid supplier.',1;
    IF @ProductID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts WITH(UPDLOCK,HOLDLOCK) WHERE ProductID=@ProductID AND SupplierPartyID=@Party)
        THROW 51171,'Supplier cannot be changed.',1;
    IF @PartyBrand IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.CrmPartyBrands pb WITH(HOLDLOCK) JOIN dbo.CrmBrands b WITH(HOLDLOCK) ON b.BrandID=pb.BrandID
        WHERE pb.PartyBrandID=@PartyBrand AND pb.PartyID=@Party AND pb.IsActive=1 AND (pb.CommercialRelationship IS NULL OR pb.CommercialRelationship = 'SUPPLIER') AND b.IsActive=1)
        THROW 51172,'Invalid brand.',1;
    IF @Category IS NOT NULL AND (
        NOT EXISTS (SELECT 1 FROM dbo.CrmProductCategories WITH(HOLDLOCK) WHERE ProductCategoryID=@Category AND IsActive=1)
        OR (@PartyBrand IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CrmPartyBrandCategories WITH(HOLDLOCK)
                    WHERE PartyBrandID=@PartyBrand AND ProductCategoryID=@Category AND IsActive=1)))
        THROW 51172,'Invalid category.',1;
    IF @ProductID IS NULL
    BEGIN
        INSERT dbo.CommerceProducts(SupplierPartyID,ProductCode,Name,ShortName,Barcode,Description,PartyBrandID,ProductCategoryID,IsActive,CreatedBy,CreatedAt,MinimumPurchaseQuantity)
        VALUES (@Party,@Code,@Name,@ShortName,@Barcode,@Description,@PartyBrand,@Category,@Active,@Actor,SYSDATETIME(),@MinimumPurchaseQuantity);
        SET @ProductID=CONVERT(int,SCOPE_IDENTITY());
        INSERT dbo.CommerceProductPackagingLevels(ProductID,Position,PackagingTypeID,Factor,CanOrder)
        SELECT @ProductID,0,PackagingTypeID,1,1 FROM dbo.PackagingTypes WITH(HOLDLOCK) WHERE IsBase=1 AND IsActive=1;
        IF @@ROWCOUNT<>1 THROW 51173,'Base unit is missing.',1;
    END
    ELSE
        UPDATE dbo.CommerceProducts SET ProductCode=@Code,Name=@Name,ShortName=@ShortName,Barcode=@Barcode,Description=@Description,
            PartyBrandID=@PartyBrand,ProductCategoryID=@Category,IsActive=@Active,MinimumPurchaseQuantity=CASE WHEN @SetMinimum=1 THEN @MinimumPurchaseQuantity ELSE MinimumPurchaseQuantity END,UpdatedBy=@Actor,UpdatedAt=SYSDATETIME()
        WHERE ProductID=@ProductID;
    COMMIT;
    SELECT @ProductID ProductID;
END
GO
