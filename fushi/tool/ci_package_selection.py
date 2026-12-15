"""Print a conservative package-test selection, or * for the full suite."""
import json
import sys
from pathlib import Path


def select(graph, changed):
    roots = set(graph["roots"])
    packages = {pkg["name"]: pkg for pkg in graph["packages"]}
    # Standalone tools, renamed directories and incomplete graphs need the
    # whole suite. Never infer dependencies from the spelling of a path.
    if not changed or not changed <= roots or not roots <= packages.keys():
        return "*"
    affected = set(changed)
    while True:
        before = len(affected)
        for name, pkg in packages.items():
            deps = set(pkg["dependencies"]) | set(pkg.get("devDependencies", []))
            if not deps <= packages.keys():
                return "*"
            if affected & deps:
                affected.add(name)
        if len(affected) == before:
            break
    return " ".join(sorted(roots & affected))


def runnable(selection, skipped):
    selected = set(selection.split()) - skipped
    # New, untestable or differently named directories must not produce a
    # successful zero-test run. Leave enumeration to the full runner.
    if not any((Path("packages") / name / "test").is_dir() for name in selected):
        return "*"
    return selection


def file_readers(package, changed):
    """Find cross-package guard and fixture inputs absent from pub's graph.

    Unlike an import edge, a file read affects the reading tests, not every
    consumer of their library. Keep aggregate directory scans as well as
    literal sibling names. If a shared helper reads the input, run the package.
    """
    readers = []
    for source in sorted((package / "test").rglob("*.dart")):
        body = source.read_text(encoding="utf-8")
        workspace_scan = any(marker in body for marker in (
            "'packages'", '"packages"', "packages/*", "packages/$", "../$",
            "Directory('..')", 'Directory("..")', ".parent.list", "ls-files",
        ))
        if not workspace_scan and not any(name in body for name in changed):
            continue
        path = source.relative_to(package).as_posix()
        if not path.endswith("_test.dart") or "\n" in path or "\r" in path:
            return "*"
        readers.append(path)
    return "\n".join(readers)


if __name__ == "__main__":
    try:
        if sys.argv[1] == "--readers":
            print(file_readers(Path(sys.argv[2]), set(sys.argv[3].split())))
            sys.exit(0)
        graph = json.loads(Path(".dart_tool/package_graph.json").read_text("utf8"))
        print(runnable(select(graph, set(sys.argv[1].split())), set(sys.argv[2].split())))
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        print(f"Selection input unavailable, falling back to full tests: {error}", file=sys.stderr)
        print("*")
