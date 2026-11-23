-- Pricing depends on CommerceProducts and product packaging from patch 177.
IF OBJECT_ID('dbo.CommercePricingDocuments','U') IS NULL
BEGIN
CREATE TABLE dbo.CommercePricingDocuments (
    DocumentID int IDENTITY PRIMARY KEY,
    EffectiveFrom date NOT NULL,
    EffectiveTo date NULL,
    Description nvarchar(1000) NULL,
    Status varchar(20) NOT NULL DEFAULT 'DRAFT' CHECK (Status IN ('DRAFT','PENDING_APPROVAL','APPROVED','CANCELLED')),
    CreatedAt datetime2 NOT NULL DEFAULT SYSDATETIME(), CreatedBy int NOT NULL REFERENCES dbo.Users(UserID),
    UpdatedAt datetime2 NULL, UpdatedBy int NULL REFERENCES dbo.Users(UserID),
    ApprovedAt datetime2 NULL, ApprovedBy int NULL REFERENCES dbo.Users(UserID),
    CancelledAt datetime2 NULL, CancelledBy int NULL REFERENCES dbo.Users(UserID),
    CancellationReason nvarchar(1000) NULL,
    Revision rowversion,
    CHECK (EffectiveTo IS NULL OR EffectiveTo>=EffectiveFrom)
);
CREATE INDEX IX_CommercePricingDocuments_Effective ON dbo.CommercePricingDocuments(Status,EffectiveFrom DESC);
CREATE TABLE dbo.CommercePricingDocumentItems (
    ItemID int IDENTITY PRIMARY KEY,
    DocumentID int NOT NULL REFERENCES dbo.CommercePricingDocuments(DocumentID),
    LineNumber int NOT NULL,
    ProductID int NOT NULL REFERENCES dbo.CommerceProducts(ProductID),
    PriceType varchar(16) NOT NULL CHECK (PriceType IN ('SALE_BASE','SALE_CONDITIONAL','CONSUMER')),
    Amount decimal(19,0) NOT NULL CHECK(Amount>=0),
    RuleType varchar(10) NULL,
    QuantityOperator varchar(3) NULL,
    MinQuantity decimal(19,0) NULL,
    Description nvarchar(500) NULL,
    UNIQUE(DocumentID,LineNumber),
    CHECK ((PriceType<>'SALE_CONDITIONAL' AND RuleType IS NULL AND QuantityOperator IS NULL AND MinQuantity IS NULL)
        OR (PriceType='SALE_CONDITIONAL' AND RuleType IS NOT NULL AND (
            (RuleType='CUSTOMER' AND QuantityOperator IS NULL AND MinQuantity IS NULL)
            OR (RuleType IN ('QUANTITY','COMBINED') AND QuantityOperator IS NOT NULL AND QuantityOperator IN ('GTE','GT') AND MinQuantity IS NOT NULL AND MinQuantity>=1))))
);
CREATE UNIQUE INDEX UX_CommercePricingItems_Base ON dbo.CommercePricingDocumentItems(DocumentID,ProductID) WHERE PriceType='SALE_BASE';
CREATE UNIQUE INDEX UX_CommercePricingItems_Consumer ON dbo.CommercePricingDocumentItems(DocumentID,ProductID) WHERE PriceType='CONSUMER';
CREATE INDEX IX_CommercePricingItems_Product ON dbo.CommercePricingDocumentItems(ProductID,PriceType,DocumentID);
CREATE TABLE dbo.CommercePricingItemCustomerTypes (
    ItemID int NOT NULL REFERENCES dbo.CommercePricingDocumentItems(ItemID) ON DELETE CASCADE,
    PartyTypeID int NOT NULL REFERENCES dbo.CrmPartyTypes(PartyTypeID),
    PRIMARY KEY (ItemID,PartyTypeID)
);
CREATE TABLE dbo.CommercePricingHistory (
    HistoryID bigint IDENTITY PRIMARY KEY,
    DocumentID int NOT NULL REFERENCES dbo.CommercePricingDocuments(DocumentID),
    Action varchar(20) NOT NULL,
    Actor int NOT NULL REFERENCES dbo.Users(UserID),
    ChangedAt datetime2 NOT NULL DEFAULT SYSDATETIME(),
    Reason nvarchar(1000) NULL,
    Snapshot nvarchar(max) NOT NULL CHECK(ISJSON(Snapshot)=1)
);
CREATE INDEX IX_CommercePricingHistory_Document ON dbo.CommercePricingHistory(DocumentID,HistoryID DESC);
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_RequireCommercePricingPermission @Actor int,@Code nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (
        SELECT 1 FROM dbo.Permissions p JOIN dbo.RolePermissions rp ON rp.PermissionID=p.PermissionID
        JOIN dbo.UserRoles ur ON ur.RoleID=rp.RoleID JOIN dbo.Roles r ON r.RoleID=ur.RoleID
        WHERE p.PermissionCode=@Code AND ur.UserID=@Actor AND p.IsActive=1 AND rp.IsActive=1
          AND rp.CanAccess=1 AND ur.IsActive=1 AND r.IsActive=1
    ) THROW 51210,'Pricing permission required.',1;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommercePricingDocument @Actor int,@DocumentID int
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    SELECT d.DocumentID,d.EffectiveFrom,d.EffectiveTo,d.Description,d.Status,d.CreatedAt,d.UpdatedAt,d.ApprovedAt,d.CancelledAt,d.CancellationReason,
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
CREATE OR ALTER PROCEDURE dbo.sp_GetCommercePricingDocuments @Actor int,@Page int=1,@Size int=20,@Search nvarchar(200)=NULL,@Statuses nvarchar(max)=NULL,@Sort varchar(16)='number',@Desc bit=1,@NumberSearch varchar(12)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    SELECT d.DocumentID,d.EffectiveFrom,d.EffectiveTo,d.Description,d.Status,d.CreatedAt,
        TRIM(CONCAT(c.FirstName,N' ',c.LastName)) CreatedByName,TRIM(CONCAT(a.FirstName,N' ',a.LastName)) ApprovedByName,
        (SELECT COUNT(DISTINCT i.ProductID) FROM dbo.CommercePricingDocumentItems i WHERE i.DocumentID=d.DocumentID) ProductCount,
        (SELECT COUNT(*) FROM dbo.CommercePricingDocumentItems i WHERE i.DocumentID=d.DocumentID) ItemCount
    INTO #Documents
    FROM dbo.CommercePricingDocuments d JOIN dbo.Users c ON c.UserID=d.CreatedBy LEFT JOIN dbo.Users a ON a.UserID=d.ApprovedBy
    WHERE (@Search IS NULL OR CHARINDEX(@Search,d.Description)>0)
      AND (@NumberSearch IS NULL OR CHARINDEX(@NumberSearch,CONVERT(varchar(12),d.DocumentID))>0)
      AND (NOT EXISTS(SELECT 1 FROM OPENJSON(@Statuses)) OR d.Status IN(SELECT value FROM OPENJSON(@Statuses)));
    SELECT COUNT(*) Total FROM #Documents;
    SELECT * FROM #Documents
    ORDER BY
       CASE WHEN @Desc=0 AND @Sort='effective' THEN EffectiveFrom END,
       CASE WHEN @Desc=1 AND @Sort='effective' THEN EffectiveFrom END DESC,
       CASE WHEN @Desc=0 AND @Sort='number' THEN DocumentID END,
       DocumentID DESC
    OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommercePricingLookups @Actor int,@Search nvarchar(150)=NULL,@ProductID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    SELECT TOP(30) p.ProductID,p.Name,p.ProductCode,p.Barcode,COALESCE(NULLIF(s.TradeName,N''),s.OfficialName) SupplierName
    FROM dbo.CommerceProducts p JOIN dbo.CrmParties s ON s.PartyID=p.SupplierPartyID
    WHERE p.IsActive=1 AND (@Search IS NULL OR CHARINDEX(@Search,p.Name)>0 OR CHARINDEX(@Search,p.ProductCode)>0 OR CHARINDEX(@Search,p.Barcode)>0)
    ORDER BY p.Name,p.ProductID;
    EXEC dbo.sp_Crm_GetPartyTypes @SearchText=NULL,@IsActive=1;
    SELECT l.Position,t.Name,l.Factor,l.CanOrder FROM dbo.CommerceProductPackagingLevels l
    JOIN dbo.PackagingTypes t ON t.PackagingTypeID=l.PackagingTypeID WHERE l.ProductID=@ProductID ORDER BY l.Position DESC;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_RecordCommercePricingHistory
    @DocumentID int,@Actor int,@Action varchar(20),@Reason nvarchar(1000)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Snapshot nvarchar(max)=(
        SELECT d.DocumentID,d.Status,d.EffectiveFrom,d.EffectiveTo,d.Description,d.CreatedAt,d.CreatedBy,d.UpdatedAt,d.UpdatedBy,d.ApprovedAt,d.ApprovedBy,d.CancelledAt,d.CancelledBy,d.CancellationReason,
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
    @Description nvarchar(1000)=NULL,@Items nvarchar(max),@Reason nvarchar(1000)=NULL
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
        INSERT dbo.CommercePricingDocuments(EffectiveFrom,EffectiveTo,Description,CreatedBy) VALUES(@EffectiveFrom,@EffectiveTo,@Description,@Actor);
        SET @DocumentID=CONVERT(int,SCOPE_IDENTITY());
    END
    ELSE
    BEGIN
        UPDATE dbo.CommercePricingDocuments SET EffectiveFrom=@EffectiveFrom,EffectiveTo=@EffectiveTo,Description=@Description,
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
CREATE OR ALTER PROCEDURE dbo.sp_SetCommercePricingDocumentStatus
    @Actor int,@DocumentID int,@Revision varchar(16),@Action varchar(12),@Reason nvarchar(1000)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @Action IS NULL OR @Action NOT IN ('SUBMIT','APPROVE','CANCEL','RETURN') THROW 51211,'Invalid document action.',1;
    DECLARE @Permission nvarchar(100)=CASE @Action WHEN 'SUBMIT' THEN N'COMMERCE_PRICING_EDIT'
        WHEN 'CANCEL' THEN N'COMMERCE_PRICING_CANCEL' ELSE N'COMMERCE_PRICING_APPROVE' END;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_VIEW';
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,@Permission;
    IF @Action='CANCEL' AND NULLIF(TRIM(@Reason),N'') IS NULL THROW 51211,'Cancellation reason required.',1;
    BEGIN TRAN;
    IF @Action IN ('APPROVE','CANCEL')
    BEGIN
        DECLARE @Lock int;
        EXEC @Lock=sys.sp_getapplock @Resource=N'CommercePricingDocumentApproval',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @Lock<0 THROW 51213,'Could not acquire pricing approval lock.',1;
    END;
    DECLARE @Status varchar(20),@Effective date;
    SELECT @Status=Status,@Effective=EffectiveFrom FROM dbo.CommercePricingDocuments WITH(UPDLOCK,HOLDLOCK)
    WHERE DocumentID=@DocumentID AND CONVERT(varchar(16),CONVERT(binary(8),Revision),2)=@Revision;
    IF @Status IS NULL OR (@Action='SUBMIT' AND @Status<>'DRAFT') OR (@Action IN ('APPROVE','RETURN') AND @Status<>'PENDING_APPROVAL')
       OR (@Action='CANCEL' AND @Status='CANCELLED')
        THROW 51213,'Document changed or transition is not allowed.',1;
    IF @Action IN ('SUBMIT','APPROVE')
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM dbo.CommercePricingDocumentItems WHERE DocumentID=@DocumentID)
            OR EXISTS(SELECT ProductID FROM dbo.CommercePricingDocumentItems WHERE DocumentID=@DocumentID GROUP BY ProductID
                HAVING SUM(CASE WHEN PriceType='SALE_BASE' THEN 1 ELSE 0 END)<>1)
            OR EXISTS(SELECT 1 FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommerceProducts p WITH(HOLDLOCK) ON p.ProductID=i.ProductID
                      WHERE i.DocumentID=@DocumentID AND p.IsActive=0)
            OR EXISTS(SELECT 1 FROM dbo.CommercePricingDocumentItems i WHERE i.DocumentID=@DocumentID AND i.RuleType IN ('COMBINED','CUSTOMER')
                      AND (NOT EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerTypes t WHERE t.ItemID=i.ItemID)
                        OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerTypes t JOIN dbo.CrmPartyTypes ct WITH(HOLDLOCK)
                              ON ct.PartyTypeID=t.PartyTypeID WHERE t.ItemID=i.ItemID AND ct.IsActive=0)))
            THROW 51212,'Document contains invalid products or prices.',1;
        IF EXISTS(SELECT ProductID,RuleType,COALESCE(CONVERT(decimal(20,0),MinQuantity)+IIF(QuantityOperator='GT',1,0),0)
                  FROM dbo.CommercePricingDocumentItems WHERE DocumentID=@DocumentID AND PriceType='SALE_CONDITIONAL'
                  GROUP BY ProductID,RuleType,COALESCE(CONVERT(decimal(20,0),MinQuantity)+IIF(QuantityOperator='GT',1,0),0)
                  HAVING COUNT(*)>1)
            THROW 51214,'Conflicting rules have the same priority and threshold.',1;
    END;
    IF @Action='APPROVE' AND EXISTS (
        SELECT 1 FROM dbo.CommercePricingDocumentItems i
        JOIN dbo.CommercePricingDocumentItems other ON other.ProductID=i.ProductID AND other.PriceType='SALE_BASE' AND other.DocumentID<>@DocumentID
        JOIN dbo.CommercePricingDocuments d ON d.DocumentID=other.DocumentID AND d.Status='APPROVED' AND d.EffectiveFrom=@Effective
        WHERE i.DocumentID=@DocumentID AND i.PriceType='SALE_BASE')
        THROW 51214,'Another approved document has this product and effective date.',1;
    UPDATE dbo.CommercePricingDocuments SET
        Status=CASE @Action WHEN 'SUBMIT' THEN 'PENDING_APPROVAL' WHEN 'APPROVE' THEN 'APPROVED' WHEN 'RETURN' THEN 'DRAFT' ELSE 'CANCELLED' END,
        UpdatedAt=SYSDATETIME(),UpdatedBy=@Actor,
        ApprovedAt=CASE WHEN @Action='APPROVE' THEN SYSDATETIME() ELSE ApprovedAt END,
        ApprovedBy=CASE WHEN @Action='APPROVE' THEN @Actor ELSE ApprovedBy END,
        CancelledAt=CASE WHEN @Action='CANCEL' THEN SYSDATETIME() ELSE CancelledAt END,
        CancelledBy=CASE WHEN @Action='CANCEL' THEN @Actor ELSE CancelledBy END,
        CancellationReason=CASE WHEN @Action='CANCEL' THEN @Reason ELSE CancellationReason END
    WHERE DocumentID=@DocumentID;
    EXEC dbo.sp_RecordCommercePricingHistory @DocumentID,@Actor,@Action,@Reason;
    COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommercePricingHistory @Actor int,@DocumentID int=NULL,@ProductID int=NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.sp_RequireCommercePricingPermission @Actor,N'COMMERCE_PRICING_HISTORY';
    SELECT h.HistoryID,h.DocumentID,h.Action,h.ChangedAt,h.Reason,h.Snapshot,TRIM(CONCAT(u.FirstName,N' ',u.LastName)) ActorName
    FROM dbo.CommercePricingHistory h JOIN dbo.Users u ON u.UserID=h.Actor
    WHERE (@DocumentID IS NOT NULL OR @ProductID IS NOT NULL)
      AND (@DocumentID IS NULL OR h.DocumentID=@DocumentID)
      AND (@ProductID IS NULL OR EXISTS(SELECT 1 FROM OPENJSON(h.Snapshot,'$.Items') WITH(ProductID int '$.ProductID') i WHERE i.ProductID=@ProductID))
    ORDER BY h.HistoryID DESC;
END
GO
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
    END
    ELSE
    BEGIN
        IF EXISTS(SELECT 1 FROM OPENJSON(@CustomerTypes) j WHERE j.type<>2 OR NOT EXISTS(
            SELECT 1 FROM dbo.CrmPartyTypes t WHERE t.PartyTypeID=TRY_CONVERT(int,j.value) AND t.IsActive=1))
            THROW 51211,'Invalid customer types.',1;
        INSERT @Types SELECT DISTINCT TRY_CONVERT(int,value) FROM OPENJSON(@CustomerTypes);
    END;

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

    DECLARE @SaleDocument int,@SaleEnd date,@ConsumerDocument int,@ConsumerEnd date,@Consumer decimal(19,0),
        @Sale decimal(19,0),@SelectedItem int,@Reason varchar(16);
    SELECT TOP(1) @SaleDocument=d.DocumentID,@SaleEnd=d.EffectiveTo
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
    WHERE i.ProductID=@ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf
    ORDER BY d.EffectiveFrom DESC;
    IF @SaleEnd<@AsOf SET @SaleDocument=NULL;
    SELECT TOP(1) @Consumer=i.Amount,@ConsumerDocument=d.DocumentID,@ConsumerEnd=d.EffectiveTo
    FROM dbo.CommercePricingDocumentItems i JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
    WHERE i.ProductID=@ProductID AND i.PriceType='CONSUMER' AND d.Status='APPROVED' AND d.EffectiveFrom<=@AsOf
    ORDER BY d.EffectiveFrom DESC;
    IF @ConsumerEnd<@AsOf SELECT @Consumer=NULL,@ConsumerDocument=NULL;

    SELECT TOP(1) @Sale=i.Amount,@SelectedItem=i.ItemID,@Reason=COALESCE(i.RuleType,i.PriceType)
    FROM dbo.CommercePricingDocumentItems i
    WHERE i.DocumentID=@SaleDocument AND i.ProductID=@ProductID AND (
      i.PriceType='SALE_BASE' OR (i.PriceType='SALE_CONDITIONAL'
        AND (i.RuleType='QUANTITY' OR EXISTS(SELECT 1 FROM dbo.CommercePricingItemCustomerTypes t JOIN @Types c ON c.PartyTypeID=t.PartyTypeID WHERE t.ItemID=i.ItemID))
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
INSERT dbo.Permissions(PermissionCode,PermissionName,PermissionGroup)
SELECT p.Code,p.Title,N'بازرگانی و فروش'
FROM (VALUES (N'COMMERCE_PRICING_VIEW',N'مشاهده قیمت‌گذاری'),(N'COMMERCE_PRICING_EDIT',N'ثبت و ویرایش سند قیمت'),
    (N'COMMERCE_PRICING_APPROVE',N'تأیید سند قیمت'),(N'COMMERCE_PRICING_CANCEL',N'ابطال سند قیمت'),
    (N'COMMERCE_PRICING_HISTORY',N'مشاهده تاریخچه قیمت')) p(Code,Title)
WHERE NOT EXISTS(SELECT 1 FROM dbo.Permissions x WHERE x.PermissionCode=p.Code);
GO
DECLARE @Parent int=(SELECT ParentID FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1);
IF @Parent IS NULL THROW 51211,'Commerce products menu is missing.',1;
IF NOT EXISTS(SELECT 1 FROM dbo.Menu WHERE Url=N'/commerce/pricing')
    EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'قیمت‌گذاری کالا',@MenuKind=N'PAGE',@Url=N'/commerce/pricing',@Icon=N'DollarOutlined',@SortOrder=3;
DECLARE @Menu int=(SELECT MenuID FROM dbo.Menu WHERE ParentID=@Parent AND Url=N'/commerce/pricing' AND IsActive=1);
IF @Menu IS NULL THROW 51211,'Pricing menu is missing.',1;
INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT r.RoleID,@Menu,1,1 FROM dbo.Roles r WHERE r.RoleID=1 AND r.IsActive=1
AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus rm WHERE rm.RoleID=r.RoleID AND rm.MenuID=@Menu);
INSERT dbo.RolePermissions(RoleID,PermissionID,CanAccess,IsActive)
SELECT r.RoleID,p.PermissionID,1,1 FROM dbo.Roles r CROSS JOIN dbo.Permissions p
WHERE r.RoleID=1 AND r.IsActive=1 AND p.PermissionCode IN
    (N'COMMERCE_PRICING_VIEW',N'COMMERCE_PRICING_EDIT',N'COMMERCE_PRICING_APPROVE',N'COMMERCE_PRICING_CANCEL',N'COMMERCE_PRICING_HISTORY')
AND NOT EXISTS(SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleID=r.RoleID AND rp.PermissionID=p.PermissionID);
GO
