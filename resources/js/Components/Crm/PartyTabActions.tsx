import type { CSSProperties, ReactNode } from 'react';

export default function PartyTabActions({ children, style }: { children: ReactNode; style?: CSSProperties }) {
    return (
        <div
            dir="rtl"
            className="crm-party-tab-actions"
            style={{ display: 'flex', justifyContent: 'flex-start', alignItems: 'center', flexWrap: 'wrap', gap: 8, ...style }}
        >
            {children}
        </div>
    );
}
