-- Requires patch 182.
CREATE OR ALTER PROCEDURE dbo.sp_ResolveCommerceProductPrice
    @Actor int,@ProductID int,@AsOf date=NULL,@Packages nvarchar(max),@CustomerTypes nvarchar(max)=NULL,@CustomerPartyID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    SET @AsOf=COALESCE(@AsOf,CONVERT(date,SYSDATETIME()));
    IF NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts WHERE ProductID=@ProductID AND IsActive=1)
       OR ISNULL(ISJSON(@Packages,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Packages)) NOT BETWEEN 1 AND 8
       OR (@CustomerTypes IS NOT NULL AND ISJSON(@CustomerTypes,ARRAY)<>1)
       OR (@CustomerPartyID IS NOT NULL AND @CustomerTypes IS NOT NULL)
        THROW 51211,'Invalid product or pricing preview.',1;

    DECLARE @Types table(PartyTypeID int PRIMARY KEY);
    IF @CustomerPartyID IS NOT NULL
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM dbo.CrmParties WHERE PartyID=@CustomerPartyID AND IsActive=1) THROW 51211,'Invalid customer.',1;
        INSERT @Types SELECT DISTINCT pc.PartyTypeID FROM dbo.CrmPartyClassifications pc JOIN dbo.CrmPartyTypes t
             ON t.PartyTypeID=pc.PartyTypeID AND t.IsActive=1 WHERE pc.PartyID=@CustomerPartyID AND pc.IsActive=1;
        INSERT @Types SELECT DISTINCT -a.ActivityID FROM dbo.CrmPartyClassifications pc JOIN dbo.CrmActivities a ON a.ActivityID=pc.ActivityID AND a.IsActive=1 JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1 WHERE pc.PartyID=@CustomerPartyID AND pc.IsActive=1;
    END
    ELSE
    BEGIN
        IF EXISTS(SELECT 1 FROM OPENJSON(@CustomerTypes) j WHERE j.type<>2 OR NOT EXISTS(
            SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1) AND NOT EXISTS(SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID
                   WHERE -a.ActivityID=TRY_CONVERT(int,j.value) AND a.IsActive=1 AND t.IsActive=1))
            THROW 51211,'Invalid customer types.',1;
        INSERT @Types SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@CustomerTypes);
    END;

    INSERT @Types SELECT DISTINCT a.PartyTypeID FROM dbo.CrmActivities a JOIN @Types x ON x.PartyTypeID=-a.ActivityID
    WHERE NOT EXISTS (SELECT 1 FROM @Types t WHERE t.PartyTypeID=a.PartyTypeID);

    DECLARE @Levels table(Position int PRIMARY KEY,Factor decimal(19,0),CanOrder bit);
    ;WITH Levels AS (
        SELECT Position,CONVERT(decimal(19,0),1) Factor,CanOrder FROM dbo.CommerceProductPackagingLevels WHERE ProductID=@ProductID AND Position=0
        UNION ALL
        SELECT p.Position,CONVERT(decimal(19,0),l.Factor*p.Factor),p.CanOrder
        FROM dbo.CommerceProductPackagingLevels p JOIN Levels l ON l.Position+1=p.Position WHERE p.ProductID=@ProductID
    )
    INSERT @Levels SELECT Position,Factor,CanOrder FROM Levels;
    DECLARE @Lines table(Position int,Quantity varchar(100));
    INSERT @Lines SELECT Position,Quantity FROM OPENJSON(@Packages) WITH(Position int '$.position',Quantity varchar(100) '$.quantity');
    IF EXISTS(SELECT 1 FROM @Lines x LEFT JOIN @Levels l ON l.Position=x.Position
        WHERE l.Position IS NULL OR l.CanOrder=0 OR NULLIF(x.Quantity,'') IS NULL OR x.Quantity COLLATE Latin1_General_BIN2 LIKE '%[^0-9]%'
              OR TRY_CONVERT(decimal(19,0),x.Quantity) IS NULL OR TRY_CONVERT(decimal(19,0),x.Quantity)<1)
        THROW 51211,'Invalid quantity or unordered packaging level.',1;
    DECLARE @Units decimal(38,0)=(SELECT SUM(CONVERT(decimal(19,0),x.Quantity)*l.Factor) FROM @Lines x JOIN @Levels l ON l.Position=x.Position);
    IF @Units IS NULL OR @Units>9999999999999999999 THROW 51215,'Base quantity overflow.',1;

    DECLARE @SaleDocument int,@ConsumerDocument int,@Consumer decimal(19,0),
        @Sale decimal(19,0),@SelectedItem int,@Reason varchar(16);
    SELECT TOP(1) @SaleDocument=d.DocumentID
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
    WHERE i.ProductID=@ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@AsOf)
    ORDER BY d.DocumentID DESC;
    SELECT TOP(1) @Consumer=i.Amount,@ConsumerDocument=d.DocumentID
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
    WHERE i.ProductID=@ProductID AND i.PriceType='CONSUMER' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@AsOf)
    ORDER BY d.DocumentID DESC;

    SELECT TOP(1) @Sale=i.Amount,@SelectedItem=i.ItemID,@Reason=COALESCE(i.RuleType,i.PriceType)
    FROM dbo.CommercePricingDocumentItems i
    WHERE i.DocumentID=@SaleDocument AND i.ProductID=@ProductID AND (
      i.PriceType='SALE_BASE' OR (i.PriceType='SALE_CONDITIONAL'
        AND (i.RuleType='QUANTITY' OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerTypes t JOIN @Types c ON c.PartyTypeID=t.PartyTypeID WHERE t.ItemID=i.ItemID) OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerActivities t JOIN @Types c ON c.PartyTypeID=-t.ActivityID WHERE t.ItemID=i.ItemID))
        AND (i.RuleType='CUSTOMER' OR @Units>=CONVERT(decimal(20,0),i.MinQuantity)+IIF(i.QuantityOperator='GT',1,0))))
    ORDER BY CASE i.RuleType WHEN 'COMBINED' THEN 3 WHEN 'QUANTITY' THEN 2 WHEN 'CUSTOMER' THEN 1 ELSE 0 END DESC,
        CONVERT(decimal(20,0),i.MinQuantity)+IIF(i.QuantityOperator='GT',1,0) DESC;

    SELECT IIF(@Sale IS NULL,'NO_VALID_PRICE','PRICED') Status,@SaleDocument SaleDocumentID,@ConsumerDocument ConsumerDocumentID,@SelectedItem SaleItemID,@Reason PriceReason,
        CONVERT(varchar(38),@Units) BaseQuantity,CONVERT(varchar(19),@Sale) SaleAmount,CONVERT(varchar(19),@Consumer) ConsumerAmount,
        CONVERT(varchar(38),@Sale*CONVERT(decimal(19,0),@Units)) TotalAmount;
    SELECT l.Position,CONVERT(varchar(19),l.Factor) BaseFactor,CONVERT(varchar(38),@Sale*l.Factor) PackageSaleAmount,
        CONVERT(varchar(38),@Consumer*l.Factor) PackageConsumerAmount
    FROM @Levels l WHERE EXISTS(SELECT 1 FROM @Lines x WHERE x.Position=l.Position) ORDER BY l.Position DESC;
END
GO
