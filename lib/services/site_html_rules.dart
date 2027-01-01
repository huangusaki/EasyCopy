// Keep Rust's HTML parser and the injected WebView script on the same rules.
const siteHtmlRules = <String, Object>{
  'detail': '.comicParticulars-title',
  'rank': '.ranking-box',
  'discover': '.exemptComicList, .correlationList .exemptComic_Item',
  'home': '.content-box .swiperList, .comicRank',
  'discoverCards':
      '.exemptComic-box a[href*="/comic/"], .correlationList a[href*="/comic/"]',
  'discoverPaths': [
    '/comics',
    '/filter',
    '/search',
    '/recommend',
    '/newest',
    '/author',
  ],
  'startReading': ['開始閱讀', '开始阅读'],
};
