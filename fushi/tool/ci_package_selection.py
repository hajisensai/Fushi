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


if __name__ == "__main__":
    try:
        graph = json.loads(Path(".dart_tool/package_graph.json").read_text("utf8"))
        print(runnable(select(graph, set(sys.argv[1].split())), set(sys.argv[2].split())))
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        print(f"Package graph unavailable, testing all packages: {error}", file=sys.stderr)
        print("*")
