-- Requires patches 177 and 194.
DECLARE @Products int,@Parent int,@Shop int;
SELECT @Products=MenuID,@Parent=ParentID FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1;
IF @Products IS NULL OR @Parent IS NULL THROW 51294,'Active commerce product menu is required.',1;
IF NOT EXISTS(SELECT 1 FROM dbo.Menu WHERE Url=N'/shop')
 EXEC dbo.sp_InsertMenu @ParentID=@Parent,@MenuTitle=N'فروشگاه',@MenuKind=N'PAGE',@Url=N'/shop',@Icon=N'ShopOutlined',@SortOrder=7;
SELECT @Shop=MenuID FROM dbo.Menu WHERE ParentID=@Parent AND Url=N'/shop' AND IsActive=1;
IF @Shop IS NULL THROW 51294,'Shop menu is unavailable.',1;

INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT DISTINCT rm.RoleID,@Shop,1,1
FROM dbo.RoleMenus rm JOIN dbo.Roles r ON r.RoleID=rm.RoleID AND r.IsActive=1
WHERE rm.MenuID=@Products AND rm.CanView=1 AND rm.IsActive=1
AND NOT EXISTS(SELECT 1 FROM dbo.RoleMenus x WHERE x.RoleID=rm.RoleID AND x.MenuID=@Shop);
GO
