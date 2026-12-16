export const commercialRoles = {
    SUPPLIER: 'تأمین‌کننده',
    SALES_AGENT: 'نماینده فروش',
    CUSTOMER: 'مشتری',
} as const;

export type CommercialRole = keyof typeof commercialRoles;
