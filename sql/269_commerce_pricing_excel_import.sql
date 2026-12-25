-- Extends the pricing editor without changing its approval or calculation procedures.
ALTER PROCEDURE dbo.sp_GetCommercePricingLookups @Actor int,@Search nvarchar(150)=NULL,@ProductID int=NULL,
    @SuppliersOnly bit=0,@DocumentID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    IF @SuppliersOnly=1
    BEGIN
        EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_EDIT';
        IF NOT EXISTS(SELECT 1 FROM dbo.CommercePricingDocuments WHERE DocumentID=@DocumentID AND Status='DRAFT')
            THROW 51213,'Document is not editable.',1;
        DECLARE @SuggestedSupplierID int;
        SELECT @SuggestedSupplierID=CASE WHEN COUNT(DISTINCT p.SupplierPartyID)=1 THEN MIN(p.SupplierPartyID) END
        FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
        WHERE i.DocumentID=@DocumentID;
        SET @Search=NULLIF(TRIM(@Search),N'');
        SELECT TOP(30) s.PartyID,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName
        FROM dbo.CrmParties s
        WHERE EXISTS(SELECT 1 FROM dbo.CommerceProducts p WHERE p.SupplierPartyID=s.PartyID AND p.IsActive=1)
          AND (@Search IS NULL OR CHARINDEX(@Search,s.TradeName)>0 OR CHARINDEX(@Search,s.OfficialName)>0)
        ORDER BY CASE WHEN s.PartyID=@SuggestedSupplierID THEN 0 ELSE 1 END,SupplierName,s.PartyID;
        SELECT @SuggestedSupplierID SuggestedSupplierID;
        RETURN;
    END;
    SELECT TOP(30) p.ProductID,p.Name,p.ProductCode,p.Barcode,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    WHERE p.IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0 OR CHARINDEX(@Search,p.Barcode)>0)
    ORDER BY p.Name,p.ProductID;
    SELECT DISTINCT v.PartyTypeID,v.DisplayName,v.ParentID
    FROM (
        SELECT PartyTypeID,DisplayName,CAST(NULL AS int) ParentID FROM dbo.CrmPartyTypes WHERE IsActive=1
        UNION ALL
        SELECT -a.ActivityID,a.DisplayName,a.PartyTypeID FROM dbo.CrmActivities a
        JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID WHERE a.IsActive=1 AND t.IsActive=1
    ) v ORDER BY v.DisplayName;
    SELECT l.Position,t.Name,l.Factor,l.CanOrder FROM dbo.CommerceProductPackagingLevels l
    JOIN dbo.PackagingTypes t ON t.PackagingTypeID=l.PackagingTypeID WHERE l.ProductID=@ProductID ORDER BY l.Position DESC;
END
GO
ALTER PROCEDURE dbo.sp_SaveCommercePricingDocument
    @Actor int,@DocumentID int=NULL,@Revision varchar(16)=NULL,@EffectiveFrom date,@EffectiveTo date=NULL,
    @Description nvarchar(1000)=NULL,@Items nvarchar(max),@Reason nvarchar(1000)=NULL,@Notes nvarchar(max)=NULL,@SetNotes bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_EDIT';
    IF @EffectiveFrom IS NULL OR @EffectiveTo<@EffectiveFrom OR ISNULL(ISJSON(@Items,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Items))>2500
        THROW 51211,'Invalid dates or items.',1;
    DECLARE @Lines table (LineNumber int PRIMARY KEY, ProductID int NULL, PriceType varchar(16), AmountText nvarchar(4000), RuleType varchar(10),
        QuantityOperator varchar(3), Minimum nvarchar(4000), Description nvarchar(500), Types nvarchar(max));
    INSERT @Lines
    SELECT CONVERT(int,j.[key])+1,p.ProductID,p.PriceType,p.Amount,p.RuleType,p.QuantityOperator,p.MinQuantity,p.Description,p.Types
    FROM OPENJSON(@Items) j CROSS APPLY OPENJSON(j.value) WITH (
        ProductID int '$.productId', PriceType varchar(16) '$.priceType', Amount nvarchar(4000) '$.amount', RuleType varchar(10) '$.ruleType',
        QuantityOperator varchar(3) '$.quantityOperator', MinQuantity nvarchar(4000) '$.minQuantity', Description nvarchar(500) '$.description',
        Types nvarchar(max) '$.customerTypes' AS JSON
    ) p;
    IF (SELECT COUNT(*) FROM @Lines)<>(SELECT COUNT(*) FROM OPENJSON(@Items))
       OR EXISTS (
        SELECT 1 FROM @Lines l WHERE l.ProductID IS NULL OR l.PriceType IS NULL OR l.PriceType NOT IN ('SALE_BASE','SALE_CONDITIONAL','CONSUMER')
          OR NULLIF(l.AmountText,N'') IS NULL OR l.AmountText COLLATE Latin1_General_BIN2 LIKE N'%[^0-9]%' OR TRY_CONVERT(decimal(19,0),l.AmountText) IS NULL
          OR (l.PriceType<>'SALE_CONDITIONAL' AND (l.RuleType IS NOT NULL OR l.Minimum IS NOT NULL OR l.QuantityOperator IS NOT NULL OR EXISTS(SELECT 1 FROM OPENJSON(l.Types))))
          OR (l.PriceType='SALE_CONDITIONAL' AND (
                l.RuleType IS NULL OR l.RuleType NOT IN ('CUSTOMER','QUANTITY','COMBINED')
                OR (l.RuleType IN ('CUSTOMER','COMBINED') AND (ISNULL(ISJSON(l.Types,ARRAY),0)<>1 OR NOT EXISTS(SELECT 1 FROM OPENJSON(l.Types))))
                OR (l.RuleType='QUANTITY' AND EXISTS(SELECT 1 FROM OPENJSON(l.Types)))
                OR (l.RuleType='CUSTOMER' AND (l.Minimum IS NOT NULL OR l.QuantityOperator IS NOT NULL))
                OR (l.RuleType IN ('QUANTITY','COMBINED') AND
                    (l.QuantityOperator IS NULL OR l.QuantityOperator NOT IN ('GTE','GT') OR NULLIF(l.Minimum,N'') IS NULL
                     OR l.Minimum COLLATE Latin1_General_BIN2 LIKE N'%[^0-9]%'
                     OR TRY_CONVERT(decimal(19,0),l.Minimum) IS NULL OR TRY_CONVERT(decimal(19,0),l.Minimum)<1
                     OR (l.QuantityOperator='GT' AND TRY_CONVERT(decimal(19,0),l.Minimum)=9999999999999999999))))))
        THROW 51211,'Invalid pricing row.',1;
    IF EXISTS (SELECT ProductID FROM @Lines GROUP BY ProductID
        HAVING SUM(CASE WHEN PriceType='SALE_BASE' THEN 1 ELSE 0 END)<>1 OR SUM(CASE WHEN PriceType='CONSUMER' THEN 1 ELSE 0 END)>1)
        THROW 51212,'Each product needs exactly one base price and at most one consumer price.',1;

    BEGIN TRAN;
    DECLARE @New bit=IIF(@DocumentID IS NULL,1,0);
    IF @New=1
    BEGIN
        INSERT dbo.CommercePricingDocuments(EffectiveFrom,EffectiveTo,Description,Notes,CreatedBy) VALUES(@EffectiveFrom,@EffectiveTo,@Description,NULLIF(TRIM(@Notes),N''),@Actor);
        SET @DocumentID=CONVERT(int,SCOPE_IDENTITY());
    END
    ELSE
    BEGIN
        UPDATE dbo.CommercePricingDocuments SET EffectiveFrom=@EffectiveFrom,EffectiveTo=@EffectiveTo,Description=@Description,
            Notes=CASE WHEN @SetNotes=1 OR @Notes IS NOT NULL THEN NULLIF(TRIM(@Notes),N'') ELSE Notes END,
            UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor
        WHERE DocumentID=@DocumentID AND Status='DRAFT' AND CONVERT(varchar(16),CONVERT(binary(8),Revision),2)=@Revision;
        IF @@ROWCOUNT<>1 THROW 51213,'Document changed or is not editable.',1;
    END;
    IF EXISTS(SELECT 1 FROM @Lines l WHERE NOT EXISTS (SELECT 1 FROM dbo.CommerceProducts p WITH(HOLDLOCK) WHERE p.ProductID=l.ProductID AND p.IsActive=1))
       OR EXISTS(SELECT 1 FROM @Lines l CROSS APPLY OPENJSON(l.Types) t WHERE TRY_CONVERT(int,t.value) IS NULL OR t.type<>2
            OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyTypes ct WITH(HOLDLOCK) WHERE ct.PartyTypeID=TRY_CONVERT(int,t.value) AND ct.IsActive=1) AND NOT EXISTS(SELECT 1 FROM dbo.CrmActivities a JOIN dbo.CrmPartyTypes pt ON pt.PartyTypeID=a.PartyTypeID
                   WHERE -a.ActivityID=TRY_CONVERT(int,t.value) AND a.IsActive=1 AND pt.IsActive=1))
        THROW 51211,'Invalid product or customer type.',1;
    DELETE FROM dbo.CommercePricingDocumentItems WHERE DocumentID=@DocumentID;
    INSERT dbo.CommercePricingDocumentItems(DocumentID,LineNumber,ProductID,PriceType,Amount,RuleType,QuantityOperator,MinQuantity,Description)
    SELECT @DocumentID,LineNumber,ProductID,PriceType,AmountText,RuleType,QuantityOperator,Minimum,Description FROM @Lines;
    INSERT dbo.CommercePricingItemCustomerTypes(ItemID,PartyTypeID)
    SELECT DISTINCT i.ItemID,TRY_CONVERT(int,t.value) FROM dbo.CommercePricingDocumentItems i
    JOIN @Lines l ON i.LineNumber=l.LineNumber CROSS APPLY OPENJSON(l.Types) t WHERE i.DocumentID=@DocumentID AND TRY_CONVERT(int,t.value)>0;
    INSERT dbo.CommercePricingItemCustomerActivities(ItemID,ActivityID)
    SELECT DISTINCT i.ItemID,-TRY_CONVERT(int,t.value) FROM dbo.CommercePricingDocumentItems i
    JOIN @Lines l ON i.LineNumber=l.LineNumber CROSS APPLY OPENJSON(l.Types) t
    WHERE i.DocumentID=@DocumentID AND TRY_CONVERT(int,t.value)<0;
    DECLARE @Action varchar(20)=IIF(@New=1,'CREATE','UPDATE');
    EXEC dbo.sp_RecordCommercePricingHistory @DocumentID,@Actor,@Action,@Reason;
    COMMIT;
    SELECT @DocumentID DocumentID;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_ImportCommercePricingDocumentItems
    @Actor int,@DocumentID int,@Revision varchar(16),@SupplierPartyID int,@Rows nvarchar(max),@Apply bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF @Apply=1 SET XACT_ABORT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_EDIT';

    IF @Apply IS NULL OR ISNULL(ISJSON(@Rows,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Rows)) NOT BETWEEN 1 AND 1000
        THROW 51211,'Invalid import payload or row count.',1;

    CREATE TABLE #Rows (
        Sequence int NOT NULL PRIMARY KEY,ExcelRow int NULL,ProductCode nvarchar(4000) COLLATE DATABASE_DEFAULT NULL,
        MatchCode nvarchar(80) COLLATE DATABASE_DEFAULT NULL, Sale nvarchar(4000) NULL,Consumer nvarchar(4000) NULL,
        ExpectedProductID int NULL,ProductID int NULL,BaseItemID int NULL,ConsumerItemID int NULL,ErrorCode varchar(32) NULL
    );
    DECLARE @LocalDigits nvarchar(20)=N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',@AsciiDigits nvarchar(20)=N'01234567890123456789';
    INSERT #Rows(Sequence,ExcelRow,ProductCode,MatchCode,Sale,Consumer,ExpectedProductID)
    SELECT CONVERT(int,j.[key])+1,p.ExcelRow,TRIM(p.ProductCode),
        CASE WHEN LEN(TRIM(p.ProductCode)) BETWEEN 1 AND 80 THEN TRANSLATE(TRIM(p.ProductCode),@LocalDigits,@AsciiDigits) END,
        p.Sale,p.Consumer,p.ExpectedProductID
    FROM OPENJSON(@Rows) j OUTER APPLY OPENJSON(CASE WHEN j.type=5 THEN j.value ELSE N'{}' END) WITH(
        ExcelRow int '$.row',ProductCode nvarchar(4000) '$.code',Sale nvarchar(4000) '$.sale',
        Consumer nvarchar(4000) '$.consumer',ExpectedProductID int '$.expectedProductId'
    ) p;
    IF EXISTS(SELECT 1 FROM #Rows WHERE ExcelRow IS NULL OR ExcelRow<2)
        OR EXISTS(SELECT ExcelRow FROM #Rows GROUP BY ExcelRow HAVING COUNT(*)>1)
        THROW 51211,'Invalid worksheet row numbers.',1;

    IF @Apply=1 BEGIN TRAN;
    DECLARE @CurrentRevision binary(8),@Status varchar(20);
    IF @Apply=1
    BEGIN
        -- Manual saves and status transitions serialize on the same document row.
        SELECT @CurrentRevision=Revision,@Status=Status FROM dbo.CommercePricingDocuments WITH(UPDLOCK,HOLDLOCK)
        WHERE DocumentID=@DocumentID;
        EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
        EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_EDIT';
    END
    ELSE
        SELECT @CurrentRevision=Revision,@Status=Status FROM dbo.CommercePricingDocuments WHERE DocumentID=@DocumentID;
    IF @Status IS NULL OR @Status<>'DRAFT' OR ISNULL(LEN(@Revision),0)<>16
        OR TRY_CONVERT(binary(8),@Revision,2) IS NULL OR TRY_CONVERT(binary(8),@Revision,2)<>@CurrentRevision
        THROW 51213,'Document changed or is not editable.',1;

    IF NOT EXISTS(SELECT 1 FROM dbo.CommerceProducts WITH(HOLDLOCK) WHERE SupplierPartyID=@SupplierPartyID AND IsActive=1)
        THROW 51210,'Supplier is outside the pricing product scope.',1;

    UPDATE r SET ErrorCode=CASE
        WHEN MatchCode IS NULL THEN 'INVALID_CODE'
        WHEN NOT EXISTS(SELECT 1 WHERE LEN(Sale) BETWEEN 1 AND 19 AND Sale COLLATE Latin1_General_BIN2 NOT LIKE N'%[^0-9]%'
                       AND TRY_CONVERT(decimal(19,0),Sale) IS NOT NULL) THEN 'INVALID_SALE'
        WHEN Consumer IS NOT NULL AND NOT EXISTS(SELECT 1 WHERE LEN(Consumer) BETWEEN 1 AND 19
                       AND Consumer COLLATE Latin1_General_BIN2 NOT LIKE N'%[^0-9]%'
                       AND TRY_CONVERT(decimal(19,0),Consumer) IS NOT NULL) THEN 'INVALID_CONSUMER'
        END
    FROM #Rows r;
    WITH Repeated AS (
        SELECT MatchCode FROM #Rows WHERE MatchCode IS NOT NULL GROUP BY MatchCode HAVING COUNT(*)>1
    )
    UPDATE r SET ErrorCode='DUPLICATE_CODE' FROM #Rows r JOIN Repeated d ON d.MatchCode=r.MatchCode
    WHERE r.ErrorCode IS NULL;

    SELECT TRANSLATE(p.ProductCode,@LocalDigits,@AsciiDigits) COLLATE DATABASE_DEFAULT MatchCode,
        COUNT(*) CandidateCount,MIN(p.ProductID) ProductID,MIN(CONVERT(int,p.IsActive)) IsActive
    INTO #SupplierCodes
    FROM dbo.CommerceProducts p WITH(HOLDLOCK)
    WHERE p.SupplierPartyID=@SupplierPartyID
    GROUP BY TRANSLATE(p.ProductCode,@LocalDigits,@AsciiDigits) COLLATE DATABASE_DEFAULT;
    UPDATE r SET ProductID=CASE WHEN c.CandidateCount=1 THEN c.ProductID END,
        ErrorCode=CASE WHEN c.CandidateCount IS NULL THEN 'NOT_IN_SUPPLIER'
            WHEN c.CandidateCount>1 THEN 'AMBIGUOUS_CODE'
            WHEN c.IsActive=0 THEN 'INACTIVE_PRODUCT'
            WHEN @Apply=1 AND (r.ExpectedProductID IS NULL OR r.ExpectedProductID<>c.ProductID) THEN 'PRODUCT_CHANGED'
            END
    FROM #Rows r LEFT JOIN #SupplierCodes c ON c.MatchCode=r.MatchCode WHERE r.ErrorCode IS NULL;
    UPDATE r SET BaseItemID=b.ItemID,ConsumerItemID=c.ItemID
    FROM #Rows r
    LEFT JOIN dbo.CommercePricingDocumentItems b ON b.DocumentID=@DocumentID AND b.ProductID=r.ProductID AND b.PriceType='SALE_BASE'
    LEFT JOIN dbo.CommercePricingDocumentItems c ON c.DocumentID=@DocumentID AND c.ProductID=r.ProductID AND c.PriceType='CONSUMER'
    WHERE r.ErrorCode IS NULL;

    DECLARE @ExistingCount int,@LastLine int,@NewItems int,@CapacityExceeded bit;
    SELECT @ExistingCount=COUNT(*),@LastLine=ISNULL(MAX(LineNumber),0)
    FROM dbo.CommercePricingDocumentItems WHERE DocumentID=@DocumentID;
    SELECT @NewItems=COALESCE(SUM(CASE WHEN BaseItemID IS NULL THEN 1 ELSE 0 END
        + CASE WHEN Consumer IS NOT NULL AND ConsumerItemID IS NULL THEN 1 ELSE 0 END),0)
    FROM #Rows WHERE ErrorCode IS NULL;
    SET @CapacityExceeded=CONVERT(bit,CASE WHEN @ExistingCount+@NewItems>2500 OR
        CONVERT(bigint,@LastLine)+@NewItems>2147483647 THEN 1 ELSE 0 END);

    IF @Apply=1
    BEGIN
        IF @CapacityExceeded=1 THROW 51216,'The document item capacity would be exceeded.',1;
        IF EXISTS(SELECT 1 FROM #Rows WHERE ErrorCode IS NOT NULL) THROW 51217,'The price import is no longer valid.',1;

        UPDATE i SET Amount=CONVERT(decimal(19,0),r.Sale)
        FROM dbo.CommercePricingDocumentItems i JOIN #Rows r ON i.ItemID=r.BaseItemID
        WHERE i.Amount<>CONVERT(decimal(19,0),r.Sale);
        DECLARE @Changes int=@@ROWCOUNT;
        UPDATE i SET Amount=CONVERT(decimal(19,0),r.Consumer)
        FROM dbo.CommercePricingDocumentItems i JOIN #Rows r ON i.ItemID=r.ConsumerItemID
        WHERE r.Consumer IS NOT NULL AND i.Amount<>CONVERT(decimal(19,0),r.Consumer);
        SET @Changes+=@@ROWCOUNT;

        INSERT dbo.CommercePricingDocumentItems(DocumentID,LineNumber,ProductID,PriceType,Amount)
        SELECT @DocumentID,@LastLine+ROW_NUMBER() OVER(ORDER BY Sequence,Position),ProductID,PriceType,Amount
        FROM (
            SELECT Sequence,ProductID,1 Position,'SALE_BASE' PriceType,CONVERT(decimal(19,0),Sale) Amount
            FROM #Rows WHERE BaseItemID IS NULL
            UNION ALL
            SELECT Sequence,ProductID,2,'CONSUMER',CONVERT(decimal(19,0),Consumer)
            FROM #Rows WHERE ConsumerItemID IS NULL AND Consumer IS NOT NULL
        ) newItems;
        SET @Changes+=@@ROWCOUNT;
        IF @Changes>0
        BEGIN
            UPDATE dbo.CommercePricingDocuments SET UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor WHERE DocumentID=@DocumentID;
            EXEC dbo.sp_RecordCommercePricingHistory @DocumentID,@Actor,'UPDATE',N'ورود گروهی قیمت پایه از اکسل';
        END;
        COMMIT;
        SELECT @DocumentID DocumentID;
        RETURN;
    END;

    SELECT COUNT(*) TotalRows,COUNT(*)-COUNT(ErrorCode) ValidRows,COUNT(ErrorCode) InvalidRows,
        SUM(CASE WHEN ErrorCode IS NULL AND BaseItemID IS NULL THEN 1 ELSE 0 END) NewProducts,
        SUM(CASE WHEN ErrorCode IS NULL AND BaseItemID IS NOT NULL THEN 1 ELSE 0 END) UpdatedProducts,
        @CapacityExceeded CapacityExceeded FROM #Rows;
    SELECT ExcelRow,ProductCode,ProductID,ErrorCode FROM #Rows ORDER BY Sequence;
END
GO
