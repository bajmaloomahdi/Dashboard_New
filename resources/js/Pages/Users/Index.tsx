import { Confirmation } from '../../Components/Confirmation';
import { useState, useEffect, useRef } from 'react';
import {
    Card,
    Button,
    Input,
    Space,
    Tag,
    Tooltip,
    Typography,
    Row,
    Col,
    Select,
    Avatar,
    Modal,
} from 'antd';
import {
    UserAddOutlined,
    EditOutlined,
    SearchOutlined,
    ReloadOutlined,
    CheckCircleOutlined,
    StopOutlined,
    UserOutlined,
    MailOutlined,
    PhoneOutlined,
    LockOutlined,
    LoadingOutlined,
    SafetyOutlined,
    TeamOutlined,
} from '@ant-design/icons';
import { router, usePage } from '@inertiajs/react';
import axios from 'axios';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import UserFormModal from './UserFormModal';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import DataGrid from '../../Components/DataGrid';
import { THEME, STYLES, columnHelpers } from '../../theme';
import type { ColumnsType } from 'antd/es/table';
import UserTypeTag from '../../Components/UserTypeTag';

const { Title, Text } = Typography;

interface User {
    UserID: number;
    UserCode: string;
    UserName: string;
    FirstName: string | null;
    LastName: string | null;
    FullName: string;
    Email: string | null;
    Mobile: string | null;
    LastLoginDate: string | null;
    IsLocked: boolean | number;
    IsActive: boolean | number;
    Description: string | null;
    RolesCount: number;
    UserType?: string | null;
    CrmPersonID?: number | string | null;
    CrmPartyID?: number | string | null;
    CrmLinkName?: string | null;
}

export default function UsersIndex() {
    const { users, filters, flash } = usePage().props as any;

    const [searchText, setSearchText] = useState(filters?.search || '');
    const [statusFilter, setStatusFilter] = useState<string | null>(filters?.is_active || null);
    const [searching, setSearching] = useState(false);
    const [modalOpen, setModalOpen] = useState(false);
    const [editingUser, setEditingUser] = useState<User | null>(null);
    const [resetCredential, setResetCredential] = useState<{ name: string; password: string } | null>(null);
    const resetPending = useRef(false);

    const [notification, setNotification] = useState<{
        open: boolean;
        type: NotificationType;
        message: string;
    }>({ open: false, type: 'success', message: '' });

    // کلید برای remount مودال — هر بار پیام جدید میاد زیاد می‌شود
    const [notificationKey, setNotificationKey] = useState(0);

    const searchTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
    const isFirstRender = useRef(true);

    // نمایش اعلان — با key جدید مودال همیشه remount می‌شود
    const showNotification = (type: NotificationType, message: string) => {
        setNotificationKey((k) => k + 1);
        setNotification({ open: true, type, message });
    };

    useEffect(() => {
        if (flash?.success) showNotification('success', flash.success);
        if (flash?.error) showNotification('error', flash.error);
    }, [flash]);

    useEffect(() => {
        if (isFirstRender.current) {
            isFirstRender.current = false;
            return;
        }
        setSearching(true);
        if (searchTimeoutRef.current) {
            clearTimeout(searchTimeoutRef.current);
        }
        searchTimeoutRef.current = setTimeout(() => {
            router.get('/users', {
                search: searchText || undefined,
                is_active: statusFilter !== null && statusFilter !== '' ? statusFilter : undefined,
            }, {
                preserveState: true,
                preserveScroll: true,
                replace: true,
                onFinish: () => setSearching(false),
            });
        }, 300);
        return () => {
            if (searchTimeoutRef.current) {
                clearTimeout(searchTimeoutRef.current);
            }
        };
    }, [searchText, statusFilter]);

    const closeNotification = () => {
        setNotification((prev) => ({ ...prev, open: false }));
    };

    const handleReset = () => {
        setSearchText('');
        setStatusFilter(null);
    };

    const handleToggleActive = (userId: number) => {
        router.post(`/users/${userId}/toggle`, {}, { preserveScroll: true });
    };

    const handleResetPassword = async (userId: number, userName: string) => {
        if (resetPending.current) return;
        resetPending.current = true;
        setResetCredential(null);
        try {
            const { data } = await axios.post<{ temporaryPassword: string }>(`/users/${userId}/reset-password`, {}, {
                headers: { Accept: 'application/json' },
            });
            setResetCredential({ name: userName, password: data.temporaryPassword });
        } catch {
            showNotification('error', 'بازنشانی رمز انجام نشد.');
        } finally {
            resetPending.current = false;
        }
    };

    const handleCreate = () => {
        setEditingUser(null);
        setModalOpen(true);
    };

    const handleEdit = (user: User) => {
        setEditingUser(user);
        setModalOpen(true);
    };

    const handleCloseModal = () => {
        setModalOpen(false);
        setEditingUser(null);
    };

    const customColumns: ColumnsType<User> = [
        {
            title: 'کد',
            dataIndex: 'UserCode',
            key: 'UserCode',
            width: 90,
            align: 'center',
            render: (code: string) => (
                <span style={STYLES.codeBadge}>{code}</span>
            ),
        },
        {
            title: 'کاربر',
            key: 'user',
            align: 'center',
            render: (_, record: User) => (
                <div style={{
                    display: 'inline-flex',
                    alignItems: 'center',
                    gap: 10,
                    minWidth: 200,
                    justifyContent: 'flex-start',
                }}>
                    <Avatar style={{ background: THEME.primaryGradient, flexShrink: 0 }}>
                        {record.FirstName?.charAt(0) || <UserOutlined />}
                    </Avatar>
                    <div style={{ display: 'flex', flexDirection: 'column', textAlign: 'right' }}>
                        <Text strong>{record.FullName || '-'}</Text>
                        <Text type="secondary" style={{ fontSize: 12 }}>
                            @{record.UserName}
                        </Text>
                    </div>
                </div>
            ),
        },
        {
            title: 'نوع',
            key: 'userType',
            align: 'center',
            render: (_, record: User) => <UserTypeTag type={record.UserType} linkName={record.CrmLinkName} />,
        },
        {
            title: 'اطلاعات تماس',
            key: 'contact',
            align: 'center',
            render: (_, record: User) => (
                <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 2 }}>
                    {record.Email && (
                        <Space size={4}>
                            <MailOutlined style={{ color: '#8c8c8c', fontSize: 12 }} />
                            <Text style={{ fontSize: 12 }}>{record.Email}</Text>
                        </Space>
                    )}
                    {record.Mobile && (
                        <Space size={4}>
                            <PhoneOutlined style={{ color: '#8c8c8c', fontSize: 12 }} />
                            <Text style={{ fontSize: 12 }}>{record.Mobile}</Text>
                        </Space>
                    )}
                    {!record.Email && !record.Mobile && <Text type="secondary">-</Text>}
                </div>
            ),
        },
        {
            title: 'نقش‌ها',
            dataIndex: 'RolesCount',
            key: 'RolesCount',
            width: 100,
            align: 'center',
            render: (count: number) => (
                <Tag color={count > 0 ? 'purple' : 'default'} style={{ borderRadius: 6 }}>
                    {count} نقش
                </Tag>
            ),
        },
        {
            title: 'آخرین ورود',
            dataIndex: 'LastLoginDate',
            key: 'LastLoginDate',
            width: 160,
            align: 'center',
            render: (date: string | null) => {
                if (!date) return <Text type="secondary">هرگز</Text>;
                return (
                    <div>
                        <Text style={{ fontSize: 12 }}>
                            {new Date(date).toLocaleDateString('fa-IR')}
                        </Text>
                        <br />
                        <Text type="secondary" style={{ fontSize: 11 }}>
                            {new Date(date).toLocaleTimeString('fa-IR')}
                        </Text>
                    </div>
                );
            },
        },
        {
            title: 'وضعیت',
            key: 'status',
            width: 130,
            align: 'center',
            render: (_, record: User) => {
                const isActive = columnHelpers.toBool(record.IsActive);
                const isLocked = columnHelpers.toBool(record.IsLocked);
                return (
                    <Space direction="vertical" size={2}>
                        <Tag
                            icon={isActive ? <CheckCircleOutlined /> : <StopOutlined />}
                            color={isActive ? 'success' : 'default'}
                            style={{ borderRadius: 6 }}
                        >
                            {isActive ? 'فعال' : 'غیرفعال'}
                        </Tag>
                        {isLocked && (
                            <Tag icon={<LockOutlined />} color="error" style={{ borderRadius: 6 }}>
                                قفل شده
                            </Tag>
                        )}
                    </Space>
                );
            },
        },
        {
            title: 'عملیات',
            key: 'actions',
            width: 300,
            align: 'center',
            render: (_, record: User) => {
                const isActive = columnHelpers.toBool(record.IsActive);
                return (
                    <Space>
                        <Tooltip title="مدیریت نقش‌ها">
                            <Button
                                type="text"
                                icon={<SafetyOutlined />}
                                style={{ color: THEME.primary }}
                                onClick={() => router.visit(`/users/${record.UserID}/roles`)}
                            />
                        </Tooltip>
                        <Tooltip title="مدیریت سمت‌ها">
                            <Button
                                type="text"
                                icon={<TeamOutlined />}
                                style={{ color: THEME.info }}
                                onClick={() => router.visit(`/users/${record.UserID}/positions`)}
                            />
                        </Tooltip>
                        <Tooltip title="بازنشانی پسورد">
                            <Confirmation
                                title="بازنشانی پسورد"
                                description="برای کاربر رمز موقت اختصاصی ایجاد می‌شود و نشست‌های قبلی او اعتبارشان را از دست می‌دهند."
                                onConfirm={() => handleResetPassword(record.UserID, record.FullName || record.UserName)}
                                okText="بله، بازنشانی کن"
                                cancelText="خیر"
                                okButtonProps={{ danger: true }}
                            >
                                <Button
                                    type="text"
                                    icon={<LockOutlined />}
                                    style={{ color: THEME.warning }}
                                />
                            </Confirmation>
                        </Tooltip>
                        <Tooltip title="ویرایش">
                            <Button
                                type="text"
                                icon={<EditOutlined />}
                                style={{ color: THEME.info }}
                                onClick={() => handleEdit(record)}
                            />
                        </Tooltip>
                        <Confirmation
                            title={isActive ? 'غیرفعال کردن کاربر' : 'فعال کردن کاربر'}
                            description="آیا مطمئن هستید؟"
                            onConfirm={() => handleToggleActive(record.UserID)}
                            okText="بله"
                            cancelText="خیر"
                            okButtonProps={{ danger: isActive }}
                        >
                            <Tooltip title={isActive ? 'غیرفعال کردن' : 'فعال کردن'}>
                                <Button
                                    type="text"
                                    icon={isActive ? <StopOutlined /> : <CheckCircleOutlined />}
                                    style={{ color: isActive ? THEME.error : THEME.success }}
                                />
                            </Tooltip>
                        </Confirmation>
                    </Space>
                );
            },
        },
    ];

    return (
        <MainLayout>
            <PageHeader
                icon={<UserOutlined />}
                title="مدیریت کاربران"
                subtitle="مشاهده، ایجاد و ویرایش کاربران سیستم"
                stats={[
                    { icon: <UserOutlined />, label: 'تعداد کل', value: `${(users || []).length} کاربر` },
                    {
                        icon: <CheckCircleOutlined />,
                        label: 'فعال',
                        value: `${(users || []).filter((u: User) => columnHelpers.toBool(u.IsActive)).length} کاربر`,
                    },
                    {
                        icon: <LockOutlined />,
                        label: 'قفل‌شده',
                        value: `${(users || []).filter((u: User) => columnHelpers.toBool(u.IsLocked)).length} کاربر`,
                    },
                ]}
                actions={
                    <Button
                        type="primary"
                        icon={<UserAddOutlined />}
                        size="large"
                        style={STYLES.primaryButton}
                        onClick={handleCreate}
                    >
                        کاربر جدید
                    </Button>
                }
            />

            <Card style={{ marginBottom: 16, ...STYLES.filterCard }}>
                <Row gutter={[16, 16]} align="middle">
                    <Col xs={24} sm={12} md={12}>
                        <Input
                            placeholder="جستجوی زنده در نام، ایمیل، موبایل، کد..."
                            prefix={
                                searching
                                    ? <LoadingOutlined style={{ color: THEME.primary }} />
                                    : <SearchOutlined />
                            }
                            value={searchText}
                            onChange={(e) => setSearchText(e.target.value)}
                            allowClear
                            size="large"
                        />
                    </Col>
                    <Col xs={24} sm={12} md={8}>
                        <Select
                            placeholder="فیلتر وضعیت"
                            style={{ width: '100%' }}
                            size="large"
                            value={statusFilter}
                            onChange={(value) => setStatusFilter(value)}
                            allowClear
                            options={[
                                { value: '1', label: 'فعال' },
                                { value: '0', label: 'غیرفعال' },
                            ]}
                        />
                    </Col>
                    <Col xs={24} sm={24} md={4}>
                        <Button icon={<ReloadOutlined />} onClick={handleReset} size="large" block>
                            بازنشانی
                        </Button>
                    </Col>
                </Row>
            </Card>

            <Card style={STYLES.card}>
                <DataGrid
                    gridKey="admin.users.list"
                    columns={[]}
                    dataSource={users}
                    loading={searching}
                    customColumns={customColumns}
                    rowKey="UserID"
                    showColumnSearch={false}
                />
            </Card>

            <UserFormModal
                open={modalOpen}
                onClose={handleCloseModal}
                editingUser={editingUser}
            />

            <NotificationModal
                key={notificationKey}
                open={notification.open}
                type={notification.type}
                message={notification.message}
                onClose={closeNotification}
            />
            <Modal
                title="رمز موقت اختصاصی"
                open={resetCredential !== null}
                onCancel={() => setResetCredential(null)}
                footer={<Button onClick={() => setResetCredential(null)}>بستن</Button>}
            >
                {resetCredential && (
                    <Space direction="vertical">
                        <Text>این رمز فقط همین‌جا نمایش داده می‌شود. آن را از مسیر امن به «{resetCredential.name}» تحویل دهید.</Text>
                        <Text code copyable dir="ltr">{resetCredential.password}</Text>
                    </Space>
                )}
            </Modal>
        </MainLayout>
    );
}
