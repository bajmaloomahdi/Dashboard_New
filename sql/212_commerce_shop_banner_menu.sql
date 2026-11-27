-- Register the banner manager under the existing Commerce parent.
DECLARE @Products int, @Users int, @Parent int, @Banners int;
SELECT @Products=MenuID, @Parent=ParentID
FROM dbo.Menu WHERE Url=N'/commerce/products' AND IsActive=1 AND IsVisible=1;
SELECT @Users=MenuID FROM dbo.Menu WHERE Url=N'/users' AND IsActive=1 AND IsVisible=1;
IF @Products IS NULL OR @Users IS NULL OR @Parent IS NULL
    THROW 51295, 'Active Commerce and user-management menus are required.', 1;

IF NOT EXISTS (SELECT 1 FROM dbo.Menu WITH (UPDLOCK, HOLDLOCK) WHERE Url=N'/commerce/shop-banners')
BEGIN
    DECLARE @Created TABLE (Success int, Message nvarchar(500), MenuID numeric(38,0), MenuCode int);
    INSERT @Created EXEC dbo.sp_InsertMenu @ParentID=@Parent, @MenuTitle=N'مدیریت بنرهای فروشگاه',
        @MenuKind=N'PAGE', @Url=N'/commerce/shop-banners', @Icon=N'PictureOutlined';
    IF NOT EXISTS (SELECT 1 FROM @Created WHERE Success=1)
        THROW 51295, 'Could not register the banner manager menu.', 1;
END;

SELECT @Banners=MenuID FROM dbo.Menu
WHERE ParentID=@Parent AND Url=N'/commerce/shop-banners' AND IsActive=1 AND IsVisible=1;
IF @Banners IS NULL
    THROW 51295, 'The banner manager menu is unavailable.', 1;

INSERT dbo.RoleMenus(RoleID,MenuID,CanView,IsActive)
SELECT r.RoleID,@Banners,1,1
FROM dbo.Roles r
WHERE r.IsActive=1
  AND EXISTS (SELECT 1 FROM dbo.RoleMenus rm WHERE rm.RoleID=r.RoleID AND rm.MenuID=@Products AND rm.IsActive=1 AND rm.CanView=1)
  AND EXISTS (SELECT 1 FROM dbo.RoleMenus rm WHERE rm.RoleID=r.RoleID AND rm.MenuID=@Users AND rm.IsActive=1 AND rm.CanView=1)
  AND EXISTS (SELECT 1 FROM dbo.RoleMenus rm WHERE rm.RoleID=r.RoleID AND rm.MenuID=@Parent AND rm.IsActive=1 AND rm.CanView=1)
  AND NOT EXISTS (SELECT 1 FROM dbo.RoleMenus rm WITH (UPDLOCK, HOLDLOCK) WHERE rm.RoleID=r.RoleID AND rm.MenuID=@Banners);
GO
