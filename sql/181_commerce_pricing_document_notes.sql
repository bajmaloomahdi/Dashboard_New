-- Requires patch 180. Preserve the existing positional procedure arguments.
IF COL_LENGTH('dbo.CommercePricingDocuments','Notes') IS NULL
    ALTER TABLE dbo.CommercePricingDocuments ADD Notes nvarchar(max) NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommercePricingDocument @Actor int,@DocumentID int
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    SELECT d.DocumentID,d.EffectiveFrom,d.EffectiveTo,d.Description,d.Notes,d.Status,d.CreatedAt,d.UpdatedAt,d.ApprovedAt,d.CancelledAt,d.CancellationReason,
        CONVERT(varchar(16),CONVERT(binary(8),d.Revision),2) Revision,
        TRIM(CONCAT(c.FirstName,N' ',c.LastName)) CreatedByName,TRIM(CONCAT(u.FirstName,N' ',u.LastName)) UpdatedByName,
        TRIM(CONCAT(a.FirstName,N' ',a.LastName)) ApprovedByName,TRIM(CONCAT(x.FirstName,N' ',x.LastName)) CancelledByName
    FROM dbo.CommercePricingDocuments d JOIN dbo.Users c ON c.UserID=d.CreatedBy
    LEFT JOIN dbo.Users u ON u.UserID=d.UpdatedBy LEFT JOIN dbo.Users a ON a.UserID=d.ApprovedBy LEFT JOIN dbo.Users x ON x.UserID=d.CancelledBy
    WHERE d.DocumentID=@DocumentID;
    SELECT i.ItemID,i.LineNumber,i.ProductID,p.Name ProductName,p.ProductCode, i.PriceType,CONVERT(varchar(19),i.Amount) Amount,
        i.RuleType,i.QuantityOperator,CONVERT(varchar(19),i.MinQuantity) MinQuantity,i.Description,
        (SELECT PartyTypeID FROM dbo.CommercePricingItemCustomerTypes t WHERE t.ItemID=i.ItemID ORDER BY PartyTypeID FOR JSON PATH) CustomerTypes
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommerceProducts p ON p.ProductID=i.ProductID
    WHERE i.DocumentID=@DocumentID ORDER BY i.LineNumber;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_RecordCommercePricingHistory
    @DocumentID int,@Actor int,@Action varchar(20),@Reason nvarchar(1000)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Snapshot nvarchar(max)=(
        SELECT d.DocumentID,d.Status,d.EffectiveFrom,d.EffectiveTo,d.Description,d.Notes,d.CreatedAt,d.CreatedBy,d.UpdatedAt,d.UpdatedBy,d.ApprovedAt,d.ApprovedBy,d.CancelledAt,d.CancelledBy,d.CancellationReason,
            JSON_QUERY((SELECT i.LineNumber,i.ProductID,i.PriceType,CONVERT(varchar(19),i.Amount) Amount,i.RuleType,
                i.QuantityOperator,CONVERT(varchar(19),i.MinQuantity) MinQuantity,i.Description,
                JSON_QUERY((SELECT t.PartyTypeID FROM dbo.CommercePricingItemCustomerTypes t WHERE t.ItemID=i.ItemID ORDER BY t.PartyTypeID FOR JSON PATH)) CustomerTypes
                FROM dbo.CommercePricingDocumentItems i WHERE i.DocumentID=d.DocumentID ORDER BY i.LineNumber FOR JSON PATH)) Items
        FROM dbo.CommercePricingDocuments d WHERE d.DocumentID=@DocumentID FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);
    INSERT dbo.CommercePricingHistory(DocumentID,Action,Actor,Reason,Snapshot) VALUES(@DocumentID,@Action,@Actor,@Reason,@Snapshot);
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_SaveCommercePricingDocument
    @Actor int,@DocumentID int=NULL,@Revision varchar(16)=NULL,@EffectiveFrom date,@EffectiveTo date=NULL,
    @Description nvarchar(1000)=NULL,@Items nvarchar(max),@Reason nvarchar(1000)=NULL,@Notes nvarchar(max)=NULL,@SetNotes bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_EDIT';
    IF @EffectiveFrom IS NULL OR @EffectiveTo<@EffectiveFrom OR ISNULL(ISJSON(@Items,ARRAY),0)<>1 OR (SELECT COUNT(*) FROM OPENJSON(@Items))>500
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
            OR NOT EXISTS(SELECT 1 FROM dbo.CrmPartyTypes ct WITH(HOLDLOCK) WHERE ct.PartyTypeID=TRY_CONVERT(int,t.value) AND ct.IsActive=1))
        THROW 51211,'Invalid product or customer type.',1;
    DELETE FROM dbo.CommercePricingDocumentItems WHERE DocumentID=@DocumentID;
    INSERT dbo.CommercePricingDocumentItems(DocumentID,LineNumber,ProductID,PriceType,Amount,RuleType,QuantityOperator,MinQuantity,Description)
    SELECT @DocumentID,LineNumber,ProductID,PriceType,AmountText,RuleType,QuantityOperator,Minimum,Description FROM @Lines;
    INSERT dbo.CommercePricingItemCustomerTypes(ItemID,PartyTypeID)
    SELECT DISTINCT i.ItemID,TRY_CONVERT(int,t.value) FROM dbo.CommercePricingDocumentItems i
    JOIN @Lines l ON i.LineNumber=l.LineNumber CROSS APPLY OPENJSON(l.Types) t WHERE i.DocumentID=@DocumentID;
    DECLARE @Action varchar(20)=IIF(@New=1,'CREATE','UPDATE');
    EXEC dbo.sp_RecordCommercePricingHistory @DocumentID,@Actor,@Action,@Reason;
    COMMIT;
    SELECT @DocumentID DocumentID;
END
GO
