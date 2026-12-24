import type { ReactNode } from 'react';

export default function CalendarDateLabel({ children, secondary }: { children: ReactNode; secondary?: ReactNode }) {
    if (secondary == null) return <>{children}</>;
    return (
        <span style={{ display: 'inline-flex', flexDirection: 'column', alignItems: 'center', lineHeight: 1.2 }}>
            <span>{children}</span>
            <small title="میلادی" style={{ fontSize: '0.8em', fontWeight: 400, opacity: 0.72 }}>{secondary}</small>
        </span>
    );
}
