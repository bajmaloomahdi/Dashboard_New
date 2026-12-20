export const commercialRoles = {
    SUPPLIER: 'تأمین‌کننده',
    SALES_AGENT: 'نماینده فروش',
    CUSTOMER: 'مشتری',
} as const;

export type CommercialRole = keyof typeof commercialRoles;

export function commercialRelationshipOptions(role?: CommercialRole | null): CommercialRole[] {
    if (role === 'SUPPLIER' || role === 'SALES_AGENT') return [role, role === 'SUPPLIER' ? 'SALES_AGENT' : 'SUPPLIER'];
    return role === 'CUSTOMER' ? ['CUSTOMER'] : [];
}
