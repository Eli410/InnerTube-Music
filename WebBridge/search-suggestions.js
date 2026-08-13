export function normalizeSearchSuggestionQuery(value) {
  return String(value ?? '').trim().replace(/\s+/g, ' ');
}

export function searchSuggestionKey(value) {
  return normalizeSearchSuggestionQuery(value).normalize('NFKC').toLowerCase();
}

export function normalizeSearchSuggestions(sections, query, limit = 8) {
  const maximumCount = Math.max(0, Math.floor(Number(limit) || 0));
  if (!maximumCount) return [];

  const queryKey = searchSuggestionKey(query);
  const seen = new Set(queryKey ? [queryKey] : []);
  const suggestions = [];

  for (const section of Array.from(sections || [])) {
    for (const item of Array.from(section?.contents || [])) {
      const rawValue = item?.suggestion;
      const value = normalizeSearchSuggestionQuery(
        typeof rawValue === 'string' ? rawValue : rawValue?.toString?.()
      );
      const key = searchSuggestionKey(value);
      if (!key || seen.has(key)) continue;

      seen.add(key);
      suggestions.push(value);
      if (suggestions.length === maximumCount) return suggestions;
    }
  }

  return suggestions;
}
