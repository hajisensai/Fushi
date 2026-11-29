import 'package:fushi_lints/src/rules/host_assembly_shape.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<HostAssemblyShapeTest>(HostAssemblyShapeTest.new, <
    String,
    RuleCase<HostAssemblyShapeTest>
  >{
    'compliant_assembly_clean': (HostAssemblyShapeTest t) async {
      await t.assertNoDiagnostics('''
import 'package:fushi_engine/foundation/host_slot.dart';

@hostAssembly
final class Good {
  Good({required this.a, required String Function() b}) : _b = b;
  Good.production() : a = const HostNotApplicable<int>('x'), _b = _none;
  final HostSlot<int> a;
  final String? Function() _b;
  late final Object module = Object();
  Object? _private;
  int _count = 0;
  bool get ready => _private != null && _count > 0 && _b() != null;
  void bump() => _count++;
  static String? _none() => null;
  static int? sharedCounter;
}

final class HostSlotEntry {
  const HostSlotEntry(this.name);
  final String name;
}
''');
    },
    'optional_and_nullable_parameter_reported':
        (HostAssemblyShapeTest t) async {
          const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart';

@hostAssembly
final class Bad {
  Bad({required this.a, this.sneakyHook});
  final HostSlot<int> a;
  final Future<void> Function()? sneakyHook;
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'this.sneakyHook'),
            t.lintAt(src, 'this.sneakyHook'),
            t.lintAt(src, 'sneakyHook', occurrence: 1),
          ]);
        },
    'wrapped_nullable_field_via_this_parameter_reported':
        (HostAssemblyShapeTest t) async {
          // 变异实测里正则守卫漏掉的那一种：dart format 把长函数类型折成两行。
          const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart';

@hostAssembly
final class Bad {
  Bad({required this.a, required this.sneakyHook});
  final HostSlot<int> a;
  final Future<Map<String, Object>> Function(String first, String second)?
  sneakyHook;
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'required this.sneakyHook'),
            t.lintAt(src, 'sneakyHook', occurrence: 1),
          ]);
        },
    'default_factory_setter_mutable_field_reported':
        (HostAssemblyShapeTest t) async {
          const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart';

@hostAssembly
final class Bad {
  Bad({required this.a, int c = 1, required this.hook}) : _c = c;
  factory Bad.partial() => Bad(a: const HostNotApplicable<int>('x'), hook: Object());
  final HostSlot<int> a;
  final int _c;
  Object hook;
  set a2(int v) {}
  int get c => _c;
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'int c = 1'),
            t.lintAt(src, 'int c = 1'),
            t.lintAt(
              src,
              "factory Bad.partial() => Bad(a: const HostNotApplicable<int>('x'), hook: Object());",
            ),
            t.lintAt(src, 'hook', occurrence: 2),
            t.lintAt(src, 'set a2(int v) {}'),
          ]);
        },
    'optional_positional_parameter_reported': (HostAssemblyShapeTest t) async {
      const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart';

@hostAssembly
final class Bad {
  Bad(this.a, [this.b = 0]);
  final HostSlot<int> a;
  final int b;
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'this.b = 0'),
        t.lintAt(src, 'this.b = 0'),
      ]);
    },
    'super_parameter_type_is_resolved': (HostAssemblyShapeTest t) async {
      const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart';

class Base {
  Base({required this.hook});
  final Object? hook;
}

@hostAssembly
final class Bad extends Base {
  Bad({required super.hook});
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'required super.hook'),
      ]);
    },
    'aliased_import_marker_still_counts': (HostAssemblyShapeTest t) async {
      const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart' as hs;

@hs.hostAssembly
final class Bad {
  Bad({this.hookA});
  final int? hookA;
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'this.hookA'),
        t.lintAt(src, 'this.hookA'),
        t.lintAt(src, 'hookA', occurrence: 1),
      ]);
    },
    'same_named_marker_elsewhere_ignored': (HostAssemblyShapeTest t) async {
      await t.assertNoDiagnostics('''
final class HostAssemblyShape {
  const HostAssemblyShape();
}

const HostAssemblyShape hostAssembly = HostAssemblyShape();

@hostAssembly
final class NotAnAssembly {
  NotAnAssembly({this.a});
  final int? a;
}
''');
    },
    'unmarked_class_taking_hostSlot_reported': (HostAssemblyShapeTest t) async {
      const String src = '''
import 'package:fushi_engine/foundation/host_slot.dart';

final class Sneaky {
  Sneaky({required this.slot, this.extra});
  final HostSlot<int> slot;
  final Object? extra;
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'Sneaky', occurrence: 0),
      ]);
    },
    'testDirectory_notInScope': (HostAssemblyShapeTest t) async {
      final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_engine/foundation/host_slot.dart';

@hostAssembly
final class Fixture {
  Fixture({this.a});
  final int? a;
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
  });
}

const String _hostSlot = '''
const HostAssemblyShape hostAssembly = HostAssemblyShape();

final class HostAssemblyShape {
  const HostAssemblyShape();
}

sealed class HostSlot<T extends Object> {
  const HostSlot();
}

final class HostProvided<T extends Object> extends HostSlot<T> {
  const HostProvided(this.value);
  final T value;
}

final class HostNotApplicable<T extends Object> extends HostSlot<T> {
  const HostNotApplicable(this.reason);
  final String reason;
}
''';

class HostAssemblyShapeTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = HostAssemblyShape();
    newPackage('fushi_engine')
        .addFile('lib/foundation/host_slot.dart', _hostSlot);
    super.setUp();
  }
}
