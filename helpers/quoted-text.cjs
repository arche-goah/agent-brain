/**
 * Library: the one reading of "quoted text" in a reply. Talk ABOUT a sentence quotes it; the sentence itself stands
 * bare - so a gate matches its words on the text with the quoted spans removed.
 *
 * Why one file (2026-11-29): the same stripper lived as a private copy in a dozen gates, and the copies drifted -
 * commitment-carrier-gate knew „…“ and "…" but not “…” or »…«, so an English promise in curly quotes, or a German
 * one in »…«, still counted as a promise. New gates take this one; the older copies move here as they are touched.
 *
 * Spans: fenced and inline code, „…“ (curly or straight close), “…”, "…", »…«, «…», ‹…›, and `>` quote lines.
 * Inline spans stop at a line end, so one stray mark never swallows the rest of a reply.
 */
const SPANS = [/„[^“”"\n]*[“”"]/g, /“[^”\n]*”/g, /"[^"\n]*"/g, /»[^«\n]*«/g, /«[^»\n]*»/g, /‹[^›\n]*›/g];

/** `text` with code, quoted spans and `>` quote lines replaced by a space. */
function stripQuoted(text) {
  let t = String(text || '').replace(/```[\s\S]*?```/g, ' ').replace(/`[^`\n]*`/g, ' ');
  for (const rx of SPANS) t = t.replace(rx, ' ');
  return t.replace(/^\s*>.*$/gm, ' ');
}

/** The inner text of every quoted span (code excluded): what a reply cites. */
function quotedSpans(text) {
  const t = String(text || '').replace(/```[\s\S]*?```/g, ' ').replace(/`[^`\n]*`/g, ' ');
  const out = [];
  for (const rx of SPANS) for (const m of t.matchAll(rx)) out.push(m[0].slice(1, -1));
  return out;
}

module.exports = { stripQuoted, quotedSpans };
