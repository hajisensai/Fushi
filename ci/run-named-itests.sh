#!/usr/bin/env bash
# 在 CI runner 上跑点名的真 app 集成测试（build-multiplatform.yml 手动触发的 itests 输入）。
#
#   ITESTS="a_test.dart b_itest.dart" bash ci/run-named-itests.sh <windows|android>
#
# 名字来自手动触发的输入：只经环境变量进来，逐个校验成 fushi/integration_test/ 下现存的文件名，
# 不拼进任何命令串。每个文件各跑一次，全跑完再给总结局；日志在 .codex-test/named-itests/。
set -euo pipefail

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../tool/heavy_enter.sh"

platform="${1:?usage: run-named-itests.sh <windows|android>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
case "$platform" in windows | android) ;; *)
  echo "::error::unsupported platform: $platform"
  exit 64
  ;;
esac

read -r -a names <<< "${ITESTS:-}"
if [ "${#names[@]}" -eq 0 ]; then
  echo "::error::ITESTS is empty"
  exit 64
fi
for name in "${names[@]}"; do
  if [[ ! "$name" =~ ^[a-z0-9_]+\.dart$ ]] || [ ! -f "$root/fushi/integration_test/$name" ]; then
    echo "::error::not a file name under fushi/integration_test/: $(printf '%q' "$name")"
    exit 64
  fi
done

# shellcheck source=/dev/null
. "$root/tool/flutter_sdk_env.sh"
fushi_use_sdk_entry "$root"

logs="$root/.codex-test/named-itests"
mkdir -p "$logs"
cd "$root/fushi"
failed=()
for name in "${names[@]}"; do
  target="integration_test/$name"
  log="$logs/$platform-${name%.dart}.log"
  echo "::group::$platform $target"
  code=0
  if [ "$platform" = windows ]; then
    # runner 上没有人在用桌面：窗口放在屏上（-Visible），视频与 WebView 才有真实合成。
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File tool/run_windows_itest.ps1 \
      -Visible -EvidenceRoot "$(cygpath -w "$logs/$platform-${name%.dart}")" "$target" 2>&1 | tee "$log" || code=$?
    # app 的输出只落在证据目录的 command.log（stdout.log 收尾时并进去再删）：场景结果打进 job 日志，红了再带上末尾一段。
    while IFS= read -r -d '' out; do
      grep -aE '\[scenario\]|\[PopupWebView\].*(Error|failed)' "$out" || true
      if [ "$code" -ne 0 ]; then tail -n 400 "$out"; fi
    done < <(find "$logs/$platform-${name%.dart}" -name command.log -print0)
  else
    heavy_run flutter drive --no-pub --driver=test_driver/integration_test.dart --target="$target" 2>&1 | tee "$log" || code=$?
  fi
  echo "::endgroup::"
  echo "[named-itest] $platform $name exit=$code"
  if [ "$code" -ne 0 ]; then failed+=("$name"); fi
done
if [ "${#failed[@]}" -gt 0 ]; then
  echo "::error::failed on $platform: ${failed[*]}"
  exit 1
fi
echo "[named-itest] all ${#names[@]} passed on $platform"
