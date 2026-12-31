// Generated from popup_bridge_manifest.dart by sync-mirrors.mjs. Do not edit.
(function (w) {
  const routes = Object.freeze({
    "dictStorage": "content",
    "getDictAsset": "content",
    "tapOutside": "local",
    "popupRendered": "local",
    "mineEntry": "all",
    "popupSettings": "content",
    "openInAnki": "all",
    "updateEntry": "all",
    "undoUpdateEntry": "all",
    "duplicateCheck": "all",
    "srsTermStatus": "all",
    "srsTermStatusBatch": "all",
    "srsOpenCard": "all",
    "favoriteEntry": "all",
    "favoriteCheck": "all",
    "setSentenceContext": "relay",
    "clearSentenceDraft": "relay",
    "textSelected": "local",
    "openLink": "all",
    "onLinkClick": "local",
    "resolveWordAudio": "all",
    "listWordAudioSources": "all",
    "playWordAudioNative": "content",
    "findMinedMatches": "all",
    "openMinedNote": "all",
    "sentenceContextPreview": "relay",
    "openSentenceContextModal": "modal",
    "popupLemmas": "all"
  });
  const enabled = (...kinds) => Object.freeze(Object.fromEntries(Object.keys(routes)
    .filter(key => kinds.includes(routes[key])).map(key => [key, true])));
  w.__fushiPopupRoutes = Object.freeze({
    content: enabled('content', 'all', 'local', 'relay', 'modal'),
    side: enabled('all', 'local'),
    nested: enabled('all', 'local', 'relay', 'modal'),
    forward: enabled('all', 'relay'),
  });
})(window);
