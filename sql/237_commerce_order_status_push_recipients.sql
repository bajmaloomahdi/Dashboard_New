-- Requires patch 236 for dbo.fn_VisitorCustomerScope.
CREATE OR ALTER PROCEDURE dbo.sp_ChangeCommerceReceivedOrderStatus
    @Actor int,@OrderID bigint,@StatusVersion int,@RequestID uniqueidentifier,
    @NewStatus varchar(16),@Reason nvarchar(1000)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @@TRANCOUNT=0 THROW 51333,'An enclosing status and notification transaction is required.',1;
    SET @Reason=NULLIF(TRIM(@Reason),N'');
    IF @NewStatus IS NULL OR @NewStatus COLLATE Latin1_General_100_BIN2 NOT IN ('PENDING','APPROVED','REJECTED')
        OR @StatusVersion IS NULL OR @StatusVersion NOT BETWEEN 0 AND 2147483646 OR @RequestID IS NULL
        OR (@NewStatus<>'APPROVED' AND @Reason IS NULL)
        THROW 51332,'Invalid status or missing reason.',1;
    DECLARE @Permission nvarchar(60)=CASE @NewStatus WHEN 'APPROVED' THEN N'COMMERCE_ORDERS_APPROVE'
        WHEN 'REJECTED' THEN N'COMMERCE_ORDERS_REJECT' ELSE N'COMMERCE_ORDERS_RETURN' END;
    IF NOT EXISTS(SELECT 1 FROM dbo.fn_UserHasPermission(@Actor,@Permission))
        THROW 51330,'Order action access is not available.',1;

    DECLARE @Current varchar(16),@CurrentVersion int,@Customer int,@Submitter int,
        @Channel varchar(8),@Seller int,@Brand int,@Snapshot nvarchar(max),@SupplierName nvarchar(500);
    SELECT @Current=ISNULL(NULLIF(o.OrderStatus,'CONFIRMED'),'PENDING'),@CurrentVersion=o.StatusVersion,
        @Customer=s.CustomerPartyID,@Submitter=s.ActorUserID,@Channel=s.Channel,@Brand=o.BrandID,
        @Seller=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID),
        @Snapshot=o.PricingSnapshot,@SupplierName=o.SupplierName
    FROM dbo.CommerceOrders o WITH (UPDLOCK)
    JOIN dbo.CommerceCheckoutSubmissions s ON s.SubmissionID=o.SubmissionID
    WHERE o.OrderID=@OrderID AND s.Channel IN ('SHOP','MARKETER')
      AND EXISTS (SELECT 1 FROM dbo.fn_CommerceReceivedOrderScope(@Actor) v
         WHERE v.AllSellers=1 OR v.SellerID=COALESCE(o.OperationalSellerPartyID,s.OperationalSellerPartyID,o.SupplierPartyID));
    IF @Current IS NULL THROW 51330,'Order action access is not available.',1;

    IF EXISTS (SELECT 1 FROM dbo.CommerceOrderStatusHistory WHERE OrderID=@OrderID AND RequestID=@RequestID)
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.CommerceOrderStatusHistory WHERE OrderID=@OrderID AND RequestID=@RequestID
            AND ChangedBy=@Actor AND StatusVersion=@StatusVersion+1 AND NewStatus=@NewStatus
            AND ISNULL(Reason,N'') COLLATE Latin1_General_100_BIN2=ISNULL(@Reason,N'') COLLATE Latin1_General_100_BIN2)
            THROW 51331,'Request was already used with different data.',1;
        SELECT CONVERT(bit,1) Replayed;
        RETURN;
    END;
    IF @CurrentVersion<>@StatusVersion OR NOT (
        (@Current='PENDING' AND @NewStatus IN ('APPROVED','REJECTED'))
        OR (@Current IN ('APPROVED','REJECTED') AND @NewStatus='PENDING'))
        THROW 51331,'Order status changed or the transition is invalid.',1;

    UPDATE dbo.CommerceOrders SET OrderStatus=@NewStatus,StatusVersion=StatusVersion+1 WHERE OrderID=@OrderID;
    INSERT dbo.CommerceOrderStatusHistory(OrderID,StatusVersion,RequestID,PreviousStatus,NewStatus,ChangedBy,ChangedAt,Reason)
    VALUES(@OrderID,@CurrentVersion+1,@RequestID,@Current,@NewStatus,@Actor,SYSDATETIME(),@Reason);

    SELECT CONVERT(bit,0) Replayed,
        (SELECT MIN(MessageTypeID) FROM dbo.MessageTypes WHERE IsActive=1
            AND REPLACE(REPLACE(MessageTypeName,NCHAR(8204),N''),N' ',N'')=N'اطلاعرسانی') MessageTypeID,
        (SELECT MIN(msgPriorityID) FROM dbo.msgPriorities WHERE IsActive=1 AND Code=N'101') PriorityID,
        COALESCE(JSON_VALUE(@Snapshot,'$.group.OperationalSellerName'),NULLIF(seller.TradeName,N''),
            seller.OfficialName,@SupplierName) SellerName,
        (SELECT STRING_AGG(CONVERT(nvarchar(max),u.UserID),N',')
         FROM dbo.Users u WHERE u.IsActive=1 AND u.IsLocked=0 AND u.UserID<>@Actor AND (
            (u.UserType='PARTY' AND u.CrmPartyID=@Customer)
            OR EXISTS (SELECT 1 FROM dbo.fn_VisitorCustomerScope(u.UserID) scope
                        WHERE scope.Managed=1 AND scope.PartyID=@Customer)
            OR (@Channel='MARKETER' AND u.UserID=@Submitter AND u.CrmPersonID IS NOT NULL AND u.CrmPartyID IS NULL
                AND EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Submitter) scope
                    WHERE scope.SellerPartyID=@Seller AND scope.BrandID=@Brand)
                AND NOT EXISTS (SELECT 1 FROM OPENJSON(@Snapshot,'$.segments') v
                    WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_CrmCommercialSalesBrands(@Submitter) scope
                        WHERE scope.SellerPartyID=@Seller AND scope.BrandID=TRY_CONVERT(int,JSON_VALUE(v.value,'$.group.BrandID'))))
            ))) Recipients
    FROM dbo.CrmParties seller WHERE seller.PartyID=@Seller;
END;
GO
