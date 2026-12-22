// Local, text-only draft. Never changes subtitle tracks or sends a request.
// The normal host /api/mine path still validates, resolves templates and commits.
(function (root) {
  'use strict';
  function compose(before, current, after) {
    return [...before, current, ...after].map(line => String(line).trim()).filter(Boolean).join('\n');
  }
  function card(expression, reading, glossary, sentence, target) {
    expression = expression.trim();
    sentence = sentence.trim();
    if (!expression || !sentence) return null;
    const plain = text => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    const meaning = plain(glossary.trim()).replace(/\r?\n/g, '<br>');
    const fields = {expression: plain(expression), reading: plain(reading.trim()), glossary: meaning, glossaryFirst: meaning};
    return {fields, sentence, ...(target ? {target} : {})};
  }
  root.fushiMiningDraft = Object.freeze({compose, card});
})(window);
