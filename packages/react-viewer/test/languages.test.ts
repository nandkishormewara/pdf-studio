import { describe, expect, it } from 'vitest';
import { LANGUAGES, matchLanguage } from '../../../web/src/i18n';

describe('screen languages', () => {
  it('finds the language for a browser setting', () => {
    expect(matchLanguage(['pt-PT', 'en'])).toBe('pt');
    expect(matchLanguage(['zh-TW'])).toBe('zh-Hant');
    expect(matchLanguage(['zh-Hant-HK'])).toBe('zh-Hant');
    expect(matchLanguage(['zh-CN'])).toBe('zh-Hans');
    expect(matchLanguage(['zh'])).toBe('zh-Hans');
    expect(matchLanguage(['sw', 'fr-CA'])).toBe('fr');
    expect(matchLanguage(['sw'])).toBe('en');
    expect(matchLanguage(['en-GB', 'hi'])).toBe('en');
  });

  it('loads every language', async () => {
    const save = async (l: (typeof LANGUAGES)[number]) => (await l.load!()).default['Save'];
    for (const l of LANGUAGES.slice(1)) expect(await save(l), l.code).toBeTruthy();
  });
});
