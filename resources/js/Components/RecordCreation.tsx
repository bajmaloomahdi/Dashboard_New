import { gregorianToJalaliDisplay } from '../Utils/jalali';

export default function RecordCreation({ createdAt, createdBy }: { createdAt?: string | null; createdBy?: string | null }) {
    const date = createdAt ? gregorianToJalaliDisplay(createdAt.slice(0, 10)) : '';
    const time = createdAt?.match(/^\d{4}-\d{2}-\d{2}[ T](\d{2}:\d{2}:\d{2})/)?.[1];
    const name = createdBy?.trim();
    if (!date && !name) return null;

    return <span>
        {date && <>ثبت در <bdi>{date}{time && ` · ${time}`}</bdi></>}
        {name && <>{date ? ' · ' : ''}ثبت‌کننده {name}</>}
    </span>;
}
