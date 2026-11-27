-- Requires the current gift/discount rule scopes (197) and catalog pricing (213).
CREATE OR ALTER PROCEDURE dbo.sp_GetCommerceShopProductOffers @ProductID int
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Today date=CONVERT(date,SYSDATETIME()), @Brand int, @Category int;
 SELECT @Brand=b.BrandID,@Category=p.ProductCategoryID
 FROM dbo.CommerceProducts p
 LEFT JOIN dbo.CrmPartyBrands b ON b.PartyBrandID=p.PartyBrandID AND b.IsActive=1
 WHERE p.ProductID=@ProductID AND p.IsActive=1;

 SELECT p.ProductID,CONVERT(varchar(19),price.Amount) BaseSaleAmount
 FROM dbo.CommerceProducts p
 OUTER APPLY (
  SELECT TOP(1) i.Amount
  FROM dbo.CommercePricingDocumentItems i
  JOIN dbo.CommercePricingDocuments d ON d.DocumentID=i.DocumentID
  WHERE i.ProductID=p.ProductID AND i.PriceType='SALE_BASE' AND d.Status='APPROVED'
   AND d.EffectiveFrom<=@Today AND (d.EffectiveTo IS NULL OR d.EffectiveTo>=@Today)
  ORDER BY d.DocumentID DESC
 ) price
 WHERE p.ProductID=@ProductID AND p.IsActive=1;
 IF @@ROWCOUNT=0 RETURN;

 DECLARE @Ancestors TABLE (ID int PRIMARY KEY);
 ;WITH Categories AS (
  SELECT ProductCategoryID,ParentCategoryID FROM dbo.CrmProductCategories WHERE ProductCategoryID=@Category AND IsActive=1
  UNION ALL
  SELECT c.ProductCategoryID,c.ParentCategoryID FROM dbo.CrmProductCategories c
  JOIN Categories child ON child.ParentCategoryID=c.ProductCategoryID WHERE c.IsActive=1
 )
 INSERT @Ancestors SELECT DISTINCT ProductCategoryID FROM Categories OPTION(MAXRECURSION 32767);

 SELECT r.RuleID,r.Scope,r.PaymentMethod,v.Method,pu.Name PurchaseUnit,gu.Name GiftUnit,g.Name GiftProduct,
  CAST(CASE WHEN EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerTypes WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCustomerActivities WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END AS bit) RestrictedCustomer,
  (SELECT t.MinQuantity,t.GiftQuantity FROM dbo.CommerceGiftModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.MinQuantity FOR JSON PATH) Tiers
 FROM dbo.CommerceGiftRules r
 JOIN dbo.CommerceGiftDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceGiftModelVersions v ON v.ModelVersionID=r.ModelVersionID
 JOIN dbo.PackagingTypes pu ON pu.PackagingTypeID=r.PurchaseUnitID AND pu.IsActive=1
 JOIN dbo.PackagingTypes gu ON gu.PackagingTypeID=r.GiftUnitID AND gu.IsActive=1
 JOIN dbo.CommerceProducts g ON g.ProductID=COALESCE(r.GiftProductID,@ProductID) AND g.IsActive=1
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
  AND (r.BrandID IS NULL OR r.BrandID=@Brand)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories c JOIN @Ancestors a ON a.ID=c.ProductCategoryID WHERE c.RuleID=r.RuleID))
  AND (r.Scope='GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleProducts WHERE RuleID=r.RuleID AND ProductID=@ProductID))
  AND (r.Scope<>'GROUP' OR EXISTS(SELECT 1 FROM dbo.CommerceGiftRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM @Ancestors WHERE ID=r.ProductCategoryID))
 ORDER BY r.Priority,r.RuleID;

 SELECT r.RuleID,r.AppliesTo,r.PaymentMethod,v.Method,v.Kind,v.Basis,
  CONVERT(varchar(19),r.MinQuantity) MinQuantity,CONVERT(varchar(19),r.MinAmount) MinAmount,
  CAST(CASE WHEN EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerTypes WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCustomerActivities WHERE RuleID=r.RuleID) THEN 1 ELSE 0 END AS bit) RestrictedCustomer,
  (SELECT CONVERT(varchar(19),t.Threshold) Threshold,CONVERT(varchar(24),t.DiscountValue) DiscountValue
   FROM dbo.CommerceDiscountModelTiers t WHERE t.ModelVersionID=v.ModelVersionID ORDER BY t.Threshold FOR JSON PATH) Tiers
 FROM dbo.CommerceDiscountRules r
 JOIN dbo.CommerceDiscountDocuments d ON d.DocumentID=r.DocumentID
 JOIN dbo.CommerceDiscountModelVersions v ON v.ModelVersionID=r.ModelVersionID
 WHERE r.IsActive=1 AND d.Status='APPROVED' AND d.StartsOn<=@Today AND (d.EndsOn IS NULL OR d.EndsOn>=@Today)
  AND (r.BrandID IS NULL OR r.BrandID=@Brand)
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleBrands WHERE RuleID=r.RuleID AND BrandID=@Brand))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleCategories c JOIN @Ancestors a ON a.ID=c.ProductCategoryID WHERE c.RuleID=r.RuleID))
  AND (NOT EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID)
    OR EXISTS(SELECT 1 FROM dbo.CommerceDiscountRuleProducts WHERE RuleID=r.RuleID AND ProductID=@ProductID))
 ORDER BY r.Priority,r.RuleID;
END;
GO
