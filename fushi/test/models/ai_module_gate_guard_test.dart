// tests-for-changes: fushi/lib/**
// AI 功能模块（ModuleId.ai）的入口守卫：每个 AI 入口在渲染前都经过唯一 UI 判据
// `isAiModuleEnabled`，运行时由 `PreferencesRepository.aiFeatureAssignments` 兜底。
//
// 入口散在十几个文件里，新加一处「让 AI 帮忙」很容易忘了接模块门——编译不报、测试
// 不红，只是用户关了 AI 还看得见按钮。所以这里**反向枚举**：扫 lib/ 找出每一处
// AI 入口的构造 / 接线点，要求它在同一个文件里经过判据；不是手抄一份文件名单。
import 'package:analyzer/dart/ast/ast.dart'
    show
        CollectionElement,
        Comment,
        CompilationUnit,
        ConditionalExpression,
        Expression,
        IfElement,
        InstanceCreationExpression,
        MethodInvocation,
        ParenthesizedExpression,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier;
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

bool _isAiGateCall(Expression expr) =>
    expr is MethodInvocation && expr.methodName.name == 'isAiModuleEnabled';

bool _isGatedByAiModule(Expression expr) => switch (expr) {
  MethodInvocation() => _isAiGateCall(expr),
  ConditionalExpression(:final Expression condition) => _isAiGateCall(
    condition,
  ),
  ParenthesizedExpression(:final Expression expression) => _isGatedByAiModule(
    expression,
  ),
  _ => false,
};

bool _isWidgetPassThrough(Expression expr) => switch (expr) {
  PrefixedIdentifier(:final SimpleIdentifier prefix) => prefix.name == 'widget',
  PropertyAccess() => switch (receiverOf(expr)) {
    SimpleIdentifier(name: 'widget') => true,
    _ => false,
  },
  _ => false,
};

bool _isBatchOrIconButton(CollectionElement element) => switch (element) {
  MethodInvocation(:final SimpleIdentifier methodName) =>
    isBareCall(element) &&
        (methodName.name == 'FushiIconButton' ||
            methodName.name == 'BatchAction'),
  InstanceCreationExpression() =>
    constructedNameOf(element).type == 'FushiIconButton' ||
        constructedNameOf(element).type == 'BatchAction',
  _ => false,
};

int _countI18nAccess(CompilationUnit unit, String key) {
  int count = 0;
  for (final PrefixedIdentifier p in nodesOf<PrefixedIdentifier>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    if (p.prefix.name == 't' && p.identifier.name == key) count++;
  }
  for (final PropertyAccess p in nodesOf<PropertyAccess>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    final Expression? recv = receiverOf(p);
    if (recv is SimpleIdentifier &&
        recv.name == 't' &&
        p.propertyName.name == key) {
      count++;
    }
  }
  return count;
}

/// 一类 AI 入口：[countSites] 查到的每一处接线都要有一处 [countGates] 与之对应。
class _EntrySite {
  const _EntrySite({
    required this.name,
    required this.preFilter,
    required this.gateDescription,
    required this.countSites,
    required this.countGates,
    this.definitionFile,
  });

  final String name;
  final String preFilter;
  final String gateDescription;
  final int Function(CompilationUnit unit) countSites;
  final int Function(CompilationUnit unit) countGates;

  /// 入口自己的定义文件（声明处不是接线点，跳过）。
  final String? definitionFile;
}

final List<_EntrySite> _sites = <_EntrySite>[
  _EntrySite(
    name: 'galgame 文本处理编辑器的「让 AI 帮忙」',
    preFilter: 'GalTextProcessEditorPage',
    gateDescription: 'aiEnabled: isAiModuleEnabled(...)',
    countSites: (CompilationUnit unit) =>
        callsNamed(unit, 'GalTextProcessEditorPage').length,
    countGates: (CompilationUnit unit) =>
        namedArgumentNodes(unit, 'aiEnabled').where(_isGatedByAiModule).length,
    definitionFile: 'gal_text_process_editor_page.dart',
  ),
  _EntrySite(
    name: 'Lapis 样式编辑器的「让 AI 帮忙」',
    preFilter: 'LapisStyleEditorPage',
    gateDescription: 'aiEnabled: isAiModuleEnabled(...)',
    countSites: (CompilationUnit unit) =>
        callsNamed(unit, 'LapisStyleEditorPage').length,
    countGates: (CompilationUnit unit) =>
        namedArgumentNodes(unit, 'aiEnabled').where(_isGatedByAiModule).length,
    definitionFile: 'lapis_style_editor_page.dart',
  ),
  _EntrySite(
    name: '刮削任务面板的「AI 识别」',
    preFilter: 'showVideoSourceScrapeTaskPanel',
    gateDescription: 'showAiIdentify: isAiModuleEnabled(...)',
    countSites: (CompilationUnit unit) =>
        callsNamed(unit, 'showVideoSourceScrapeTaskPanel').length,
    countGates: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'showAiIdentify',
    ).where(_isGatedByAiModule).length,
    definitionFile: 'video_source_scrape_dialog.dart',
  ),
  _EntrySite(
    name: '待确认身份弹窗的「让 AI 重试」（书 / 漫画、游戏）',
    preFilter: 'retryWithAi',
    gateDescription: 'retryWithAi: isAiModuleEnabled(...)',
    countSites: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'retryWithAi',
    ).where((Expression e) => !_isWidgetPassThrough(e)).length,
    countGates: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'retryWithAi',
    ).where(_isGatedByAiModule).length,
    definitionFile: 'pending_identity_widgets.dart',
  ),
  _EntrySite(
    name: '合集详情页排序菜单的「AI 排序」',
    preFilter: 'collectionAiSettings',
    gateDescription: 'collectionAiSettings: isAiModuleEnabled(...)',
    // 透传（`widget.collectionAiSettings`）不是新入口，只认真正求值的接线点。
    countSites: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'collectionAiSettings',
    ).where((Expression e) => !_isWidgetPassThrough(e)).length,
    countGates: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'collectionAiSettings',
    ).where(_isGatedByAiModule).length,
  ),
  _EntrySite(
    name: '库页顶栏的「AI 整理」',
    preFilter: 'onAiOrganize',
    gateDescription: 'onAiOrganize: isAiModuleEnabled(...)',
    countSites: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'onAiOrganize',
    ).where((Expression e) => !_isWidgetPassThrough(e)).length,
    countGates: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'onAiOrganize',
    ).where(_isGatedByAiModule).length,
  ),
  _EntrySite(
    name: '库页多选的「AI 整理所选」',
    preFilter: 'library_organize_selection_action',
    gateDescription: 'if (isAiModuleEnabled(...)) FushiIconButton/BatchAction',
    countSites: (CompilationUnit unit) =>
        _countI18nAccess(unit, 'library_organize_selection_action'),
    // 多选动作栏从逐个 FushiIconButton 收成 BatchAction 列表（视频页）后两种写法都认；
    // 门必须直接包住带这个 label 的那一项。
    countGates: (CompilationUnit unit) => nodesOf<IfElement>(unit)
        .where(
          (IfElement el) =>
              _isAiGateCall(el.expression) &&
              _isBatchOrIconButton(el.thenElement),
        )
        .length,
  ),
  _EntrySite(
    name: '漫画 OCR 的 AI 档位面板',
    preFilter: 'aiModeGetter',
    gateDescription: 'aiModeGetter: isAiModuleEnabled(...)',
    countSites: (CompilationUnit unit) =>
        namedArgumentNodes(unit, 'aiModeGetter').length,
    countGates: (CompilationUnit unit) => namedArgumentNodes(
      unit,
      'aiModeGetter',
    ).where(_isGatedByAiModule).length,
    definitionFile: 'manga_ocr_settings_section.dart',
  ),
];

/// 自己判门（不经调用方传参）的入口文件：文件里必须出现判据。
const Map<String, String> _selfGatedFiles = <String, String>{
  'lib/src/pages/implementations/custom_theme_page.dart': '自定义主题的 AI 卡',
  'lib/src/pages/implementations/dictionary_settings_dialog_page.dart':
      '词典样式编辑器的「让 AI 帮忙」',
  'lib/src/pages/implementations/discovery_ai_acquire_action.dart':
      '发现页的「AI 下载」（小说 / 漫画 / 游戏）',
  'lib/src/pages/implementations/home_page.dart': '视频发现的「AI 下视频」',
  'lib/src/pages/implementations/srs/srs_field_ai_action.dart':
      '复习卡片字段旁的 AI 键（笔记编辑页 / 浏览检查器）',
};

void main() {
  final List<SourceFile> libFiles = dartSourcesUnder('lib');

  for (final _EntrySite entry in _sites) {
    test('${entry.name}：每处接线都经过 isAiModuleEnabled', () {
      int sites = 0;
      for (final SourceFile file in libFiles) {
        final String path = file.path;
        if (entry.definitionFile != null &&
            path.endsWith('/${entry.definitionFile}')) {
          continue;
        }
        if (!file.text.contains(entry.preFilter)) continue;
        final CompilationUnit unit = file.unit;
        final int found = entry.countSites(unit);
        if (found == 0) continue;
        sites += found;
        expect(
          entry.countGates(unit),
          greaterThanOrEqualTo(found),
          reason:
              '$path 里有 $found 处 ${entry.name} 接线，'
              '但没有都按 ${entry.gateDescription} 接 AI 模块门',
        );
      }
      expect(sites, greaterThan(0), reason: '一处接线都没扫到 = 守卫空转（入口改名了？）');
    });
  }

  test('自己判门的 AI 入口文件都调用 isAiModuleEnabled', () {
    _selfGatedFiles.forEach((String path, String name) {
      expect(
        callsNamed(DartSource.file(path).unit, 'isAiModuleEnabled'),
        isNotEmpty,
        reason: '$name（$path）没有经过 AI 模块判据',
      );
    });
  });

  test('「设置 › AI」归 AI 模块，判据只写在 module_registry 一处', () {
    final DartSource registry = DartSource.file(
      'lib/src/models/module_registry.dart',
    );
    expect(
      registry.code(registry.unit),
      matches(RegExp(r'SettingsDestinationId\.ai\s*=>\s*ModuleId\.ai,')),
    );
    expect(
      registry.declarationCode('isAiModuleEnabled'),
      contains('bool isAiModuleEnabled(ModuleVisibility visibility) =>'),
    );
  });

  test('运行时兜底：生效指派在 AI 模块关闭时投影成空', () {
    final DartSource prefs = DartSource.file(
      'lib/src/models/preferences_repository.dart',
    );
    expect(
      prefs.declarationCode('aiFeatureAssignments', kind: DeclKind.getter),
      contains(
        'AiFeatureAssignments get aiFeatureAssignments => '
        'moduleEnabled(ModuleId.ai)',
      ),
    );
    // 设置页编辑必须读真实存的指派，否则模块关着时保存会清空用户配置。
    final DartSource section = DartSource.file(
      'lib/src/pages/implementations/ai_provider_settings_section.dart',
    );
    expect(
      section.code(section.unit),
      contains('prefsRepo.storedAiFeatureAssignments'),
    );
  });
}
