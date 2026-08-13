import {
  normalizeSearchSuggestionQuery,
  normalizeSearchSuggestions,
  searchSuggestionKey
} from '../WebBridge/search-suggestions.js';

const text = value => ({ toString: () => value });
const sections = [
  {
    contents: [
      { suggestion: text('  Taylor   Swift  ') },
      { suggestion: text('Taylor Swift songs') },
      { suggestion: text('') }
    ]
  },
  {
    contents: [
      { suggestion: text('TAYLOR SWIFT SONGS') },
      { suggestion: 'Taylor Swift albums' },
      { suggestion: text('Taylor Swift live') },
      { suggestion: text('Taylor Swift lyrics') }
    ]
  }
];

const suggestions = normalizeSearchSuggestions(sections, 'taylor swift', 3);
const expected = ['Taylor Swift songs', 'Taylor Swift albums', 'Taylor Swift live'];
if (JSON.stringify(suggestions) !== JSON.stringify(expected)) {
  throw new Error(`Unexpected normalized suggestions: ${JSON.stringify(suggestions)}`);
}

if (normalizeSearchSuggestionQuery('  late \n night\t jazz ') !== 'late night jazz') {
  throw new Error('Suggestion queries were not normalized.');
}

if (searchSuggestionKey('ＴＡＹＬＯＲ  Swift') !== searchSuggestionKey('taylor swift')) {
  throw new Error('Suggestion cache keys were not Unicode-normalized.');
}

if (normalizeSearchSuggestions(sections, 'anything', 0).length !== 0) {
  throw new Error('Suggestion limits were not respected.');
}

console.log(JSON.stringify({ suggestions }, null, 2));
