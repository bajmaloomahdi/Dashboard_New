import { useRef } from 'react';
import { Button, Input, Typography, theme } from 'antd';
import { CloseOutlined, PaperClipOutlined } from '@ant-design/icons';
import { messageRequestId } from '../Utils/messageRequestId';

export type AttachmentDraft = { uid: string; file: File; description: string };

export function appendAttachmentDrafts(form: FormData, drafts: AttachmentDraft[], fileField: string, descriptionField = 'descriptions') {
    drafts.forEach((item, index) => {
        form.append(`${fileField}[${index}]`, item.file);
        form.append(`${descriptionField}[${index}]`, item.description.trim());
    });
}

export function attachmentFileSize(bytes: number) {
    if (bytes < 1024) return `${bytes} بایت`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} کیلوبایت`;
    return `${(bytes / (1024 * 1024)).toFixed(1)} مگابایت`;
}

export default function AttachmentQueue({ items, onChange, onError, validateFile, maxFiles, maxDescription = 500, disabled,
    accept, label = 'افزودن فایل', buttonType = 'default', buttonSize = 'small' }: {
    items: AttachmentDraft[];
    onChange: (items: AttachmentDraft[]) => void;
    onError?: (message: string | null) => void;
    validateFile?: (file: File) => string | null;
    maxFiles?: number;
    maxDescription?: number;
    disabled?: boolean;
    accept?: string;
    label?: string;
    buttonType?: 'default' | 'primary';
    buttonSize?: 'small' | 'middle' | 'large';
}) {
    const ref = useRef<HTMLInputElement>(null);
    const { token } = theme.useToken();
    const full = maxFiles !== undefined && items.length >= maxFiles;
    return (
        <div style={{ width: '100%', maxWidth: 720 }}>
            <input ref={ref} type="file" multiple hidden disabled={disabled || full} accept={accept}
                onChange={(event) => {
                    const selected = Array.from(event.currentTarget.files ?? []);
                    event.currentTarget.value = '';
                    if (!selected.length) return;
                    if (maxFiles !== undefined && items.length + selected.length > maxFiles) {
                        onError?.(`حداکثر ${maxFiles} فایل می‌توانید انتخاب کنید.`);
                        return;
                    }
                    for (const file of selected) {
                        const error = validateFile?.(file);
                        if (error) {
                            onError?.(error);
                            return;
                        }
                    }
                    onError?.(null);
                    onChange([...items, ...selected.map(file => ({ uid: messageRequestId(), file, description: '' }))]);
                }}
            />
            <Button icon={<PaperClipOutlined />} size={buttonSize} type={buttonType}
                disabled={disabled || full} onClick={() => ref.current?.click()}>{label}</Button>
            {items.map(item => (
                <div key={item.uid} style={{
                    display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 8, padding: '4px 8px', marginTop: 6,
                    border: `1px solid ${token.colorBorderSecondary}`, borderRadius: token.borderRadiusSM, background: token.colorFillAlter,
                }}>
                    <PaperClipOutlined />
                    <Typography.Text title={item.file.name} ellipsis style={{ minWidth: 0, flex: '1 1 130px' }}>{item.file.name}</Typography.Text>
                    <Typography.Text type="secondary" style={{ fontSize: 12 }}>
                        {attachmentFileSize(item.file.size)}{item.file.name.includes('.') && <> · <bdi>{item.file.name.split('.').at(-1)}</bdi></>}
                    </Typography.Text>
                    <Input size="small" style={{ flex: '1 1 165px', minWidth: 0 }}
                        aria-label={`توضیح فایل ${item.file.name}`} placeholder="توضیحات پیوست (اختیاری)"
                        maxLength={maxDescription} value={item.description} disabled={disabled}
                        onChange={(event) => onChange(items.map(row => row.uid === item.uid ? { ...row, description: event.target.value } : row))}
                    />
                    <Button type="text" size="small" danger icon={<CloseOutlined />} disabled={disabled}
                        aria-label={`برداشتن فایل ${item.file.name}`} onClick={() => onChange(items.filter(row => row.uid !== item.uid))} />
                </div>
            ))}
        </div>
    );
}
