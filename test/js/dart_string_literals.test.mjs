import { test } from "node:test";
import assert from "node:assert/strict";
import { DartLibraryIndex, tokenizeDart } from "./dart_string_literals.mjs";

test("identifier offsets and longest punctuation survive nested interpolation", () => {
  const src = "a$1 ... b..x >>= name_2 >>>= id ??= '$a ${inner?.v}'";
  for (let pass = 0; pass < 2; pass++) {
    const tokens = tokenizeDart(src);
    assert.deepEqual(tokens.slice(0, -1).map(t => src.slice(t.start, t.end)),
      ["a$1", "...", "b", "..", "x", ">>=", "name_2", ">>>=", "id", "??="]);
    const inner = tokens.at(-1).parts.find(p => p.expr?.[0]?.value === "inner");
    assert.deepEqual(inner.expr.map(t => t.value), ["inner", "?.", "v"]);
  }
});

test("library bindings keep name, prefix, value and collection lookups distinct", () => {
  const sources = {
    "main.dart": "import 'one.dart' as a; import 'two.dart' as b; const label = 'local';",
    "one.dart": "const label = 'first'; const items = ['a', 'b'];",
    "two.dart": "const label = 'second'; const items = {'key': 'c'};",
  };
  const index = new DartLibraryIndex(Object.keys(sources), p => sources[p], "fushi");
  const resolve = index.resolverOfLibrary("main.dart");
  for (let pass = 0; pass < 2; pass++) {
    assert.deepEqual(resolve("items"), []);
    assert.equal(resolve.defined("items"), false);
    assert.deepEqual(resolve.lists("items"), []);
    assert.deepEqual(resolve.maps("items"), []);
    assert.deepEqual(resolve.maps("a.items"), []);
    assert.deepEqual(resolve.lists("b.items"), []);
    assert.deepEqual(resolve.lists("a.items")[0].elements, [["a"], ["b"]]);
    assert.deepEqual(resolve.maps("b.items")[0].elements, [["c"]]);
    assert.deepEqual(resolve("label"), ["local"]);
    assert.deepEqual(resolve("a.label"), ["first"]);
    assert.deepEqual(resolve("b.label"), ["second"]);
    assert.deepEqual(index.resolverOfLibrary("one.dart")("label"), ["first"]);
  }
});
