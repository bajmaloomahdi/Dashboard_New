import { useState, useEffect, useMemo } from 'react';
import {
    Card,
    Button,
    Input,
    Space,
    Tag,
    Typography,
    Row,
    Col,
    Switch,
    Tabs,
    Alert,
} from 'antd';
import {
    SearchOutlined,
    SaveOutlined,
    SafetyOutlined,
    AppstoreOutlined,
    BarChartOutlined,
    FolderOutlined,
    FileTextOutlined,
    CheckCircleOutlined,
    StopOutlined,
    CheckSquareOutlined,
    BorderOutlined,
    KeyOutlined,
} from '@ant-design/icons';
import { router, usePage } from '@inertiajs/react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import DataGrid from '../../Components/DataGrid';
import { THEME, STYLES, columnHelpers } from '../../theme';
import type { ColumnsType } from 'antd/es/table';

const { Title, Text } = Typography;

interface Role {
    RoleID: number;
    RoleCode: string;
    RoleName: string;
    Description: string | null;
}

interface Menu {
    MenuID: number;
    ParentID: number | null;
    MenuCode: string;
    MenuTitle: string;
    MenuKind: string;
    Url: string | null;
    Icon: string | null;
    Level: number;
    SortOrder: number;
    HasAccess: boolean | number;
    ParentTitle: string | null;
}

interface Report {
    ReportID: number;
    ReportCode: string;
    ReportTitle: string;
    ProcedureName: string;
    MenuID: number;
    MenuTitle: string;
    Description: string | null;
    HasAccess: boolean | number;
}

interface Permission {
    PermissionID: number;
    PermissionCode: string;
    PermissionName: string;
    PermissionGroup: string;
    Description: string | null;
    SortOrder: number;
    HasAccess: boolean | number;
}

export default function RolePermissions() {
    const { role, roleMenus: menus, roleReports: reports, rolePermissions: permissions = [], flash, filters } = usePage().props as any;

    const [activeTab, setActiveTab] = useState('menus');
    const [searchText, setSearchText] = useState<string>(filters?.search ?? '');

    const [selectedMenuIds, setSelectedMenuIds] = useState<Set<number>>(new Set());
    const [selectedReportIds, setSelectedReportIds] = useState<Set<number>>(new Set());
    const [selectedPermissionIds, setSelectedPermissionIds] = useState<Set<number>>(new Set());

    const [initialMenuIds, setInitialMenuIds] = useState<Set<number>>(new Set());
    const [initialReportIds, setInitialReportIds] = useState<Set<number>>(new Set());
    const [initialPermissionIds, setInitialPermissionIds] = useState<Set<number>>(new Set());

    const [saving, setSaving] = useState(false);

    const [notification, setNotification] = useState<{
        open: boolean;
        type: NotificationType;
        message: string;
    }>({ open: false, type: 'success', message: '' });

    useEffect(() => {
        const menuIds = new Set<number>(
            menus.filter((m: Menu) => columnHelpers.toBool(m.HasAccess)).map((m: Menu) => m.MenuID)
        );
        const reportIds = new Set<number>(
            reports.filter((r: Report) => columnHelpers.toBool(r.HasAccess)).map((r: Report) => r.ReportID)
        );
        const permissionIds = new Set<number>(
            permissions.filter((p: Permission) => columnHelpers.toBool(p.HasAccess)).map((p: Permission) => p.PermissionID)
        );

        setSelectedMenuIds(menuIds);
        setSelectedReportIds(reportIds);
        setSelectedPermissionIds(permissionIds);
        setInitialMenuIds(menuIds);
        setInitialReportIds(reportIds);
        setInitialPermissionIds(permissionIds);
    }, [menus, reports, permissions]);

    useEffect(() => {
        if (flash?.success) showNotification('success', flash.success);
        if (flash?.error) showNotification('error', flash.error);
    }, [flash]);

    const showNotification = (type: NotificationType, message: string) => {
        setNotification({ open: true, type, message });
    };

    const closeNotification = () => setNotification((prev) => ({ ...prev, open: false }));

    /**
     * مرتب‌سازی درختی منوها
     */
    const sortedMenus = useMemo(() => {
        const result: Menu[] = [];

        const byParent = new Map<number, Menu[]>();
        const ids = new Set<number>(menus.map((menu: Menu) => Number(menu.MenuID)));
        const visited = new Set<number>();
        for (const menu of (menus as Menu[]).slice().sort((a, b) => a.SortOrder - b.SortOrder)) {
            const parent = Number(menu.ParentID);
            const parentId = ids.has(parent) ? parent : 0;
            const siblings = byParent.get(parentId) ?? [];
            siblings.push(menu);
            byParent.set(parentId, siblings);
        }
        function visit(menu: Menu) {
            const id = Number(menu.MenuID);
            if (visited.has(id)) return;
            visited.add(id);
            result.push(menu);
            for (const child of byParent.get(id) ?? []) visit(child);
        }
        for (const root of byParent.get(0) ?? []) visit(root);
        for (const menu of menus as Menu[]) visit(menu);

        return result;
    }, [menus]);

    const filteredMenus = useMemo(() => {
        if (!searchText) return sortedMenus;
        const search = searchText.toLowerCase();
        return sortedMenus.filter((m: Menu) =>
            m.MenuTitle?.toLowerCase().includes(search) ||
            m.ParentTitle?.toLowerCase().includes(search)
        );
    }, [sortedMenus, searchText]);

    const filteredReports = useMemo(() => {
        if (!searchText) return reports;
        const search = searchText.toLowerCase();
        return reports.filter((r: Report) =>
            r.ReportTitle?.toLowerCase().includes(search) ||
            r.MenuTitle?.toLowerCase().includes(search)
        );
    }, [reports, searchText]);

    const filteredPermissions = useMemo(() => {
        if (!searchText) return permissions;
        const search = searchText.toLowerCase();
        return permissions.filter((p: Permission) =>
            p.PermissionName?.toLowerCase().includes(search) ||
            p.PermissionCode?.toLowerCase().includes(search) ||
            p.PermissionGroup?.toLowerCase().includes(search)
        );
    }, [permissions, searchText]);

    const setsDiffer = (a: Set<number>, b: Set<number>) => {
        if (a.size !== b.size) return true;
        for (const id of a) if (!b.has(id)) return true;
        return false;
    };

    const hasChanges = useMemo(() => {
        if (activeTab === 'menus') return setsDiffer(selectedMenuIds, initialMenuIds);
        if (activeTab === 'reports') return setsDiffer(selectedReportIds, initialReportIds);
        return setsDiffer(selectedPermissionIds, initialPermissionIds);
    }, [activeTab, selectedMenuIds, selectedReportIds, selectedPermissionIds, initialMenuIds, initialReportIds, initialPermissionIds]);

    const handleToggleMenu = (menuId: number, checked: boolean) => {
        const newSet = new Set(selectedMenuIds);
        if (checked) newSet.add(menuId);
        else newSet.delete(menuId);
        setSelectedMenuIds(newSet);
    };

    const handleToggleReport = (reportId: number, checked: boolean) => {
        const newSet = new Set(selectedReportIds);
        if (checked) newSet.add(reportId);
        else newSet.delete(reportId);
        setSelectedReportIds(newSet);
    };

    const handleTogglePermission = (permissionId: number, checked: boolean) => {
        const newSet = new Set(selectedPermissionIds);
        if (checked) newSet.add(permissionId);
        else newSet.delete(permissionId);
        setSelectedPermissionIds(newSet);
    };

    const handleSelectAllPermissions = (selectAll: boolean) => {
        const newSet = new Set(selectedPermissionIds);
        filteredPermissions.forEach((p: Permission) => {
            if (selectAll) newSet.add(p.PermissionID);
            else newSet.delete(p.PermissionID);
        });
        setSelectedPermissionIds(newSet);
    };

    // انتخاب/عدم انتخاب همه منوها (بر اساس نتایج فیلتر شده)
    const handleSelectAllMenus = (selectAll: boolean) => {
        const newSet = new Set(selectedMenuIds);
        filteredMenus.forEach((m: Menu) => {
            if (selectAll) newSet.add(m.MenuID);
            else newSet.delete(m.MenuID);
        });
        setSelectedMenuIds(newSet);
    };

    // انتخاب/عدم انتخاب همه گزارشات
    const handleSelectAllReports = (selectAll: boolean) => {
        const newSet = new Set(selectedReportIds);
        filteredReports.forEach((r: Report) => {
            if (selectAll) newSet.add(r.ReportID);
            else newSet.delete(r.ReportID);
        });
        setSelectedReportIds(newSet);
    };

    const handleSave = () => {
        setSaving(true);
        const only = ['flash', 'roleMenus', 'roleReports', 'rolePermissions', 'menus'];
        const opts = { preserveScroll: true, preserveState: true, only, onFinish: () => setSaving(false) };

        if (activeTab === 'menus') {
            router.post(`/roles/${role.RoleID}/menus`, { menu_ids: Array.from(selectedMenuIds) }, opts);
        } else if (activeTab === 'reports') {
            router.post(`/roles/${role.RoleID}/reports`, { report_ids: Array.from(selectedReportIds) }, opts);
        } else {
            router.post(`/roles/${role.RoleID}/permissions`, { permission_ids: Array.from(selectedPermissionIds) }, opts);
        }
    };

    // بررسی وضعیت انتخاب فعلی (برای دکمه‌های انتخاب همه)
    const allMenusSelected = filteredMenus.length > 0 &&
        filteredMenus.every((m: Menu) => selectedMenuIds.has(m.MenuID));
    const someMenusSelected = filteredMenus.some((m: Menu) => selectedMenuIds.has(m.MenuID));

    const allReportsSelected = filteredReports.length > 0 &&
        filteredReports.every((r: Report) => selectedReportIds.has(r.ReportID));
    const someReportsSelected = filteredReports.some((r: Report) => selectedReportIds.has(r.ReportID));

    const allPermissionsSelected = filteredPermissions.length > 0 &&
        filteredPermissions.every((p: Permission) => selectedPermissionIds.has(p.PermissionID));
    const somePermissionsSelected = filteredPermissions.some((p: Permission) => selectedPermissionIds.has(p.PermissionID));

    // ستون‌های جدول منوها
    const menuColumns: ColumnsType<Menu> = [
        {
            title: 'دسترسی',
            key: 'access',
            width: 100,
            align: 'center',
            render: (_, record: Menu) => (
                <Switch
                    checked={selectedMenuIds.has(record.MenuID)}
                    onChange={(checked) => handleToggleMenu(record.MenuID, checked)}
                    checkedChildren={<CheckCircleOutlined />}
                    unCheckedChildren={<StopOutlined />}
                />
            ),
        },
        {
            title: 'نام منو',
            key: 'title',
            align: 'center',
            render: (_, record: Menu) => {
                const isFolder = record.MenuKind === 'FOLDER';
                const paddingRight = record.Level > 1 ? (record.Level - 1) * 24 : 0;

                return (
                    <div style={{
                        display: 'inline-flex',
                        alignItems: 'center',
                        gap: 8,
                        minWidth: 250,
                        justifyContent: 'flex-start',
                        paddingRight: paddingRight,
                    }}>
                        {isFolder ? (
                            <FolderOutlined style={{ color: '#faad14', fontSize: 16 }} />
                        ) : (
                            <FileTextOutlined style={{ color: THEME.info, fontSize: 16 }} />
                        )}
                        <Text strong={isFolder}>{record.MenuTitle}</Text>
                        {isFolder && (
                            <Tag color="orange" style={{ fontSize: 10, borderRadius: 6 }}>
                                پوشه
                            </Tag>
                        )}
                    </div>
                );
            },
        },
    ];

    // ستون‌های جدول گزارشات
    const reportColumns: ColumnsType<Report> = [
        {
            title: 'دسترسی',
            key: 'access',
            width: 100,
            align: 'center',
            render: (_, record: Report) => (
                <Switch
                    checked={selectedReportIds.has(record.ReportID)}
                    onChange={(checked) => handleToggleReport(record.ReportID, checked)}
                    checkedChildren={<CheckCircleOutlined />}
                    unCheckedChildren={<StopOutlined />}
                />
            ),
        },
        {
            title: 'نام گزارش',
            key: 'title',
            align: 'center',
            render: (_, record: Report) => (
                <div style={{
                    display: 'inline-flex',
                    alignItems: 'center',
                    gap: 8,
                    minWidth: 250,
                    justifyContent: 'flex-start',
                }}>
                    <BarChartOutlined style={{ color: '#722ed1', fontSize: 16 }} />
                    <div style={{ display: 'flex', flexDirection: 'column', textAlign: 'right' }}>
                        <Text strong>{record.ReportTitle}</Text>
                        {record.Description && (
                            <Text type="secondary" style={{ fontSize: 11 }}>
                                {record.Description}
                            </Text>
                        )}
                    </div>
                </div>
            ),
        },
        {
            title: 'منوی مربوطه',
            dataIndex: 'MenuTitle',
            key: 'MenuTitle',
            width: 200,
            align: 'center',
            render: (menu: string | null) => menu ? (
                <Tag color="cyan" style={{ borderRadius: 6 }}>{menu}</Tag>
            ) : (
                <Text type="secondary">-</Text>
            ),
        },
    ];

    // ستون‌های جدول دسترسی‌های عملیاتی
    const permissionColumns: ColumnsType<Permission> = [
        {
            title: 'دسترسی',
            key: 'access',
            width: 100,
            align: 'center',
            render: (_, record: Permission) => (
                <Switch
                    checked={selectedPermissionIds.has(record.PermissionID)}
                    onChange={(checked) => handleTogglePermission(record.PermissionID, checked)}
                    checkedChildren={<CheckCircleOutlined />}
                    unCheckedChildren={<StopOutlined />}
                />
            ),
        },
        {
            title: 'نام دسترسی',
            key: 'title',
            align: 'center',
            render: (_, record: Permission) => (
                <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8, minWidth: 260, justifyContent: 'flex-start' }}>
                    <KeyOutlined style={{ color: '#722ed1', fontSize: 16 }} />
                    <div style={{ display: 'flex', flexDirection: 'column', textAlign: 'right' }}>
                        <Text strong>{record.PermissionName}</Text>
                        {record.Description && (
                            <Text type="secondary" style={{ fontSize: 11 }}>{record.Description}</Text>
                        )}
                    </div>
                </div>
            ),
        },
        {
            title: 'گروه',
            dataIndex: 'PermissionGroup',
            key: 'PermissionGroup',
            width: 140,
            align: 'center',
            render: (g: string) => <Tag color="purple" style={{ borderRadius: 6 }}>{g}</Tag>,
        },
        {
            title: 'کد',
            dataIndex: 'PermissionCode',
            key: 'PermissionCode',
            width: 200,
            align: 'center',
            render: (c: string) => <Text code style={{ fontSize: 11 }}>{c}</Text>,
        },
    ];

    return (
        <MainLayout>
            <PageHeader
                icon={<SafetyOutlined />}
                title="مدیریت دسترسی‌های نقش"
                subtitle={`نقش: ${role.RoleName} (کد: ${role.RoleCode})`}
                backHref="/roles"
                backLabel="بازگشت به لیست"
                stats={[
                    { icon: <AppstoreOutlined />, label: 'منوهای فعال', value: `${selectedMenuIds.size} از ${menus.length}` },
                    { icon: <BarChartOutlined />, label: 'گزارشات فعال', value: `${selectedReportIds.size} از ${reports.length}` },
                    { icon: <KeyOutlined />, label: 'دسترسی‌های عملیاتی', value: `${selectedPermissionIds.size} از ${permissions.length}` },
                ]}
                actions={
                    <Button
                        type="primary"
                        icon={<SaveOutlined />}
                        size="large"
                        loading={saving}
                        disabled={!hasChanges}
                        onClick={handleSave}
                        style={hasChanges ? STYLES.primaryButton : undefined}
                    >
                        ذخیره تغییرات
                    </Button>
                }
            />

            {/* هشدار تغییرات */}
            {hasChanges && (
                <Alert
                    message="تغییرات ذخیره نشده‌اند"
                    description="برای اعمال تغییرات، دکمه ذخیره را کلیک کنید."
                    type="warning"
                    showIcon
                    style={{ marginBottom: 16, borderRadius: 8 }}
                />
            )}

            {/* تب‌ها */}
            <Card style={STYLES.card}>
                <Tabs
                    activeKey={activeTab}
                    onChange={(key) => {
                        setActiveTab(key);
                        setSearchText('');
                    }}
                    items={[
                        {
                            key: 'menus',
                            label: (
                                <span>
                                    <AppstoreOutlined />
                                    منوها ({selectedMenuIds.size}/{menus.length})
                                </span>
                            ),
                            children: (
                                <>
                                    {/* نوار ابزار: سرچ + دکمه‌های انتخاب همه */}
                                    <Row gutter={[16, 16]} align="middle" style={{ marginBottom: 16 }}>
                                        <Col xs={24} md={14}>
                                            <Input
                                                placeholder="جستجوی زنده در منوها..."
                                                prefix={<SearchOutlined />}
                                                value={searchText}
                                                onChange={(e) => setSearchText(e.target.value)}
                                                allowClear
                                                size="large"
                                            />
                                        </Col>
                                        <Col xs={24} md={10}>
                                            <Space>
                                                <Button
                                                    icon={<CheckSquareOutlined />}
                                                    onClick={() => handleSelectAllMenus(true)}
                                                    disabled={allMenusSelected}
                                                    style={{
                                                        background: THEME.success,
                                                        borderColor: THEME.success,
                                                        color: '#fff',
                                                    }}
                                                    size="large"
                                                >
                                                    انتخاب همه
                                                </Button>
                                                <Button
                                                    icon={<BorderOutlined />}
                                                    onClick={() => handleSelectAllMenus(false)}
                                                    disabled={!someMenusSelected}
                                                    danger
                                                    size="large"
                                                >
                                                    برداشتن همه
                                                </Button>
                                            </Space>
                                        </Col>
                                    </Row>

                                    <DataGrid
                                        columns={[]}
                                        dataSource={filteredMenus}
                                        gridKey="admin.roles.menus"
                                        customColumns={menuColumns}
                                        rowKey="MenuID"
                                        showRowNumber={false}
                                        showColumnSearch={false}
                                        pageSize={15}
                                    />
                                </>
                            ),
                        },
                        {
                            key: 'reports',
                            label: (
                                <span>
                                    <BarChartOutlined />
                                    گزارشات ({selectedReportIds.size}/{reports.length})
                                </span>
                            ),
                            children: (
                                <>
                                    {/* نوار ابزار: سرچ + دکمه‌های انتخاب همه */}
                                    <Row gutter={[16, 16]} align="middle" style={{ marginBottom: 16 }}>
                                        <Col xs={24} md={14}>
                                            <Input
                                                placeholder="جستجوی زنده در گزارشات..."
                                                prefix={<SearchOutlined />}
                                                value={searchText}
                                                onChange={(e) => setSearchText(e.target.value)}
                                                allowClear
                                                size="large"
                                            />
                                        </Col>
                                        <Col xs={24} md={10}>
                                            <Space>
                                                <Button
                                                    icon={<CheckSquareOutlined />}
                                                    onClick={() => handleSelectAllReports(true)}
                                                    disabled={allReportsSelected}
                                                    style={{
                                                        background: THEME.success,
                                                        borderColor: THEME.success,
                                                        color: '#fff',
                                                    }}
                                                    size="large"
                                                >
                                                    انتخاب همه
                                                </Button>
                                                <Button
                                                    icon={<BorderOutlined />}
                                                    onClick={() => handleSelectAllReports(false)}
                                                    disabled={!someReportsSelected}
                                                    danger
                                                    size="large"
                                                >
                                                    برداشتن همه
                                                </Button>
                                            </Space>
                                        </Col>
                                    </Row>

                                    <DataGrid
                                        columns={[]}
                                        dataSource={filteredReports}
                                        gridKey="admin.roles.reports"
                                        customColumns={reportColumns}
                                        rowKey="ReportID"
                                        showRowNumber={false}
                                        showColumnSearch={false}
                                        pageSize={15}
                                    />
                                </>
                            ),
                        },
                        {
                            key: 'permissions',
                            label: (
                                <span>
                                    <KeyOutlined />
                                    دسترسی‌های عملیاتی ({selectedPermissionIds.size}/{permissions.length})
                                </span>
                            ),
                            children: (
                                <>
                                    <Row gutter={[16, 16]} align="middle" style={{ marginBottom: 16 }}>
                                        <Col xs={24} md={14}>
                                            <Input
                                                placeholder="جستجوی زنده در دسترسی‌ها..."
                                                prefix={<SearchOutlined />}
                                                value={searchText}
                                                onChange={(e) => setSearchText(e.target.value)}
                                                allowClear
                                                size="large"
                                            />
                                        </Col>
                                        <Col xs={24} md={10}>
                                            <Space>
                                                <Button
                                                    icon={<CheckSquareOutlined />}
                                                    onClick={() => handleSelectAllPermissions(true)}
                                                    disabled={allPermissionsSelected}
                                                    style={{ background: THEME.success, borderColor: THEME.success, color: '#fff' }}
                                                    size="large"
                                                >
                                                    انتخاب همه
                                                </Button>
                                                <Button
                                                    icon={<BorderOutlined />}
                                                    onClick={() => handleSelectAllPermissions(false)}
                                                    disabled={!somePermissionsSelected}
                                                    danger
                                                    size="large"
                                                >
                                                    برداشتن همه
                                                </Button>
                                            </Space>
                                        </Col>
                                    </Row>

                                    <DataGrid
                                        columns={[]}
                                        dataSource={filteredPermissions}
                                        gridKey="admin.roles.permissions"
                                        customColumns={permissionColumns}
                                        rowKey="PermissionID"
                                        showRowNumber={false}
                                        showColumnSearch={false}
                                        pageSize={15}
                                    />
                                </>
                            ),
                        },
                    ]}
                />
            </Card>

            <NotificationModal
                open={notification.open}
                type={notification.type}
                message={notification.message}
                onClose={closeNotification}
            />

            {/* استایل‌های سفارشی برای هدر جدول در تب‌ها */}
            <style>{`
                .ant-tabs .unified-table .ant-table-thead > tr > th {
                    background: #EEEBFB !important;
                    color: #1F2937 !important;
                    font-weight: 600 !important;
                    border-bottom: 2px solid #C7BFEF !important;
                }
                .ant-tabs .unified-table .ant-table-thead > tr > th:not(:last-child) {
                    border-left: 1px solid #C7BFEF !important;
                }
            `}</style>
        </MainLayout>
    );
}
