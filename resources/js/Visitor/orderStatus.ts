export const orderStatusLabels = {
    PENDING: 'در انتظار تأیید',
    APPROVED: 'تأیید شده',
    REJECTED: 'رد شده',
} as const;

export type OrderStatus = keyof typeof orderStatusLabels;
