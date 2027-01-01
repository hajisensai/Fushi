## BUG-7052 · 制卡落进 Fushi 复习时，落卡前手改的字段不生效
- **报告**：2027-01-01（做拍板台 w64VNcTngq-ui「浏览器扩展调整制卡分两页」时读代码发现）
- **真实性**：✅ 真 bug（根因 `packages/fushi_anki/lib/src/anki_note_composer.dart` `buildMinedFields`：手改值按**字段名**记在 `MiningRequestOverrides.fieldValues`，这里却直接用映射的键去取；Anki 的映射键就是字段名，复习的映射键是 fieldId，一个都对不上，改了的字段照映射自动填，没有任何提示）
- **[x] ① 已修复** — 渲染前先按 `fieldNames`（fieldId → 字段名）把手改值换成映射键；同一处还有 `ImmersionMinePayload.fromJson` 把覆盖项 JSON 当表单文本还原，手写内容里的 `+` / `%xx` 会被改掉，改为原样保留
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_mining_test.dart`「落卡前的字段预览按复习笔记类型列字段；按字段名手改的值落进复习卡」、`fushi/test/sync/immersion_mine_payload_test.dart`「miningOverrides 是 JSON」
- **备注**：应用内「高级制卡」的字段区仍按 Anki 的映射列字段（`loadAdvancedMiningFieldsSection` 读的是 Anki 设置），目标是复习时列出的名字可能与复习笔记类型不一致；同名字段从这次起生效，列表本身另行登记。
