import { useState, useEffect, useRef, useMemo } from 'react';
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
    Tabs,
} from 'antd';
import {
    SearchOutlined,
    ReloadOutlined,
    InboxOutlined,
    SendOutlined,
    MessageOutlined,
    CopyOutlined,
    LoadingOutlined,
    EyeOutlined,
    ThunderboltOutlined,
} from '@ant-design/icons';
import { router, usePage } from '@inertiajs/react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import DataGrid from '../../Components/DataGrid';
import DueDateBadge from '../../Components/DueDateBadge';
import PriorityTag, { getPriorityPalette } from '../../Components/PriorityTag';
import { THEME, STYLES } from '../../theme';
import { MessageContentIndicators, MessageChangeTag, SeenCountTag, messageRowClass, messageAttention, MESSAGE_ROW_CSS } from '../../Components/MessageReadBadges';
import type { ColumnsType } from 'antd/es/table';

const { Title, Text } = Typography;

interface Message {
    MessageID: number;
    MessageNumber: string | null;
    Subject: string;
    MessageTypeID: number;
    MessageTypeName: string;
    msgPriorityID: number | null;
    PriorityName: string | null;
    PrioritySortOrder: number | null;
    SenderUserID: number;
    SenderName: string;
    CreateDate: string;
    DueDate: string | null;
    MessageStatusID: number;
    MessageStatusName: string;
    IsCopy: boolean | number;
    /** کارتابل: آیا پیام تا حالا باز شده؛ صادره همیشه 1 */
    IsRead?: boolean | number;
    /** تغییرِ خوانده‌نشده (توضیح/ضمیمهٔ تازه، ارجاع، تغییرِ وضعیت، رونوشت) */
    HasUnread?: boolean | number;
    HasDescription?: boolean | number;
    HasAttachment?: boolean | number;
    /** فقط صادره: رسیدِ مشاهده */
    RecipientCount?: number | string;
    SeenCount?: number | string;
}

interface FilterItem {
    MessageTypeID: number;
    MessageTypeName: string;
}

interface StatusItem {
    MessageStatusID: number;
    MessageStatusName: string;
}

interface PriorityItem {
    msgPriorityID: number;
    Name: string;
    SortOrder: number;
}

export default function MessagesIndex() {
    const { messages, mode, messageTypes, messageStatuses, priorities, filters, flash } = usePage().props as any;

    const [activeMode, setActiveMode] = useState<string>(mode === 'sent' ? 'sent' : 'inbox');
    const [searchText, setSearchText] = useState(filters?.search || '');
    const [typeFilter, setTypeFilter] = useState<string | null>(filters?.message_type_id || null);
    const [statusFilter, setStatusFilter] = useState<string | null>(filters?.message_status_id || null);
    const [priorityFilter, setPriorityFilter] = useState<string | null>(filters?.msg_priority_id || null);
    const [searching, setSearching] = useState(false);

    const [notification, setNotification] = useState<{
        open: boolean;
        type: NotificationType;
        message: string;
    }>({ open: false, type: 'success', message: '' });

    const searchTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
    const isFirstRender = useRef(true);

    useEffect(() => {
        if (flash?.success) showNotification('success', flash.success);
        if (flash?.error) showNotification('error', flash.error);
    }, [flash]);

    useEffect(() => {
        if (isFirstRender.current) {
            isFirstRender.current = false;
            return;
        }
        router.visit(activeMode === 'sent' ? '/messages/sent' : '/messages', {
            preserveState: true,
            preserveScroll: true,
            replace: true,
        });
    }, [activeMode]);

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
            const base = activeMode === 'sent' ? '/messages/sent' : '/messages';
            router.get(base, {
                search: searchText || undefined,
                message_type_id: typeFilter !== null && typeFilter !== '' ? typeFilter : undefined,
                message_status_id: statusFilter !== null && statusFilter !== '' ? statusFilter : undefined,
                msg_priority_id: priorityFilter !== null && priorityFilter !== '' ? priorityFilter : undefined,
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
    }, [searchText, typeFilter, statusFilter, priorityFilter]);

    const showNotification = (type: NotificationType, message: string) => {
        setNotification({ open: true, type, message });
    };

    const closeNotification = () => {
        setNotification((prev) => ({ ...prev, open: false }));
    };

    const handleReset = () => {
        setSearchText('');
        setTypeFilter(null);
        setStatusFilter(null);
        setPriorityFilter(null);
    };

    const typeColor = (typeName: string) =>
        typeName === 'وظیفه' ? 'orange' : 'geekblue';

    const statusColor = (statusName: string) => {
        switch (statusName) {
            case 'ارسال شده': return 'default';
            case 'ارجاع': return 'purple';
            case 'در حال انجام': return 'processing';
            case 'انجام شده': return 'success';
            case 'عودت': return 'warning';
            case 'انجام نخواهد شد': return 'error';
            default: return 'default';
        }
    };

    /** بیشترین ترتیب نمایش اولویت — برای محاسبه رنگ نسبی */
    const maxPrioritySort = useMemo(
        () => Math.max(1, ...(priorities || []).map((p: PriorityItem) => p.SortOrder || 0)),
        [priorities]
    );

    const customColumns: ColumnsType<Message> = [
        {
            title: 'مشاهده',
            key: 'read-status',
            width: 140,
            align: 'center',
            render: (_, record) => <MessageChangeTag record={record} />,
        },
        {
            title: 'شماره',
            dataIndex: 'MessageNumber',
            key: 'MessageNumber',
            width: 150,
            align: 'center',
            render: (number: string | null) =>
                number ? <span style={STYLES.codeBadge}>{number}</span> : <Text type="secondary">—</Text>,
        },
        {
            title: 'نوع',
            dataIndex: 'MessageTypeName',
            key: 'MessageTypeName',
            width: 110,
            align: 'center',
            render: (name: string) => (
                <Tag color={typeColor(name)} style={{ borderRadius: 6 }}>
                    {name}
                </Tag>
            ),
        },
        {
            title: 'اولویت',
            dataIndex: 'PriorityName',
            key: 'PriorityName',
            width: 110,
            align: 'center',
            sorter: (a: Message, b: Message) =>
                (b.PrioritySortOrder || 0) - (a.PrioritySortOrder || 0),
            render: (name: string | null, record: Message) => (
                <PriorityTag
                    name={name}
                    sortOrder={record.PrioritySortOrder}
                    maxSortOrder={maxPrioritySort}
                />
            ),
        },
        {
            title: 'موضوع',
            key: 'subject',
            align: 'center',
            render: (_, record: Message) => (
                <div style={{
                    display: 'inline-flex',
                    alignItems: 'center',
                    gap: 10,
                    minWidth: 250,
                    justifyContent: 'flex-start',
                }}>
                    <div
                        style={{
                            ...STYLES.iconBox,
                            background: record.PriorityName
                                ? getPriorityPalette(record.PrioritySortOrder, maxPrioritySort).gradient
                                : STYLES.iconBox.background,
                        }}
                    >
                        <MessageOutlined style={{ color: '#fff', fontSize: 16 }} />
                    </div>
                    <div style={{ display: 'flex', flexDirection: 'column', textAlign: 'right' }}>
                        <Space size={6} wrap>
                            <Text strong style={{ fontWeight: messageAttention(record) ? 700 : 500 }}>{record.Subject}</Text>
                            {activeMode === 'sent' ? <SeenCountTag seen={record.SeenCount} total={record.RecipientCount} /> : null}
                            {record.IsCopy === 1 || record.IsCopy === true ? (
                                <Tag
                                    icon={<CopyOutlined />}
                                    color="cyan"
                                    style={{ borderRadius: 6, marginInlineEnd: 0 }}
                                >
                                    رونوشت
                                </Tag>
                            ) : null}
                        </Space>
                    </div>
                </div>
            ),
        },
        {
            title: 'توضیحات و ضمیمه',
            key: 'content-indicators',
            align: 'center',
            width: 145,
            render: (_, record) => <MessageContentIndicators record={record} />,
        },
        {
            title: 'فرستنده',
            dataIndex: 'SenderName',
            key: 'SenderName',
            width: 150,
            align: 'center',
        },
        {
            title: 'تاریخ',
            dataIndex: 'CreateDate',
            key: 'CreateDate',
            width: 150,
            align: 'center',
            render: (date: string) => (
                <div>
                    <Text style={{ fontSize: 12 }}>
                        {new Date(date).toLocaleDateString('fa-IR')}
                    </Text>
                    <br />
                    <Text type="secondary" style={{ fontSize: 11 }}>
                        {new Date(date).toLocaleTimeString('fa-IR')}
                    </Text>
                </div>
            ),
        },
        {
            title: 'وضعیت',
            dataIndex: 'MessageStatusName',
            key: 'MessageStatusName',
            width: 130,
            align: 'center',
            render: (name: string) => (
                <Tag color={statusColor(name)} style={{ borderRadius: 6 }}>
                    {name}
                </Tag>
            ),
        },
        {
            title: 'مهلت اجرا',
            dataIndex: 'DueDate',
            key: 'DueDate',
            width: 160,
            align: 'center',
            render: (d: string | null) => <DueDateBadge value={d} />,
        },
        {
            title: 'عملیات',
            key: 'actions',
            width: 90,
            align: 'center',
            render: (_, record: Message) => (
                <Tooltip title="مشاهده جزئیات">
                    <Button
                        type="text"
                        icon={<EyeOutlined />}
                        style={{ color: THEME.info }}
                        onClick={() => router.visit(`/messages/${record.MessageID}`)}
                    />
                </Tooltip>
            ),
        },
    ];

    return (
        <MainLayout>
            <PageHeader
                icon={<InboxOutlined />}
                title="کارتابل پیام‌ها"
                subtitle="پیام‌های وارده و صادره"
                stats={[
                    {
                        icon: activeMode === 'sent' ? <SendOutlined /> : <InboxOutlined />,
                        label: activeMode === 'sent' ? 'صادره' : 'وارده',
                        value: `${(messages || []).length} پیام`,
                    },
                ]}
            />

            <Card style={{ marginBottom: 16, ...STYLES.filterCard }}>
                <Tabs
                    activeKey={activeMode}
                    onChange={setActiveMode}
                    items={[
                        {
                            key: 'inbox',
                            label: (
                                <span>
                                    <InboxOutlined /> وارده
                                </span>
                            ),
                        },
                        {
                            key: 'sent',
                            label: (
                                <span>
                                    <SendOutlined /> صادره
                                </span>
                            ),
                        },
                    ]}
                />

                <Row gutter={[16, 16]} align="middle" style={{ marginTop: 8 }}>
                    <Col xs={24} sm={12} md={7}>
                        <Input
                            placeholder="جستجو در موضوع یا شماره..."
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
                    <Col xs={24} sm={12} md={5}>
                        <Select
                            placeholder="نوع پیام"
                            style={{ width: '100%' }}
                            size="large"
                            value={typeFilter}
                            onChange={(value) => setTypeFilter(value)}
                            allowClear
                            options={(messageTypes || []).map((t: FilterItem) => ({
                                value: String(t.MessageTypeID),
                                label: t.MessageTypeName,
                            }))}
                        />
                    </Col>
                    <Col xs={24} sm={12} md={4}>
                        <Select
                            placeholder="اولویت"
                            style={{ width: '100%' }}
                            size="large"
                            value={priorityFilter}
                            onChange={(value) => setPriorityFilter(value)}
                            allowClear
                            options={(priorities || []).map((p: PriorityItem) => {
                                const palette = getPriorityPalette(p.SortOrder, maxPrioritySort);
                                return {
                                    value: String(p.msgPriorityID),
                                    label: (
                                        <Space size={6}>
                                            <span style={{ width: 9, height: 9, borderRadius: '50%', background: palette.gradient, display: 'inline-block' }} />
                                            <span style={{ color: palette.color, fontWeight: 600 }}>{p.Name}</span>
                                        </Space>
                                    ),
                                };
                            })}
                        />
                    </Col>
                    <Col xs={24} sm={12} md={5}>
                        <Select
                            placeholder="وضعیت"
                            style={{ width: '100%' }}
                            size="large"
                            value={statusFilter}
                            onChange={(value) => setStatusFilter(value)}
                            allowClear
                            options={(messageStatuses || []).map((s: StatusItem) => ({
                                value: String(s.MessageStatusID),
                                label: s.MessageStatusName,
                            }))}
                        />
                    </Col>
                    <Col xs={24} sm={12} md={3}>
                        <Button icon={<ReloadOutlined />} onClick={handleReset} size="large" block>
                            بازنشانی
                        </Button>
                    </Col>
                </Row>
            </Card>

            <Card style={STYLES.card}>
                <DataGrid
                    gridKey={activeMode === 'sent' ? 'messages.sent' : 'messages.inbox'}
                    columns={[]}
                    dataSource={messages}
                    loading={searching}
                    customColumns={customColumns}
                    rowKey="MessageID"
                    showColumnSearch={false}
                    rowClassName={messageRowClass}
                    onRowClick={(record) => router.visit(`/messages/${record.MessageID}`)}
                />
                <style>{MESSAGE_ROW_CSS}</style>
            </Card>

            <NotificationModal
                open={notification.open}
                type={notification.type}
                message={notification.message}
                onClose={closeNotification}
            />
        </MainLayout>
    );
}
