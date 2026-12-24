function clean(value?: string | null): string {
    return (value ?? '').trim().replace(/\s+/gu, ' ');
}

function comparable(value: string): string {
    return value.replace(/[يى]/g, 'ی').replace(/ك/g, 'ک');
}

export function crmPersonNameWithoutTitle(name?: string | null, title?: string | null): string {
    let words = clean(name).split(' ');
    const prefix = clean(title).split(' ');
    if (!prefix[0]) return words.join(' ');
    while (words.length >= prefix.length && prefix.every((word, index) => comparable(word) === comparable(words[index]))) {
        words = words.slice(prefix.length);
    }
    return words.join(' ');
}

export function formatCrmPersonName(name?: string | null, title?: string | null): string {
    return [clean(title), crmPersonNameWithoutTitle(name, title)].filter(Boolean).join(' ');
}
