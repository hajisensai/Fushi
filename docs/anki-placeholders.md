# 卡片字段占位符

字段映射里能选的占位符和名称以设置页「Anki / 复习 → 字段映射」的下拉列表为准。这里只写光看名称不够用的。Anki 与 Fushi 复习用同一套占位符，值相同。

## `{subtitle-timings}`：片段内逐句字幕时间

视频制卡时，片段里每一句字幕的起止时间，写成一段 JSON：

```json
[{"text":"一行目","start":0.2,"end":1.8},{"text":"二行目","start":2.1,"end":3.4}]
```

- `start` / `end` 是秒，从导出的片段（音频或视频）开头算，精确到毫秒。
- 已计入字幕延迟，以及首尾留白和高级制卡里对起止的调整。
- 只写和片段有重叠的句子，跨出片段的部分裁掉。同时显示的两行是两条，时间相同。
- 取主字幕；没有主字幕时取副字幕。只有图形字幕、没有字幕，或不是视频来源时，字段是空的。
- 从收藏批量制卡时只有一条，就是收藏的那一句。
- 默认模板不使用它，要自己在字段映射里选。

文本里的 `<`、`>`、`&` 写成 JSON 转义，所以可以直接放进模板的隐藏元素再解析：

```html
<div id="timings" hidden>{{SubtitleTimings}}</div>
<script>
  var raw = document.getElementById('timings').textContent.trim();
  var lines = raw ? JSON.parse(raw) : [];
</script>
```
