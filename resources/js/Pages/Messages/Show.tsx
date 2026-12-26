import DeleteAttachmentButton from '../../Components/DeleteAttachmentButton';
import AttachmentQueue, { attachmentFileSize, type AttachmentDraft } from '../../Components/AttachmentQueue';
import AttachmentDescription from '../../Components/AttachmentDescription';
import { requestForm } from '../../Utils/formRequest';
import { newestFirst } from '../../Utils/newestFirst';
import PreferenceTable from '../../Components/PreferenceTable';
import { useState, useEffect } from 'react';
import axios from 'axios';
import { messageRequestId } from '../../Utils/messageRequestId';
import { invalidateMessageUnread } from '../../Utils/messageUnread';
import { workflowLetterRequest } from '../../Utils/workflowLetterRequest';
import {
    Card,
    Button,
    Space,
    Tag,
    Typography,
    Row,
    Col,
    Empty,
    Avatar,
    Select,
    Input,
    Alert,
    Divider,
} from 'antd';
import {
    PaperClipOutlined,
    DownloadOutlined,
    MessageOutlined,
    CopyOutlined,
    UserOutlined,
    ClockCircleOutlined,
    SendOutlined,
    SaveOutlined,
    AuditOutlined,
    CommentOutlined,
    UserAddOutlined,
    PictureOutlined,
    PlayCircleOutlined,
    ProjectOutlined,
} from '@ant-design/icons';
import { Link, router, usePage, useForm } from '@inertiajs/react';
import MainLayout from '../../Layouts/MainLayout';
import PageHeader from '../../Components/PageHeader';
import ChipTabs from '../../Components/ChipTabs';
import NotificationModal, { NotificationType } from '../../Components/NotificationModal';
import DueDateBadge from '../../Components/DueDateBadge';
import { WILL_NOT_DO_STATUS } from '../../Utils/taskStatus';
import WorkflowTaskCard from '../../Components/Workflow/WorkflowTaskCard';
import StartWorkflowModal from '../../Components/Workflow/StartWorkflowModal';
import { THEME, STYLES } from '../../theme';
import { SeenReceipt } from '../../Components/MessageReadBadges';

const { Title, Text } = Typography;

const gradientHeadStyle = {
    background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
    border: 'none',
    borderRadius: '12px 12px 0 0',
};

const whiteTitle = (text: any) => (
    <span style={{ color: '#fff', fontWeight: 600 }}>{text}</span>
);

interface MessageHeader {
    MessageID: number;
    MessageNumber: string | null;
    Subject: string;
    MessageText: string | null;
    MessageTypeName: string;
    msgPriorityID: number | null;
    PriorityName: string | null;
    PrioritySortOrder: number | null;
    PriorityDescription?: string | null;
    SenderName: string;
    CreateDate: string;
    DueDate: string | null;
    ProjectID?: number | string | null;
    ProjectTitle?: string | null;
}

interface MessageDetail {
    MessageDetailID: number;
    FromName: string;
    ToName: string;
    MessageStatusName: string;
    Description: string | null;
    CreateDate: string;
    /** رسیدِ مشاهدهٔ گیرنده */
    ToSeen?: boolean | number;
    ToSeenDate?: string | null;
    ToLastSeenDate?: string | null;
}

interface CopyItem {
    MessageCopyID: number;
    UserID: number;
    FullName: string;
    CreateDate: string;
    CreateUserName: string | null;
    Description: string | null;
    /** رسیدِ مشاهدهٔ رونوشت‌گیرنده */
    Seen?: boolean | number;
    SeenDate?: string | null;
    LastSeenDate?: string | null;
}

interface Attachment {
    MessageAttachmentID: number;
    FileName: string;
    FileExtension: string | null;
    FileSize: number;
    FilePath: string;
    CreateDate: string;
    CreateUserName: string | null;
    CreateUser: number;
    Description?: string | null;
}

type CommentAttachment = Omit<Attachment, 'MessageAttachmentID'> & { MessageCommentAttachmentID: number };

interface CommentItem {
    MessageCommentID: number;
    UserID: number;
    UserName: string;
    Comment: string;
    CreateDate: string;
    attachments?: CommentAttachment[];
}

interface StatusItem {
    MessageStatusID: number;
    MessageStatusName: string;
}

interface UserItem {
    UserID: number;
    FullName: string;
    UnitName: string | null;
    IsManager: boolean | number;
}

interface PriorityItem {
    msgPriorityID: number;
    Name: string;
    SortOrder: number;
}

export default function MessageShow() {
    const {
        message,
        details,
        copies,
        attachments,
        canDeleteMessageAttachments,
        statuses,
        users,
        comments,
        priorities,
        isLastRecipient,
        isTask,
        isWfTask,
        workflowPermissions,
        canStartWorkflow,
        canComment,
        currentUserId,
        cartableSeenToken,
        statusRevision,
        flash,
    } = usePage().props as any;

    const msg: MessageHeader = message;
    useEffect(() => {
        if (typeof cartableSeenToken !== 'string') return;
        const request = new AbortController();
        let sent = false;
        const confirmView = () => {
            if (document.visibilityState !== 'visible' || sent) return;
            sent = true;
            void axios.post(`/messages/${msg.MessageID}/seen`, { token: cartableSeenToken }, {
                signal: request.signal, headers: { Accept: 'application/json' },
            }).then(() => invalidateMessageUnread(Number(currentUserId))).catch(() => { sent = false; });
        };
        const frame = requestAnimationFrame(confirmView);
        document.addEventListener('visibilitychange', confirmView);
        return () => {
            cancelAnimationFrame(frame);
            document.removeEventListener('visibilitychange', confirmView);
            request.abort();
        };
    }, [msg.MessageID, cartableSeenToken, currentUserId]);
    const detailList: MessageDetail[] = details || [];
    const lastDetail = detailList[detailList.length - 1];
    const willNotDo = !isWfTask && lastDetail?.MessageStatusName === WILL_NOT_DO_STATUS;
    const copyList: CopyItem[] = copies || [];
    const attachmentList = newestFirst<Attachment>(attachments || [], (a) => a.CreateDate, (a) => a.MessageAttachmentID);
    const statusList: StatusItem[] = (statuses || []).filter(
        (status: StatusItem) => !willNotDo || status.MessageStatusName !== 'ارجاع',
    );
    const userList: UserItem[] = users || [];
    const commentList = newestFirst<CommentItem>(comments || [], (c) => c.CreateDate, (c) => c.MessageCommentID);
    const priorityList: PriorityItem[] = priorities || [];

    // فیلتر ضمیمه‌های عکس
    const imageAttachments = attachmentList.filter((a: Attachment) => {
        const ext = (a.FileExtension || '').toLowerCase();
        return ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'].includes(ext);
    });

    const [notification, setNotification] = useState<{
        open: boolean;
        type: NotificationType;
        message: string;
    }>({ open: false, type: 'success', message: '' });

    const [notificationKey, setNotificationKey] = useState(0);

    const showNotification = (type: NotificationType, m: string) => {
        setNotificationKey((k) => k + 1);
        setNotification({ open: true, type, message: m });
    };

    // شروعِ فرایند رویِ این پیام (فازِ ۳ — P0)
    const [startWfOpen, setStartWfOpen] = useState(false);

    const handleStartWfSuccess = (m: string) => {
        setStartWfOpen(false);
        showNotification('success', m);
        router.reload();
    };

    useEffect(() => {
        if (flash?.success) showNotification('success', flash.success);
        if (flash?.error) showNotification('error', flash.error);
    }, [flash]);

    const closeNotification = () => setNotification((prev) => ({ ...prev, open: false }));

    // فرم تغییر وضعیت / ارجاع
    const [forwardRequestId, setForwardRequestId] = useState(messageRequestId);
    const { data, setData, post, transform, processing, errors } = useForm({
        MessageStatusID: null as number | null,
        ToUserID: null as number | null,
        Description: '',
    });

    // فرم نظر
    const { data: commentData, setData: setCommentData, post: postComment, processing: commentProcessing, errors: commentErrors, reset: resetComment, transform: transformComment } = useForm({
        Comment: '',
        comment_attachments: [] as File[],
    });

    // فرم افزودن رونوشت
    const { data: copyData, setData: setCopyData, post: postCopy, processing: copyProcessing, errors: copyErrors, reset: resetCopy } = useForm({
        CopyUserID: null as number | null,
        Description: '',
    });

    const [commentFileList, setCommentFileList] = useState<AttachmentDraft[]>([]);

    const selectedStatus = statusList.find((s) => s.MessageStatusID === data.MessageStatusID);
    const isReferral = selectedStatus?.MessageStatusName === 'ارجاع';

    // کاربرانی که هنوز رونوشت نیستند
    const copyUserOptions = userList
        .filter((u) => !copyList.some((c) => c.UserID === u.UserID))
        .map((u: UserItem) => ({
            value: u.UserID,
            label: (
                <Space>
                    <Text>{u.FullName}</Text>
                    {u.IsManager === 1 || u.IsManager === true ? (
                        <Tag color="gold" style={{ borderRadius: 6, marginInlineEnd: 0 }}>مدیر</Tag>
                    ) : null}
                    {u.UnitName ? <Text type="secondary" style={{ fontSize: 12 }}>{u.UnitName}</Text> : null}
                </Space>
            ),
        }));

    const userOptions = userList.map((u: UserItem) => ({
        value: u.UserID,
        label: (
            <Space>
                <Text>{u.FullName}</Text>
                {u.IsManager === 1 || u.IsManager === true ? (
                    <Tag color="gold" style={{ borderRadius: 6, marginInlineEnd: 0 }}>مدیر</Tag>
                ) : null}
                {u.UnitName ? <Text type="secondary" style={{ fontSize: 12 }}>{u.UnitName}</Text> : null}
            </Space>
        ),
    }));

    const handleSubmitStatus = async () => {
        if (!data.MessageStatusID) {
            showNotification('warning', 'لطفاً وضعیت را انتخاب کنید.');
            return;
        }

        if (isReferral) {
            if (!data.ToUserID) {
                showNotification('warning', 'لطفاً کاربر مقصد ارجاع را انتخاب کنید.');
                return;
            }
            const attempt = await workflowLetterRequest(Number(currentUserId), {
                messageId: msg.MessageID,
                to: data.ToUserID,
                description: data.Description,
            }, forwardRequestId, 'forward-message');
            transform(() => ({ ...data, RequestID: attempt.id }));
            post(`/messages/${msg.MessageID}/forward`, {
                preserveScroll: true,
                onSuccess: () => {
                    attempt.complete();
                    setForwardRequestId(messageRequestId());
                },
            });
        } else {
            transform((fields) => ({ ...fields, ExpectedRevision: statusRevision }));
            post(`/messages/${msg.MessageID}/status`, {
                preserveScroll: true,
                onSuccess: () => setData({ MessageStatusID: null, ToUserID: null, Description: '' }),
            });
        }
    };

    const descriptionEditor = (record: Attachment | CommentAttachment, url: string) => (
        <AttachmentDescription value={record.Description} onSave={Number(record.CreateUser) === Number(currentUserId)
            ? async (description, expectedDescription) => {
                const result = await requestForm(url + '/description', 'PUT', { description, expectedDescription });
                if (!result.success) throw new Error(result.message);
                router.reload({ only: ['attachments', 'comments'] });
            } : undefined} />
    );

    // دکمه هوشمند نظر
    const getSubmitButtonText = () => {
        const hasComment = commentData.Comment.trim() !== '';
        const hasFiles = commentFileList.length > 0;
        if (hasComment && hasFiles) return 'ثبت';
        if (hasComment) return 'ثبت توضیح';
        if (hasFiles) return 'ثبت ضمیمه';
        return 'ثبت';
    };

    const handleSubmitComment = () => {
        const hasComment = commentData.Comment.trim() !== '';
        const hasFiles = commentFileList.length > 0;

        if (!hasComment && !hasFiles) {
            showNotification('warning', 'توضیح یا ضمیمه را وارد کنید.');
            return;
        }
        transformComment((fields) => ({
            ...fields, comment_attachments: commentFileList.map(item => item.file),
            comment_attachment_descriptions: commentFileList.map(item => item.description.trim()),
        }));
        postComment(`/messages/${msg.MessageID}/comment`, {
            preserveScroll: true,
            forceFormData: true,
            onSuccess: () => {
                resetComment();
                setCommentFileList([]);
            },
        });
    };

    // ثبت رونوشت جدید
    const handleSubmitCopy = () => {
        if (!copyData.CopyUserID) {
            showNotification('warning', 'لطفاً کاربر رونوشت را انتخاب کنید.');
            return;
        }
        postCopy(`/messages/${msg.MessageID}/copy`, {
            preserveScroll: true,
            onSuccess: () => resetCopy(),
        });
    };

    const statusColor = (statusName: string) => {
        switch (statusName) {
            case 'ارسال شده': return 'default';
            case 'ارجاع': return 'purple';
            case 'در حال انجام': return 'processing';
            case 'انجام شده': return 'success';
            case 'عودت': return 'warning';
            case WILL_NOT_DO_STATUS: return isWfTask ? 'error' : 'default';
            default: return 'default';
        }
    };

    const formatSize = (bytes: number) => {
        if (bytes < 1024) return bytes + ' B';
        if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + ' KB';
        return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
    };

    const [activeTab, setActiveTab] = useState<'message' | 'comments'>('message');

    const tabDefs = [
        { key: 'message' as const, label: 'پیام', icon: <MessageOutlined />, count: null },
        {
            key: 'comments' as const,
            label: 'نظرات و ضمیمه‌ها',
            icon: <CommentOutlined />,
            count: commentList.length + attachmentList.length,
        },
    ];

    return (
        <MainLayout>
            <div className="msg-show">
            <style>{`
                /* موبایل — عرض کمتر از ۷۶۸px */
                @media (max-width: 767px) {
                    .msg-show .ant-card-body { padding: 14px !important; }

                    /* ChipTabs: به‌جای شکستن چندخطی، اسکرول افقی کنترل‌شده */
                    .msg-show .chip-tabbar {
                        flex-wrap: nowrap !important;
                        overflow-x: auto;
                        overflow-y: hidden;
                        -webkit-overflow-scrolling: touch;
                        scrollbar-width: none;
                    }
                    .msg-show .chip-tabbar::-webkit-scrollbar { display: none; }
                    .msg-show .chip-tab { flex: 0 0 auto; }

                    .msg-show .msg-text-box { padding: 12px 14px !important; }

                    /* دکمه‌ی عملیات تمام‌عرض و قابل لمس */
                    .msg-show .msg-action-row { justify-content: stretch; }
                    .msg-show .msg-action-row > .ant-btn { width: 100%; }

                    /* نام فایل ضمیمه: محدود و شکسته‌شونده */
                    .msg-show .msg-att-name {
                        display: block;
                        max-width: 58vw;
                        overflow-wrap: anywhere;
                        word-break: break-word;
                    }
                }

                /* شکستن متن طولانی / URL / رشته‌ی بدون فاصله در هر عرضی */
                .msg-show .msg-longtext {
                    overflow-wrap: anywhere;
                    word-break: break-word;
                }

                /* گارد جلوگیری از سرریز افقی صفحه */
                .msg-show .ant-card { max-width: 100%; }
                .msg-show .ant-table-wrapper { max-width: 100%; }
            `}</style>

            <PageHeader
                icon={<MessageOutlined />}
                title={msg.Subject}
                subtitle={msg.MessageNumber || undefined}
                backHref="/messages"
                backLabel="بازگشت"
                tags={[
                    { label: msg.MessageTypeName },
                    ...(msg.PriorityName ? [{ label: `اولویت ${msg.PriorityName}` }] : []),
                ]}
                stats={[
                    { icon: <UserOutlined />, label: 'فرستنده', value: msg.SenderName },
                    { icon: <ClockCircleOutlined />, label: 'تاریخ ارسال', value: new Date(msg.CreateDate).toLocaleString('fa-IR') },
                    ...(isTask && msg.ProjectID && msg.ProjectTitle ? [{
                        icon: <ProjectOutlined />,
                        label: 'پروژه',
                        value: <Link href={`/projects/${msg.ProjectID}`} style={{ color: 'inherit', textDecoration: 'underline' }}>{msg.ProjectTitle}</Link>,
                    }] : []),
                    ...(isTask && msg.DueDate
                        ? [{
                            icon: <ClockCircleOutlined />,
                            label: 'مهلت اجرا',
                            value: <DueDateBadge value={msg.DueDate} showRelative={!willNotDo} />,
                        }]
                        : []),
                ]}
                actions={
                    canStartWorkflow ? (
                        <Button
                            type="primary"
                            ghost
                            icon={<PlayCircleOutlined />}
                            onClick={() => setStartWfOpen(true)}
                        >
                            شروع فرایند
                        </Button>
                    ) : undefined
                }
            />

            <ChipTabs items={tabDefs} activeKey={activeTab} onChange={setActiveTab} />

            {activeTab === 'message' && (
                <>
                    {/* کارتِ Workflow — فقط وقتی sp_GetMessageHeader گفته این پیام واقعاً به یک
                        StepInstanceِ Workflow متصل است (isWfTask). برایِ وظیفهٔ عادی/پروژه (isTask
                        بدونِ isWfTask) هیچ fetchای به /workflow/messages/{id} زده نمی‌شود. */}
                    <WorkflowTaskCard
                        messageId={msg.MessageID}
                        isWfTask={!!isWfTask}
                        currentUserId={Number(currentUserId)}
                        users={userList}
                        permissions={workflowPermissions || []}
                    />

                    {/* تغییر وضعیت وظیفه — فقط برای آخرین گیرنده، و فقط اگر تسکِ Workflow نباشد
                        (برایِ تسکِ Workflow، WorkflowTaskCard بالا جایگزینِ کاملِ این فرم است) */}
                    {isTask && isLastRecipient && !isWfTask ? (
                <Card
                    title={whiteTitle(
                        <Space>
                            <AuditOutlined />
                            <span>تغییر وضعیت وظیفه</span>
                        </Space>
                    )}
                    headStyle={gradientHeadStyle}
                    style={{ ...STYLES.card, marginBottom: 16 }}
                >
                    {'status' in errors && typeof errors.status === 'string' && errors.status ? (
                        <Alert type="error" message={errors.status} showIcon style={{ marginBottom: 12, borderRadius: 8 }} />
                    ) : null}
                    <Row gutter={[16, 16]}>
                        <Col xs={24} md={8}>
                            <Select
                                style={{ width: '100%' }}
                                size="large"
                                placeholder="انتخاب وضعیت جدید"
                                value={data.MessageStatusID ?? undefined}
                                onChange={(v: number) => {
                                    setData('MessageStatusID', v);
                                    if (v !== data.MessageStatusID) setData('ToUserID', null);
                                }}
                                options={(statusList || []).map((s: StatusItem) => ({
                                    value: s.MessageStatusID,
                                    label: s.MessageStatusName,
                                }))}
                            />
                        </Col>

                        {isReferral ? (
                            <Col xs={24} md={8}>
                                <Select
                                    style={{ width: '100%' }}
                                    size="large"
                                    placeholder="جستجو و انتخاب کاربر مقصد..."
                                    value={data.ToUserID ?? undefined}
                                    onChange={(v: number) => setData('ToUserID', v)}
                                    options={userOptions}
                                    optionFilterProp="label"
                                    showSearch
                                />
                            </Col>
                        ) : null}

                        <Col xs={24} md={8}>
                            <Input.TextArea
                                rows={2}
                                placeholder={selectedStatus?.MessageStatusName === WILL_NOT_DO_STATUS ? 'دلیل انجام نشدن (اختیاری)' : 'توضیح (اختیاری)...'}
                                value={data.Description}
                                onChange={(e) => setData('Description', e.target.value)}
                                maxLength={1000}
                                showCount
                            />
                        </Col>
                    </Row>

                    <Row justify="end" className="msg-action-row" style={{ marginTop: 24 }}>
                        <Button
                            type="primary"
                            icon={<SaveOutlined />}
                            size="large"
                            loading={processing}
                            onClick={handleSubmitStatus}
                        >
                            ثبت
                        </Button>
                    </Row>
                </Card>
            ) : null}

            {/* متن پیام */}
            <Card
                title={whiteTitle(
                    <Space>
                        <MessageOutlined />
                        <span>متن پیام</span>
                    </Space>
                )}
                headStyle={gradientHeadStyle}
                style={{ ...STYLES.card, marginBottom: 16 }}
            >
                <div className="msg-text-box" style={{ background: '#fafafa', borderRadius: 10, padding: '16px 20px', minHeight: 80 }}>
                    <Text className="msg-longtext" style={{ whiteSpace: 'pre-wrap', lineHeight: 2, fontSize: 15, display: 'block' }}>
                        {msg.MessageText || '—'}
                    </Text>
                </div>
            </Card>

            {/* گردش پیام */}
            <Card
                title={whiteTitle(
                    <Space>
                        <SendOutlined />
                        <span>گردش پیام</span>
                    </Space>
                )}
                headStyle={gradientHeadStyle}
                style={{ ...STYLES.card, marginBottom: 16 }}
            >
                {detailList.length === 0 ? (
                    <Empty description="گردشی ثبت نشده است" />
                ) : (
                    <PreferenceTable gridKey="messages.details.history"
                        rowKey="MessageDetailID"
                        dataSource={detailList}
                        pagination={false}
                        size="middle"
                        scroll={{ x: 'max-content' }}
                        columns={[
                            {
                                title: 'فرستنده',
                                dataIndex: 'FromName',
                                key: 'FromName',
                                align: 'center',
                                render: (name: string) => (
                                    <Space>
                                        <Avatar size={26} style={{ background: '#667eea', fontSize: 12 }}>
                                            {name ? name.charAt(0) : <UserOutlined />}
                                        </Avatar>
                                        <Text>{name}</Text>
                                    </Space>
                                ),
                            },
                            {
                                title: 'گیرنده',
                                dataIndex: 'ToName',
                                key: 'ToName',
                                align: 'center',
                                render: (name: string) => (
                                    <Space>
                                        <Avatar size={26} style={{ background: '#764ba2', fontSize: 12 }}>
                                            {name ? name.charAt(0) : <UserOutlined />}
                                        </Avatar>
                                        <Text>{name}</Text>
                                    </Space>
                                ),
                            },
                            {
                                title: 'مشاهده',
                                key: 'seen',
                                align: 'center',
                                width: 140,
                                render: (_: unknown, r: MessageDetail) => <SeenReceipt seen={r.ToSeen} seenDate={r.ToSeenDate} lastSeenDate={r.ToLastSeenDate} />,
                            },
                            {
                                title: 'وضعیت',
                                dataIndex: 'MessageStatusName',
                                key: 'MessageStatusName',
                                align: 'center',
                                width: 130,
                                render: (name: string) => (
                                    <Tag color={statusColor(name)} style={{ borderRadius: 6 }}>
                                        {name}
                                    </Tag>
                                ),
                            },
                            {
                                title: 'توضیحات',
                                dataIndex: 'Description',
                                key: 'Description',
                                align: 'center',
                                render: (desc: string | null) =>
                                    desc ? <Text>{desc}</Text> : <Text type="secondary">—</Text>,
                            },
                            {
                                title: 'تاریخ و ساعت',
                                dataIndex: 'CreateDate',
                                key: 'CreateDate',
                                align: 'center',
                                width: 180,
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
                        ]}
                    />
                )}
            </Card>

            {/* رونوشت‌ها + افزودن رونوشت */}
            <Card
                title={whiteTitle(
                    <Space>
                        <CopyOutlined />
                        <span>رونوشت‌ها</span>
                    </Space>
                )}
                headStyle={gradientHeadStyle}
                style={{ ...STYLES.card, marginBottom: 16 }}
            >
                {copyList.length === 0 ? (
                    <Empty description="رونوشتی ثبت نشده است" />
                ) : (
                    <PreferenceTable gridKey="messages.details.recipients"
                        rowKey="MessageCopyID"
                        dataSource={copyList}
                        pagination={false}
                        size="middle"
                        style={{ marginBottom: 16 }}
                        scroll={{ x: 'max-content' }}
                        columns={[
                            {
                                title: 'نام',
                                dataIndex: 'FullName',
                                key: 'FullName',
                                align: 'center',
                                render: (name: string) => (
                                    <Space>
                                        <Avatar size={28} style={{ background: '#13c2c2', fontSize: 13 }}>
                                            {name ? name.charAt(0) : <UserOutlined />}
                                        </Avatar>
                                        <Text>{name}</Text>
                                    </Space>
                                ),
                            },
                            {
                                title: 'مشاهده',
                                key: 'seen',
                                align: 'center',
                                width: 140,
                                render: (_: unknown, r: CopyItem) => <SeenReceipt seen={r.Seen} seenDate={r.SeenDate} lastSeenDate={r.LastSeenDate} />,
                            },
                            {
                                title: 'توضیحات',
                                dataIndex: 'Description',
                                key: 'Description',
                                align: 'center',
                                render: (desc: string | null) =>
                                    desc ? <Text>{desc}</Text> : <Text type="secondary">—</Text>,
                            },
                            {
                                title: 'تاریخ و ساعت',
                                dataIndex: 'CreateDate',
                                key: 'CreateDate',
                                align: 'center',
                                width: 180,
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
                                title: 'ایجادکننده',
                                dataIndex: 'CreateUserName',
                                key: 'CreateUserName',
                                align: 'center',
                                width: 160,
                                render: (name: string | null) =>
                                    name ? (
                                        <Space>
                                            <UserOutlined style={{ color: THEME.info }} />
                                            <Text>{name}</Text>
                                        </Space>
                                    ) : (
                                        <Text type="secondary">—</Text>
                                    ),
                            },
                        ]}
                    />
                )}

                {/* فرم افزودن رونوشت */}
                <Divider style={{ margin: '16px 0' }} />
                <Row gutter={[16, 16]} align="bottom">
                    <Col xs={24} md={10}>
                        <Text type="secondary" style={{ display: 'block', marginBottom: 6 }}>
                            افزودن رونوشت جدید
                        </Text>
                        <Select
                            style={{ width: '100%' }}
                            size="large"
                            placeholder="جستجو و انتخاب کاربر..."
                            value={copyData.CopyUserID ?? undefined}
                            onChange={(v: number) => setCopyData('CopyUserID', v)}
                            options={copyUserOptions}
                            optionFilterProp="label"
                            showSearch
                        />
                    </Col>
                    <Col xs={24} md={10}>
                        <Input
                            size="large"
                            placeholder="توضیح (اختیاری)..."
                            value={copyData.Description}
                            onChange={(e) => setCopyData('Description', e.target.value)}
                            maxLength={1000}
                        />
                    </Col>
                    <Col xs={24} md={4}>
                        <Button
                            type="primary"
                            icon={<UserAddOutlined />}
                            size="large"
                            block
                            loading={copyProcessing}
                            onClick={handleSubmitCopy}
                        >
                            افزودن
                        </Button>
                    </Col>
                </Row>
                {'copy' in copyErrors && typeof copyErrors.copy === 'string' && copyErrors.copy ? (
                    <Alert type="error" message={copyErrors.copy} showIcon style={{ marginTop: 12, borderRadius: 8 }} />
                ) : null}
            </Card>
            </>
            )}

            {activeTab === 'comments' && (
            <>
            {/* نظرات / توضیحات */}
            <Card
                title={whiteTitle(
                    <Space>
                        <CommentOutlined />
                        <span>نظرات و توضیحات</span>
                    </Space>
                )}
                headStyle={gradientHeadStyle}
                style={{ ...STYLES.card, marginBottom: 16 }}
            >
                {/* فرم افزودن نظر — فقط اگه مجاز باشه */}
                {canComment ? (
                    <>
                        {'comment' in commentErrors && typeof commentErrors.comment === 'string' && commentErrors.comment ? (
                            <Alert type="error" message={commentErrors.comment} showIcon style={{ marginBottom: 12, borderRadius: 8 }} />
                        ) : null}
                        <Row gutter={[16, 16]}>
                            <Col xs={24}>
                                <Input.TextArea
                                    rows={3}
                                    placeholder="توضیح یا نظر خود را بنویسید..."
                                    value={commentData.Comment}
                                    onChange={(e) => setCommentData('Comment', e.target.value)}
                                    maxLength={2000}
                                    showCount
                                />
                            </Col>
                            <Col xs={24} style={{ marginTop: 12 }}>
                                <AttachmentQueue items={commentFileList} onChange={setCommentFileList} disabled={commentProcessing} />
                            </Col>
                        </Row>
                        <Row justify="end" className="msg-action-row" style={{ marginTop: 12 }}>
                            <Button
                                type="primary"
                                icon={<SaveOutlined />}
                                size="large"
                                loading={commentProcessing}
                                onClick={handleSubmitComment}
                            >
                                {getSubmitButtonText()}
                            </Button>
                        </Row>
                        <Divider style={{ margin: '16px 0' }} />
                    </>
                ) : null}
                {commentList.length === 0 ? (
                    <Empty description="هنوز توضیحی ثبت نشده است" />
                ) : (
                    <Space direction="vertical" size={16} style={{ width: '100%' }}>
                        {commentList.map((c) => (
                            <div
                                key={c.MessageCommentID}
                                style={{
                                    background: '#fafafa',
                                    borderRadius: 10,
                                    padding: '12px 16px',
                                    width: '100%',
                                }}
                            >
                                <Space wrap>
                                    <Avatar size={28} style={{ background: '#667eea', fontSize: 13 }}>
                                        {c.UserName ? c.UserName.charAt(0) : <UserOutlined />}
                                    </Avatar>
                                    <Text strong>{c.UserName}</Text>
                                    <Text type="secondary" style={{ fontSize: 11 }}>
                                        <ClockCircleOutlined /> {new Date(c.CreateDate).toLocaleString('fa-IR')}
                                    </Text>
                                </Space>
                                <div style={{ marginTop: 8 }}>
                                    <Text className="msg-longtext" style={{ whiteSpace: 'pre-wrap', lineHeight: 1.8, display: 'block' }}>
                                        {c.Comment || ''}
                                    </Text>
                                </div>
                                {c.attachments?.map(file => {
                                    const url = `/messages/${msg.MessageID}/comments/${c.MessageCommentID}/attachments/${file.MessageCommentAttachmentID}`;
                                    const image = /^(png|jpe?g|gif|webp|bmp)$/i.test(file.FileExtension ?? '');
                                    return <div key={file.MessageCommentAttachmentID} style={{ marginTop: 8 }}>
                                        <Space wrap size={6}>
                                            <PaperClipOutlined />
                                            <a href={url}>{file.FileName}</a>
                                            <Text type="secondary">{attachmentFileSize(Number(file.FileSize))} · {file.FileExtension ?? '—'}</Text>
                                            {image && <a href={url} target="_blank" rel="noopener noreferrer">پیش‌نمایش</a>}
                                            {canDeleteMessageAttachments && <DeleteAttachmentButton url={url} name={file.FileName}
                                                onDeleted={() => router.reload({ only: ['comments', 'cartableSeenToken'] })}
                                                onError={error => showNotification('error', error)} />}
                                        </Space>
                                        <div>{descriptionEditor(file, url)}</div>
                                    </div>;
                                })}

                            </div>
                        ))}
                    </Space>
                )}

            </Card>

            {/* ضمیمه‌ها */}
            <Card
                title={whiteTitle(
                    <Space>
                        <PaperClipOutlined />
                        <span>ضمیمه‌ها</span>
                    </Space>
                )}
                headStyle={gradientHeadStyle}
                style={{ ...STYLES.card, marginBottom: 16 }}
            >
                {attachmentList.length === 0 ? (
                    <Empty description="ضمیمه‌ای ثبت نشده است" />
                ) : (
                    <PreferenceTable gridKey="messages.details.attachments"
                        rowKey="MessageAttachmentID"
                        dataSource={attachmentList}
                        pagination={false}
                        size="middle"
                        scroll={{ x: 'max-content' }}
                        columns={[
                            {
                                title: 'نام فایل',
                                dataIndex: 'FileName',
                                key: 'FileName',
                                render: (name: string, record: Attachment) => {
                                    const ext = (record.FileExtension || '').toLowerCase();
                                    const isImage = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'].includes(ext);

                                    return isImage ? (
                                        <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
                                            <a
                                                href={`/messages/${msg.MessageID}/attachments/${record.MessageAttachmentID}`}
                                                target="_blank"
                                                rel="noopener noreferrer"
                                                style={{
                                                    display: 'block',
                                                    border: '1px solid #e8e8e8',
                                                    borderRadius: 10,
                                                    padding: 6,
                                                    background: '#fafafa',
                                                    boxShadow: '0 2px 8px rgba(0,0,0,0.08)',
                                                    transition: 'all 0.3s',
                                                }}
                                            >
                                                <img
                                                    src={`/messages/${msg.MessageID}/attachments/${record.MessageAttachmentID}`}
                                                    alt={name}
                                                    style={{
                                                        width: 80,
                                                        height: 60,
                                                        objectFit: 'cover',
                                                        borderRadius: 6,
                                                        display: 'block',
                                                    }}
                                                />
                                            </a>
                                            <div style={{ minWidth: 0 }}>
                                                <Text strong className="msg-att-name">{name}</Text>
                                                {record.FileExtension ? (
                                                    <Tag color="geekblue" style={{ borderRadius: 6, marginTop: 2 }}>
                                                        {record.FileExtension}
                                                    </Tag>
                                                ) : null}
                                            </div>
                                        </div>
                                    ) : (
                                        <Space>
                                            <Avatar size={32} style={{ background: '#f0f5ff', color: '#667eea' }}>
                                                <PaperClipOutlined />
                                            </Avatar>
                                            <div style={{ minWidth: 0 }}>
                                                <Text strong className="msg-att-name">{name}</Text>
                                                {record.FileExtension ? (
                                                    <Tag color="geekblue" style={{ borderRadius: 6, marginTop: 2 }}>
                                                        {record.FileExtension}
                                                    </Tag>
                                                ) : null}
                                            </div>
                                        </Space>
                                    );
                                },
                            },
                            {
                                title: 'حجم',
                                dataIndex: 'FileSize',
                                key: 'FileSize',
                                width: 90,
                                align: 'center',
                                render: (size: number) => (
                                    <Text type="secondary">{formatSize(size)}</Text>
                                ),
                            },
                            {
                                title: 'کاربر',
                                dataIndex: 'CreateUserName',
                                key: 'CreateUserName',
                                width: 150,
                                align: 'center',
                                render: (name: string | null) =>
                                    name ? (
                                        <Space>
                                            <UserOutlined style={{ color: THEME.info }} />
                                            <Text>{name}</Text>
                                        </Space>
                                    ) : (
                                        <Text type="secondary">—</Text>
                                    ),
                            },
                            {
                                title: 'تاریخ و ساعت',
                                dataIndex: 'CreateDate',
                                key: 'CreateDate',
                                width: 170,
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
                                title: 'توضیح', key: 'Description', width: 220,
                                render: (_, record: Attachment) => descriptionEditor(record, `/messages/${msg.MessageID}/attachments/${record.MessageAttachmentID}`),
                            },
                            {
                                title: 'دانلود',
                                key: 'download',
                                width: canDeleteMessageAttachments ? 210 : 110,
                                align: 'center',
                                render: (_, record: Attachment) => {
                                    const url = '/messages/' + msg.MessageID + '/attachments/' + record.MessageAttachmentID;
                                    return <Space wrap>
                                        <a href={url} target="_blank" rel="noopener noreferrer">
                                            <Button type="primary" ghost icon={<DownloadOutlined />} size="small">دانلود</Button>
                                        </a>
                                        {canDeleteMessageAttachments && <DeleteAttachmentButton url={url} name={record.FileName}
                                            onDeleted={() => router.reload({ only: ['attachments', 'cartableSeenToken'] })}
                                            onError={error => showNotification('error', error)} />}
                                    </Space>;
                                },
                            },
                        ]}
                    />
                )}
            </Card>

            {/* تصاویر پیام — آخر صفحه */}
            {imageAttachments.length > 0 ? (
                <Card
                    title={whiteTitle(
                        <Space>
                            <PictureOutlined />
                            <span>تصاویر</span>
                        </Space>
                    )}
                    headStyle={gradientHeadStyle}
                    style={{ ...STYLES.card, marginTop: 16 }}
                >
                    <Row gutter={[16, 16]}>
                        {imageAttachments.map((img) => (
                            <Col key={img.MessageAttachmentID} xs={12} sm={8} md={6} lg={4}>
                                <a
                                    href={`/messages/${msg.MessageID}/attachments/${img.MessageAttachmentID}`}
                                    target="_blank"
                                    rel="noopener noreferrer"
                                    style={{ display: 'block' }}
                                >
                                    <div
                                        style={{
                                            border: '1px solid #e8e8e8',
                                            borderRadius: 12,
                                            padding: 8,
                                            background: '#fafafa',
                                            boxShadow: '0 2px 8px rgba(0,0,0,0.08)',
                                            transition: 'all 0.3s',
                                            textAlign: 'center',
                                        }}
                                        onMouseEnter={(e) => {
                                            e.currentTarget.style.transform = 'translateY(-3px)';
                                            e.currentTarget.style.boxShadow = '0 6px 20px rgba(102,126,234,0.3)';
                                        }}
                                        onMouseLeave={(e) => {
                                            e.currentTarget.style.transform = 'translateY(0)';
                                            e.currentTarget.style.boxShadow = '0 2px 8px rgba(0,0,0,0.08)';
                                        }}
                                    >
                                        <img
                                            src={`/messages/${msg.MessageID}/attachments/${img.MessageAttachmentID}`}
                                            alt={img.FileName}
                                            style={{
                                                width: '100%',
                                                height: 110,
                                                objectFit: 'cover',
                                                borderRadius: 8,
                                                display: 'block',
                                            }}
                                        />
                                        <Text
                                            type="secondary"
                                            style={{
                                                fontSize: 11,
                                                display: 'block',
                                                marginTop: 6,
                                                overflow: 'hidden',
                                                textOverflow: 'ellipsis',
                                                whiteSpace: 'nowrap',
                                            }}
                                        >
                                            {img.FileName}
                                        </Text>
                                    </div>
                                </a>
                            </Col>
                        ))}
                    </Row>
                </Card>
            ) : null}
            </>
            )}
            </div>

            <NotificationModal
                key={notificationKey}
                open={notification.open}
                type={notification.type}
                message={notification.message}
                onClose={closeNotification}
            />

            <StartWorkflowModal
                open={startWfOpen}
                onClose={() => setStartWfOpen(false)}
                entityType="MESSAGE"
                entityId={msg.MessageID}
                onSuccess={handleStartWfSuccess}
            />
        </MainLayout>
    );
}
