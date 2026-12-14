/// 页内脚本共用的「单指轻点」身份追踪（BUG 见 docs/bugs，反馈 EETUnwU_ga）。
///
/// 与设计系统无关：纯 JS 字符串，注入各 WebView 页面脚本。
///
/// 根因：此前各脚本用 `e.touches.length !== 1` 判「单指」。墨水屏（BOOX 悬浮球无障碍等）
/// 会在 WebView 触摸状态机里滞留一根永不 `touchend` 的幽灵触点，之后每一次真实单指轻点
/// 的 `touches.length` 都 >= 2，手势闸门永久误判多指，点空白 / 点词全部失效。
///
/// 做法：按 `Touch.identifier` 认「这一下」的触点——`touchstart` 取 `changedTouches[0]`
/// 作为本次手势的触点，之后只看这根触点的 move / end；其他触点只有**真的动过**
/// （距起点超过 [slop]）才算多指（捏合、双指滑动必然会动，滞留的幽灵触点不会动）。
/// 不用定时器、重试或总触点数。
const String kFushiTouchTrackerJs = '''
(function(){
  if (window.__fushiTouch) return;
  var SLOP = 10, seen = {};
  function prune(e){
    var live = {};
    for (var i = 0; i < (e.touches || []).length; i++) live[e.touches[i].identifier] = 1;
    for (var k in seen) if (!live[k]) delete seen[k];
  }
  window.__fushiTouch = {
    begin: function(e){
      prune(e);
      var t = e.changedTouches && e.changedTouches[0];
      if (!t) return null;
      seen[t.identifier] = {x: t.clientX, y: t.clientY, moved: false};
      return t;
    },
    track: function(e){
      for (var i = 0; i < (e.touches || []).length; i++) {
        var t = e.touches[i], s = seen[t.identifier];
        if (s && !s.moved &&
            (Math.abs(t.clientX - s.x) > SLOP || Math.abs(t.clientY - s.y) > SLOP)) {
          s.moved = true;
        }
      }
    },
    multi: function(e, id){
      for (var i = 0; i < (e.touches || []).length; i++) {
        var t = e.touches[i];
        if (t.identifier === id) continue;
        var s = seen[t.identifier];
        if (s && s.moved) return true;
      }
      return false;
    },
    find: function(list, id){
      if (id === null || id === undefined || !list) return null;
      for (var i = 0; i < list.length; i++) if (list[i].identifier === id) return list[i];
      return null;
    },
    end: function(e){
      var c = e.changedTouches || [];
      for (var i = 0; i < c.length; i++) delete seen[c[i].identifier];
    }
  };
})();
''';
