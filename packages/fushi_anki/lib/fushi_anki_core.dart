/// fushi_anki 的**零 Flutter** 子集：模型、note type 定义、Lapis 模板/样式、媒体去重
/// 报告、AnkiConnect HTTP 服务与 AnkiConnect 制卡仓库。无头服务端（`packages/fushi_server`，`dart compile exe`）
/// 和纯 Dart 引擎 `packages/fushi_engine` 只 import 本 barrel；任何
/// `package:flutter/...`（含 foundation）进到本闭包都会传递拖进 `dart:ui` 编不过。
///
/// 重文件（`ankidroid/anki_repository.dart`、SharedPreferences 设置存储、AnkiConnect 安装 /
/// 启动等：shared_preferences、flutter services、foundation）只从 `fushi_anki.dart` 导出。
library fushi_anki_core;

export 'src/anki_compact_glossaries.dart';
export 'src/anki_context_slots.dart';
export 'src/anki_glossary_css.dart';
export 'src/anki_media_dedup.dart';
export 'src/anki_models.dart';
export 'src/anki_note_handle.dart';
export 'src/anki_note_composer.dart';
export 'src/anki_media_naming.dart';
export 'src/anki_local_media.dart';
export 'src/anki_note_type_definition.dart';
export 'src/anki_remote_media_http.dart';
export 'src/anki_synchronized_clip_template.dart';
export 'src/anki_template_render.dart';
export 'src/anki_type_answer.dart';
export 'src/card_source_link.dart';
export 'src/card_type.dart';
export 'src/fushi_card_blocks.dart';
export 'src/fushi_card_fields.dart';
export 'src/fushi_field_role.dart';
export 'src/fushi_card_preset.dart';
export 'src/fushi_card_note_type.dart';
export 'src/anki_settings_store.dart';
export 'src/ankiconnect/anki_desktop_foreground.dart';
export 'src/ankiconnect/ankiconnect_repository.dart';
export 'src/ankiconnect/ankiconnect_service.dart';
export 'src/base_anki_repository.dart';
export 'src/frequency_rank_field.dart';
export 'src/lapis_blocks.dart';
export 'src/lapis_note_type.dart';
export 'src/lapis_preset.dart';
export 'src/new_card_reposition_target.dart';
export 'src/note_type_preset.dart';
export 'src/senren_preset.dart';
export 'src/note_type_default_mappings.dart';
export 'src/lapis_style_preview.dart';
export 'src/lapis_styling.dart';
export 'src/lapis_template_preview.dart';
export 'src/main_definition_swap.dart';
export 'src/mined_field_preview.dart';
export 'src/mined_note_meta.dart';
export 'src/mined_note_overwrite.dart';
export 'src/mining_field_mappings.dart';
export 'src/mining_request_overrides.dart';

export 'src/anki_video_template.dart';
