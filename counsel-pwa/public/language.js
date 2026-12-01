// Auto is deliberately conservative: scripts identify languages, short noises do not.
// Latin-only text cannot reliably distinguish en/de/fr/es; choose a language explicitly.
export function detectLanguage(text, current = "en") {
  const t = String(text).replace(/\[[^\]]*\]/g, "");
  if ((t.match(/\p{L}/gu) || []).length < 6) return current;
  const scripts = [
    ["ja", /[\u3040-\u30ff]/g], ["ko", /[\uac00-\ud7af]/g],
    ["th", /[\u0e01-\u0e5b]/g], ["lo", /[\u0e81-\u0edf]/g],
    ["my", /[\u1000-\u109f]/g], ["km", /[\u1780-\u17ff]/g],
    ["hi", /[\u0900-\u097f]/g], ["zh", /[\u3400-\u9fff]/g],
  ];
  // Kana takes priority over Han only if it is substantial enough for a sentence.
  const counts = scripts.map(([lang, re]) => [lang, (t.match(re) || []).length]);
  const kana = counts[0][1];
  if (kana >= 3) counts[0][1] += counts.at(-1)[1];
  counts.sort((a, b) => b[1] - a[1]);
  const latin = (t.match(/\p{Script=Latin}/gu) || []).length;
  if (latin >= 12 && latin > counts[0][1]) return ["en", "de", "fr", "es", "vi"].includes(current) ? current : "en";
  return counts[0][1] >= 6 ? (counts[0][0] === "zh" && current === "ja" ? "ja" : counts[0][0]) : current;
}
