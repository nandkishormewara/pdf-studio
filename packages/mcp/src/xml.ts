/**
 * The part of a browser's DOMParser that the rich text of comments needs: elements, attributes and text. The text comes
 * from the PDF, so it reads in one pass, and refuses what is broken, very long or nested deeper than any editor writes.
 */
const LONGEST = 1_000_000, DEEPEST = 100;
const ENTITIES: Record<string, string> = { lt: '<', gt: '>', amp: '&', quot: '"', apos: '\'', nbsp: '\u00a0' };

const decode = (s: string) => s.replace(/&(?:#(\d{1,7})|#x([\da-f]{1,6})|([a-z]{2,4}));/gi, (all, dec?: string, hex?: string, name?: string) => {
  if (name) return ENTITIES[name] ?? all;
  const code = dec ? Number(dec) : parseInt(hex!, 16);
  return code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
});

class Text {
  nodeType = 3;
  textContent: string;
  constructor(text: string) { this.textContent = text; }
}
class Element {
  nodeType = 1;
  childNodes: (Element | Text)[] = [];
  name: string;
  private attributes: Map<string, string>;
  constructor(name: string, attributes: Map<string, string>) { this.name = name; this.attributes = attributes; }
  get localName() { return this.name.slice(this.name.indexOf(':') + 1); }
  getAttribute(name: string) { return this.attributes.get(name) ?? null; }
}

/** The root element, or null when the XML is not well formed. */
function parse(xml: string): Element | null {
  if (xml.length > LONGEST) return null;
  const top = new Element('', new Map()), open = [top];
  let at = 0;
  const until = (end: string, from: number) => { const i = xml.indexOf(end, from); return i < 0 ? xml.length : i; };
  while (at < xml.length) {
    const inside = open[open.length - 1];
    if (xml[at] !== '<') {
      const end = until('<', at);
      inside.childNodes.push(new Text(decode(xml.slice(at, end))));
      at = end;
    } else if (xml.startsWith('<!--', at)) at = until('-->', at + 4) + 3;
    else if (xml.startsWith('<![CDATA[', at)) {
      const end = until(']]>', at + 9);
      inside.childNodes.push(new Text(xml.slice(at + 9, end)));
      at = end + 3;
    } else if (xml[at + 1] === '?' || xml[at + 1] === '!') at = until('>', at) + 1;
    else if (xml[at + 1] === '/') {
      const end = until('>', at);
      if (open.length < 2 || inside.name !== xml.slice(at + 2, end).trim()) return null;
      open.pop();
      at = end + 1;
    } else {
      const name = /[^\s/>]*/y, attribute = /\s*([^\s=/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/y, close = /\s*(\/?)>/y;
      name.lastIndex = at + 1;
      const tag = name.exec(xml)![0], attributes = new Map<string, string>();
      if (!tag) return null;
      at = name.lastIndex;
      for (let m; (attribute.lastIndex = at, m = attribute.exec(xml)); at = attribute.lastIndex) attributes.set(m[1], decode(m[2] ?? m[3]));
      close.lastIndex = at;
      const end = close.exec(xml);
      if (!end) return null;
      at = close.lastIndex;
      const element = new Element(tag, attributes);
      inside.childNodes.push(element);
      if (!end[1]) open.push(element);
      if (open.length > DEEPEST) return null;
    }
  }
  return open.length === 1 ? top.childNodes.find((n) => n instanceof Element) ?? null : null;
}

export class DOMParser {
  parseFromString(xml: string) {
    const root = parse(xml);
    return { documentElement: root, querySelector: (name: string) => (name === 'parsererror' && !root ? {} : null) };
  }
}
