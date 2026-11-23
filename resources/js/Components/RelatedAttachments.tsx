import { useEffect, useState } from 'react';
import { Alert, Space, Tag, Typography } from 'antd';
import { PaperClipOutlined } from '@ant-design/icons';
import { gregorianToJalaliDateTimeDisplay } from '../Utils/jalali';

import { normalizeForSearch, normalizeWithMap } from '../Utils/persianSearch';

export function highlightSearch(value: string, terms: string[]) {
    if (!terms.length) return value;

    const { text, map } = normalizeWithMap(value);
    const ranges: [number, number][] = [];
    for (const term of new Set(terms)) {
        for (let index = text.indexOf(term); index !== -1; index = text.indexOf(term, index + 1)) {
            ranges.push([map[index], map[index + term.length - 1] + 1]);
        }
    }
    ranges.sort(([left], [right]) => left - right);
    const merged: [number, number][] = [];
    for (const [start, end] of ranges) {
        const previous = merged.at(-1);
        if (previous && start <= previous[1]) previous[1] = Math.max(previous[1], end);
        else merged.push([start, end]);
    }

    let offset = 0;
    const result = merged.map(([start, end]) => {
        const segment = <span key={start}>{value.slice(offset, start)}<mark>{value.slice(start, end)}</mark></span>;
        offset = end;
        return segment;
    });
    return <>{result}{value.slice(offset)}</>;
}
interface RelatedAttachment {
    name: string;
    url?: string;
    source: string;
    description?: string | null;
    occurrence?: string | null;
}

export default function RelatedAttachments({ kind, id, searchTerms = [] }: { searchTerms?: string[]; kind: 'event' | 'project' | 'message'; id: number }) {
    const [files, setFiles] = useState<RelatedAttachment[]>([]);
    const [failed, setFailed] = useState(false);

    useEffect(() => {
        const request = new AbortController();
        setFiles([]);
        setFailed(false);
        fetch(`/calendar/related-attachments/${kind}/${id}`, {
            signal: request.signal, headers: { Accept: 'application/json' },
        }).then(async (response) => {
            if (!response.ok) throw new Error('Related attachments unavailable');
            const result = await response.json();
            if (!request.signal.aborted) setFiles(result);
        }).catch(() => {
            if (!request.signal.aborted) setFailed(true);
        });
        return () => request.abort();
    }, [kind, id]);

    if (failed) return <Alert type="warning" showIcon message="دریافت توضیحات و ضمیمه‌های مرتبط انجام نشد." />;
    const matches = searchTerms.length ? files.filter((file) => {
        const text = normalizeForSearch(file.name + ' ' + (file.description ?? '') + ' ' + file.source);
        return searchTerms.every((term) => text.includes(term));
    }) : files;
    if (!matches.length) return null;

    return <section style={{ marginBlock: 12 }}>
        <Typography.Text strong>توضیحات و ضمیمه‌های مرتبط</Typography.Text>
        <Space direction="vertical" style={{ width: '100%', marginTop: 8 }}>
            {matches.map((file, index) => <div key={file.url ?? index} style={{ overflowWrap: 'anywhere' }}>
                <Space wrap size={6}>
                    {file.url ? <><PaperClipOutlined /><a href={file.url} target="_blank" rel="noopener noreferrer">{highlightSearch(file.name, searchTerms)}</a></> : <Typography.Text>{highlightSearch(file.name, searchTerms)}</Typography.Text>}
                    <Tag>{highlightSearch(file.source, searchTerms)}</Tag>
                    {file.occurrence && <Typography.Text type="secondary">
                        نوبت {gregorianToJalaliDateTimeDisplay(file.occurrence)}
                    </Typography.Text>}
                </Space>
                {file.description && <div>{highlightSearch(file.description, searchTerms)}</div>}
            </div>)}
        </Space>
    </section>;
}
