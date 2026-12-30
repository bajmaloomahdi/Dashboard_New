import { useEffect, useMemo, useState } from 'react';
import type { CalendarEvent } from '../../Types';
import { requestForm } from '../../Utils/formRequest';
import { matchesSearch } from './calendarUtils';

function commentOccurrence(event: CalendarEvent) {
    return {
        EventID: Number(event.EventID),
        OriginalStart: event.RecurrenceType && event.RecurrenceType !== 'NONE'
            ? (event.OriginalOccurrenceStart ?? event.StartDateTime).replace('T', ' ').slice(0, 19) : null,
    };
}

export function commentOccurrenceKey(event: CalendarEvent): string {
    const { EventID, OriginalStart } = commentOccurrence(event);
    return EventID + '|' + (OriginalStart ?? '');
}

export function useCommentMatches(query: string, candidates: CalendarEvent[] | null, colorNames?: Record<string, string>, revision = 0): Set<string> {
    const [result, setResult] = useState<{ request: string; revision: number; hits: Set<string> }>();
    const q = query.trim();
    const request = useMemo(() => {
        if (!q || !candidates) return '';
        const unique = new Map<string, ReturnType<typeof commentOccurrence>>();
        for (const event of candidates) {
            if (!event.EventID || Number(event.IsBusyOnly) === 1 || matchesSearch(event, q, colorNames)) continue;
            unique.set(commentOccurrenceKey(event), commentOccurrence(event));
            if (unique.size === 3000) break;
        }
        return unique.size ? JSON.stringify({ q, occurrences: Array.from(unique.values()) }) : '';
    }, [q, candidates, colorNames]);

    useEffect(() => {
        if (!request) return;
        const controller = new AbortController();
        const timer = window.setTimeout(async () => {
            try {
                const response = await requestForm('/calendar/search-comments', 'POST', JSON.parse(request), controller.signal);
                if (!controller.signal.aborted) setResult({ request, revision, hits: new Set(response.matches ?? []) });
            } catch {
                if (!controller.signal.aborted) setResult({ request, revision, hits: new Set() });
            }
        }, 300);
        return () => {
            controller.abort();
            window.clearTimeout(timer);
        };
    }, [request, revision]);

    return result?.request === request && result.revision === revision ? result.hits : EMPTY_MATCHES;
}

const EMPTY_MATCHES = new Set<string>();
