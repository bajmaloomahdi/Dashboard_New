import { useState } from 'react';
import { Alert, Button, Input, Space, Typography } from 'antd';
import { EditOutlined } from '@ant-design/icons';

export default function AttachmentDescription({ value, onSave, maxLength = 1000, disabled }: {
    value?: string | null;
    onSave?: (value: string | null, expected: string | null) => Promise<void>;
    maxLength?: number;
    disabled?: boolean;
}) {
    const [draft, setDraft] = useState<{ value: string; expected: string | null } | null>(null);
    const [error, setError] = useState<string | null>(null);
    const [saving, setSaving] = useState(false);

    return draft && onSave ? (
        <Space orientation="vertical" size={6} style={{ width: '100%', maxWidth: 480 }}>
            <Input.TextArea aria-label="توضیح پیوست" placeholder="توضیح پیوست (اختیاری)" rows={2}
                value={draft.value} maxLength={maxLength} disabled={disabled || saving}
                onChange={(event) => setDraft({ ...draft, value: event.target.value })} />
            {error && <Alert type="error" showIcon message={error} />}
            <Space wrap>
                <Button type="primary" size="small" loading={saving} disabled={disabled} onClick={async () => {
                    if (saving || disabled) return;
                    setError(null);
                    setSaving(true);
                    try {
                        await onSave(draft.value.trim() || null, draft.expected);
                        setDraft(null);
                    } catch (problem) {
                        setError(problem instanceof Error ? problem.message : 'ذخیرهٔ توضیح انجام نشد.');
                    } finally {
                        setSaving(false);
                    }
                }}>ذخیره توضیح</Button>
                <Button size="small" disabled={saving} onClick={() => { setError(null); setDraft(null); }}>انصراف</Button>
            </Space>
        </Space>
    ) : (
        <Space wrap size={6}>
            {value && <Typography.Text style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{value}</Typography.Text>}
            {onSave && <Button type="text" size="small" icon={<EditOutlined />} disabled={disabled}
                onClick={() => setDraft({ value: value ?? '', expected: value ?? null })}>
                {value ? 'ویرایش توضیح' : 'افزودن توضیح'}
            </Button>}
        </Space>
    );
}
