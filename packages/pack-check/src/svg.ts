// SPDX-License-Identifier: Apache-2.0
/**
 * A strict SVG checker (same tokenizer and rules as liso_packs `SvgSanitizer`). Packs may only ship
 * plain vector icons: an allow list of elements and attributes, local `#id` references only, no
 * scripts, event handlers, foreignObject, external references, DOCTYPE, entities or CDATA.
 */
import { rules } from "@liso/pack-formats";

const ELEMENTS = new Set(rules.svg.elements);
const ATTRIBUTES = new Set(rules.svg.attributes);
const DROP = new Set(rules.svg.dropWithContent);
const NAME = /^[A-Za-z_][A-Za-z0-9:_.-]*/;
const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" };

export interface SvgReport {
  /** "svg.invalid" when it could not be read, "svg.unsafe" when it holds forbidden content. */
  code: "svg.invalid" | "svg.unsafe" | null;
  problems: string[];
}

/** Decodes the five XML entities and numeric references; null on any other entity. */
export function decodeEntities(s: string): string | null {
  let out = "";
  let i = 0;
  while (i < s.length) {
    const ch = s[i] as string;
    if (ch !== "&") {
      out += ch;
      i++;
      continue;
    }
    const end = s.indexOf(";", i);
    if (end < 0 || end - i > 10) return null;
    const ent = s.slice(i + 1, end);
    if (ENTITIES[ent] !== undefined) out += ENTITIES[ent];
    else if (/^#[0-9]{1,7}$/.test(ent))
      out += String.fromCodePoint(Number(ent.slice(1)) % 0x110000);
    else if (/^#x[0-9A-Fa-f]{1,6}$/.test(ent))
      out += String.fromCodePoint(Number.parseInt(ent.slice(2), 16) % 0x110000);
    else return null;
    i = end + 1;
  }
  return out;
}

/** Problems with one attribute value (already decoded), or null. */
export function attributeProblem(name: string, value: string): string | null {
  // biome-ignore lint/suspicious/noControlCharactersInRegex: control characters hide "javascript:"
  const squashed = value.toLowerCase().replace(/[\s\u0000-\u001f]+/g, "");
  if (/(javascript|vbscript|data):/.test(squashed)) return `${name} holds a script or data URL`;
  if ((name === "href" || name === "xlink:href") && !squashed.startsWith("#"))
    return `${name} must point inside the file (#id)`;
  const urls = squashed.match(/url\(([^)]*)\)?/g) ?? [];
  for (const u of urls) {
    const target = u.slice(4).replace(/^['"]/, "");
    if (!target.startsWith("#")) return `${name} references an external url()`;
  }
  if (name === "style" && /(@import|expression\(|behavior:|-moz-binding)/.test(squashed))
    return "style holds an import or expression";
  return null;
}

/** Checks an SVG file's text. */
export function checkSvg(text: string): SvgReport {
  const problems: string[] = [];
  const invalid = (why: string): SvgReport => ({ code: "svg.invalid", problems: [why] });
  if (/<!DOCTYPE|<!ENTITY|<!\[CDATA\[/i.test(text))
    return { code: "svg.unsafe", problems: ["DOCTYPE, ENTITY and CDATA are not allowed"] };
  const stack: string[] = [];
  let sawRoot = false;
  let i = 0;
  while (i < text.length) {
    if (text.startsWith("<!--", i)) {
      const end = text.indexOf("-->", i + 4);
      if (end < 0) return invalid("unclosed comment");
      i = end + 3;
      continue;
    }
    if (text.startsWith("<?", i)) {
      const end = text.indexOf("?>", i + 2);
      if (end < 0) return invalid("unclosed processing instruction");
      const target =
        text
          .slice(i + 2, end)
          .trim()
          .split(/\s/)[0] ?? "";
      if (target.toLowerCase() !== "xml" || sawRoot)
        problems.push(`processing instruction <?${target}> is not allowed`);
      i = end + 2;
      continue;
    }
    if (text.startsWith("</", i)) {
      const end = text.indexOf(">", i);
      if (end < 0) return invalid("unclosed end tag");
      const name = text
        .slice(i + 2, end)
        .trim()
        .toLowerCase();
      if (stack.pop() !== name) return invalid(`unbalanced </${name}>`);
      i = end + 1;
      continue;
    }
    if (text[i] === "<") {
      i++;
      const m = NAME.exec(text.slice(i));
      if (!m) return invalid("bad tag name");
      const name = m[0].toLowerCase();
      i += m[0].length;
      if (!sawRoot) {
        if (name !== "svg") return invalid("the root element must be <svg>");
        sawRoot = true;
      } else if (stack.length === 0) return invalid("content after the root element");
      if (DROP.has(name)) problems.push(`<${name}> is not allowed`);
      else if (!ELEMENTS.has(name)) problems.push(`<${name}> is not an allowed element`);
      let selfClosing = false;
      for (;;) {
        const ws = /^\s*/.exec(text.slice(i));
        i += ws ? ws[0].length : 0;
        if (i >= text.length) return invalid("unclosed tag");
        if (text.startsWith("/>", i)) {
          selfClosing = true;
          i += 2;
          break;
        }
        if (text[i] === ">") {
          i++;
          break;
        }
        const a = NAME.exec(text.slice(i));
        if (!a) return invalid(`bad attribute in <${name}>`);
        const attr = a[0].toLowerCase();
        i += a[0].length;
        const eq = /^\s*=\s*/.exec(text.slice(i));
        if (!eq) return invalid(`attribute ${attr} needs a quoted value`);
        i += eq[0].length;
        const quote = text[i];
        if (quote !== '"' && quote !== "'")
          return invalid(`attribute ${attr} needs a quoted value`);
        const close = text.indexOf(quote, i + 1);
        if (close < 0) return invalid(`unclosed value for ${attr}`);
        const raw = text.slice(i + 1, close);
        i = close + 1;
        if (raw.includes("<")) return invalid(`< in the value of ${attr}`);
        const value = decodeEntities(raw);
        if (value === null) return invalid(`unknown entity in ${attr}`);
        if (attr.startsWith("on")) problems.push(`event handler ${attr} is not allowed`);
        else if (!ATTRIBUTES.has(attr)) problems.push(`attribute ${attr} is not allowed`);
        else {
          const p = attributeProblem(attr, value);
          if (p) problems.push(p);
        }
      }
      if (!selfClosing) stack.push(name);
      continue;
    }
    const next = text.indexOf("<", i);
    const chunk = text.slice(i, next < 0 ? text.length : next);
    if (decodeEntities(chunk) === null) return invalid("unknown entity in text");
    if (chunk.trim() && stack.length === 0) return invalid("text outside the root element");
    i = next < 0 ? text.length : next;
  }
  if (!sawRoot) return invalid("no <svg> element");
  if (stack.length) return invalid(`unclosed <${stack[stack.length - 1]}>`);
  return { code: problems.length ? "svg.unsafe" : null, problems };
}
