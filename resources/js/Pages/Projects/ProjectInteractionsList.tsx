import { Alert, Button, Card, Empty, Space, Tag, Typography } from 'antd';
import PartyTabActions from '../../Components/Crm/PartyTabActions';
import CrmDeleteButton from '../../Components/Crm/CrmDeleteButton';
import RecordCreation from '../../Components/RecordCreation';
import { formatCrmPersonName } from '../../Utils/crmPersonName';
import { gregorianToJalaliDisplay } from '../../Utils/jalali';
import { toBool } from '../../Utils/bool';

export interface ProjectInteraction {
    InteractionID: number;
    InteractionDate: string;
    Subject: string;
    Description?: string | null;
    Outcome?: string | null;
    InteractionTypeDisplayName?: string | null;
    Status: string;
    IsActive: boolean | number | string;
    Date_InsertFirst?: string | null;
    CreatedByName?: string | null;
    OwnerName?: string | null;
    PartyName?: string | null;
    PartyID?: number | null;
    PersonID?: number | null;
    PersonName?: string | null;
    PersonTitleName?: string | null;
    FollowUpOfSubject?: string | null;
    Attachments?: { InteractionAttachmentID: number; FileName: string; Description?: string | null; DownloadUrl: string }[];
}

const statusLabels: Record<string, string> = { PLANNED: 'برنامه‌ریزی‌شده', DONE: 'انجام‌شده', CANCELED: 'لغوشده' };

export default function ProjectInteractionsList({ items, denied, filtered, canManage, canDelete, onDeleted }: {
    items: ProjectInteraction[];
    denied: boolean;
    filtered: boolean;
    canManage?: boolean;
    canDelete?: boolean;
    onDeleted: (success: boolean, text: string) => void;
}) {
    if (denied) return <Alert showIcon type="info" message="مجوز مشاهدهٔ تعاملات پروژه را ندارید." />;
    if (!items.length) return <Empty description={filtered ? 'تعاملی با این فیلترها پیدا نشد.' : 'تعاملی برای این پروژه ثبت نشده است.'} />;

    return <Space direction="vertical" size={8} style={{ width: '100%' }}>
        {items.map(item => {
            const profile = item.PartyID ? `/crm/parties/${item.PartyID}` : item.PersonID ? `/crm/persons/${item.PersonID}` : null;
            const person = formatCrmPersonName(item.PersonName, item.PersonTitleName);
            return <Card key={item.InteractionID} size="small">
                <Space direction="vertical" size={4} style={{ width: '100%', overflowWrap: 'anywhere' }}>
                    <Space wrap>
                        <Typography.Text strong>{item.Subject}</Typography.Text>
                        {item.InteractionTypeDisplayName && <Tag>{item.InteractionTypeDisplayName}</Tag>}
                        {statusLabels[item.Status] && <Tag>{statusLabels[item.Status]}</Tag>}
                        {!toBool(item.IsActive) && <Tag>غیرفعال</Tag>}
                    </Space>
                    <Typography.Text>
                        <bdi>{gregorianToJalaliDisplay(item.InteractionDate.slice(0, 10))} · {item.InteractionDate.slice(11, 19)}</bdi>
                    </Typography.Text>
                    <Typography.Text type="secondary">
                        <RecordCreation createdAt={item.Date_InsertFirst} createdBy={item.CreatedByName} />
                    </Typography.Text>
                    {(item.PartyName || person) && <Typography.Text type="secondary">{[item.PartyName, person].filter(Boolean).join(' · ')}</Typography.Text>}
                    {item.FollowUpOfSubject && <Typography.Text type="secondary">پیگیریِ {item.FollowUpOfSubject}</Typography.Text>}
                    {item.Description && <Typography.Text style={{ whiteSpace: 'pre-wrap' }}>{item.Description}</Typography.Text>}
                    {item.Outcome && <Typography.Text>نتیجه {item.Outcome}</Typography.Text>}
                    {(item.Attachments ?? []).map(attachment => <div key={attachment.InteractionAttachmentID}>
                        <a href={attachment.DownloadUrl}>{attachment.FileName}</a>
                        {attachment.Description && <Typography.Text type="secondary"> · {attachment.Description}</Typography.Text>}
                    </div>)}
                    {(profile || canDelete) && <PartyTabActions>
                        {profile && <Button size="small" href={`${profile}?tab=interactions&interaction=${item.InteractionID}`}>
                            {canManage ? 'مشاهده و ویرایش در CRM' : 'مشاهده در CRM'}
                        </Button>}
                        {canDelete && <CrmDeleteButton entity="interaction" id={item.InteractionID} label="تعامل" onDone={onDeleted} />}
                    </PartyTabActions>}
                </Space>
            </Card>;
        })}
    </Space>;
}
