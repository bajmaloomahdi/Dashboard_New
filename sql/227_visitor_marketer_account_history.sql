-- Requires patch 226. Keep existing customer and supplier history modes unchanged.
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders
    @Actor int, @Mode varchar(8), @Channel varchar(8)=NULL,
    @Search nvarchar(150)=NULL, @FromDate date=NULL, @ThroughDate date=NULL,
    @Page int=1, @Size int=100, @OrderIDs nvarchar(max)=NULL, @Status varchar(16)=NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @Mode='MARKETER'
    BEGIN
        IF @Page IS NULL OR @Page<1 OR @Size IS NULL OR @Size NOT BETWEEN 1 AND 100
           OR (@OrderIDs IS NOT NULL AND ISNULL(ISJSON(@OrderIDs,ARRAY),0)<>1)
           OR (SELECT COUNT(*) FROM OPENJSON(@OrderIDs))>100
           OR (@Status IS NOT NULL AND @Status<>'CONFIRMED')
            THROW 51293,'Invalid marketer history filters.',1;

        DECLARE @SearchTerm nvarchar(150)=NULLIF(LTRIM(RTRIM(@Search)),N'');
        DECLARE @SearchCode nvarchar(150)=TRANSLATE(@SearchTerm,N'۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩',N'01234567890123456789');
        SELECT o.OrderID
        INTO #MarketerOrderMatches
        FROM dbo.CommerceOrders o
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        WHERE s.Channel='MARKETER' AND s.ActorUserID=@Actor
          AND EXISTS (SELECT 1 FROM dbo.Users u WHERE u.UserID=@Actor AND u.IsActive=1
              AND u.IsLocked=0 AND u.CrmPersonID IS NOT NULL AND u.CrmPartyID IS NULL)
          AND EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
              WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID)
          AND (@OrderIDs IS NULL OR EXISTS (SELECT 1 FROM OPENJSON(@OrderIDs) requested
              WHERE TRY_CONVERT(bigint,requested.value)=o.OrderID))
          AND (@FromDate IS NULL OR s.CreatedAt>=@FromDate)
          AND (@ThroughDate IS NULL OR CONVERT(date,s.CreatedAt)<=@ThroughDate)
          AND (@SearchTerm IS NULL OR CHARINDEX(@SearchTerm,c.OfficialName)>0
              OR CHARINDEX(@SearchTerm,c.TradeName)>0 OR CHARINDEX(@SearchTerm,o.BrandName)>0
              OR CHARINDEX(@SearchCode,CONVERT(varchar(20),o.OrderID))>0);

        SELECT COUNT(*) AS Total FROM #MarketerOrderMatches;
        ;WITH PageOrders AS (
            SELECT OrderID FROM #MarketerOrderMatches
            ORDER BY OrderID DESC
            OFFSET (CONVERT(bigint,@Page)-1)*@Size ROWS FETCH NEXT @Size ROWS ONLY
        )
        SELECT CONVERT(varchar(20),o.OrderID) AS OrderID,o.BrandName,o.SupplierName,o.ResponsibleName,
            CONVERT(varchar(38),o.PayableRial) AS PayableRial,s.CreatedAt,s.Payment,s.Notes,o.PricingSnapshot,
            COALESCE(NULLIF(c.TradeName,N''),c.OfficialName) AS CustomerName,
            CONVERT(varchar(20),s.CustomerPartyID) AS CustomerCode,
            COALESCE(NULLIF(seller.TradeName,N''),seller.OfficialName) AS OperationalSellerName,
            (SELECT COUNT(*) FROM dbo.CommerceOrderLines l WHERE l.OrderID=o.OrderID AND l.LineKind='BUY') AS ItemCount,
            'CONFIRMED' AS Status
        FROM PageOrders p
        JOIN dbo.CommerceOrders o ON o.OrderID=p.OrderID
        JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
        JOIN dbo.CrmParties c ON c.PartyID=s.CustomerPartyID
        LEFT JOIN dbo.CrmParties seller ON seller.PartyID=s.OperationalSellerPartyID
        WHERE s.Channel='MARKETER' AND s.ActorUserID=@Actor
        ORDER BY o.OrderID DESC;
        RETURN;
    END;

    DECLARE @OwnParty int, @Active bit = 0, @CanViewAll bit = 0;
    SELECT @OwnParty = CrmPartyID, @Active = 1
    FROM dbo.Users
    WHERE UserID = @Actor AND IsActive = 1;

    IF @Mode = 'SUPPLIER' AND @Active = 1 AND EXISTS (
        SELECT 1 FROM dbo.fn_UserHasPermission(@Actor, N'COMMERCE_ORDERS_VIEW_ALL')
    )
        SET @CanViewAll = 1;

    SELECT TOP (100)
        CONVERT(varchar(20), o.OrderID) OrderID, o.BrandName, o.SupplierName, o.ResponsibleName,
        CONVERT(varchar(38), o.PayableRial) PayableRial, s.CreatedAt, s.Payment, s.Notes, o.PricingSnapshot,
        COALESCE(NULLIF(c.TradeName, N''), c.OfficialName) CustomerName
    FROM dbo.CommerceOrders o
    JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID = o.SubmissionID
    JOIN dbo.CrmParties c ON c.PartyID = s.CustomerPartyID
    WHERE @Active = 1 AND (@Channel IS NULL OR s.Channel=@Channel) AND (
        (@Mode = 'CUSTOMER' AND (
            (s.Channel<>'PURCHASE' AND @OwnParty=s.CustomerPartyID)
            OR (s.Channel='SHOP' AND s.ActorUserID=@Actor)
            OR (s.Channel='MARKETER' AND s.ActorUserID=@Actor AND EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
                WHERE scope.SellerPartyID=s.OperationalSellerPartyID AND scope.BrandID=o.BrandID))
            OR (s.Channel='PURCHASE' AND s.ActorUserID=@Actor AND EXISTS(SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
                WHERE scope.BuyerPartyID=s.CustomerPartyID AND scope.BrandID=o.BrandID AND scope.SupplierPartyID=o.SupplierPartyID))
        ))
        OR (@Mode = 'SUPPLIER' AND (@CanViewAll = 1 OR EXISTS(SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor) scope
           WHERE scope.SellerPartyID=COALESCE(s.OperationalSellerPartyID,o.SupplierPartyID) AND scope.BrandID=o.BrandID)))
    )
    ORDER BY o.OrderID DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetVisitorOperatorScope @Actor int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT s.BrandID,s.BrandName,s.SellerPartyID,COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) AS SellerName
    FROM dbo.fn_CrmCommercialSalesBrands(@Actor) s JOIN dbo.CrmParties p ON p.PartyID=s.SellerPartyID
    ORDER BY s.BrandName,s.BrandID;
    SELECT scope.BrandID,scope.BrandName,scope.BuyerPartyID,
        COALESCE(NULLIF(p.TradeName,N''),p.OfficialName) BuyerName
    FROM dbo.fn_VisitorPurchaseBrands(@Actor) scope
    JOIN dbo.CrmParties p ON p.PartyID=scope.BuyerPartyID
    ORDER BY scope.BrandName,scope.BrandID;
    SELECT DISTINCT r.Code,r.DisplayName
    FROM dbo.Users u
    JOIN dbo.CrmCommercialOperatorAccess a ON a.PersonID=u.CrmPersonID AND a.IsActive=1
    JOIN dbo.CrmPartyPersonRelations rel ON rel.RelationID=a.RelationID AND rel.PersonID=u.CrmPersonID AND rel.IsActive=1
    JOIN dbo.CrmPartyPersonRelationRoles rr ON rr.RelationID=rel.RelationID
    JOIN dbo.CrmContactRoles r ON r.ContactRoleID=rr.RoleID AND r.IsActive=1
    WHERE u.UserID=@Actor AND u.IsActive=1 AND u.IsLocked=0 AND u.CrmPartyID IS NULL
      AND ((r.Code IN (N'101',N'MARKETER',N'SALES_OPERATOR')
            AND EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Actor)))
        OR (r.Code=N'PURCHASE_OPERATOR' AND EXISTS (SELECT 1 FROM dbo.fn_VisitorPurchaseBrands(@Actor))))
    ORDER BY r.DisplayName,r.Code;
END;
GO
