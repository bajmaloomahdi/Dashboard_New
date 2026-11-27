-- Requires Patch 217. The view-all permission is assigned explicitly through role management.
IF NOT EXISTS (SELECT 1 FROM dbo.Permissions WHERE PermissionCode = N'COMMERCE_ORDERS_VIEW_ALL')
    INSERT dbo.Permissions (PermissionCode, PermissionName, PermissionGroup)
    VALUES (N'COMMERCE_ORDERS_VIEW_ALL', N'مشاهده همه سفارش‌ها', N'بازرگانی و فروش');
GO
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceConfirmedOrders @Actor int, @Mode varchar(8)
AS
BEGIN
    SET NOCOUNT ON;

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
    WHERE @Active = 1 AND (
        (@Mode = 'CUSTOMER' AND (@OwnParty = s.CustomerPartyID OR s.ActorUserID = @Actor))
        OR (@Mode = 'SUPPLIER' AND (s.ActorUserID = @Actor OR @CanViewAll = 1))
    )
    ORDER BY o.OrderID DESC;
END;
