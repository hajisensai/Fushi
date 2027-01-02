#!/usr/bin/env python3
"""Real-engine probe for issue #6351: is a page blurred where a scroll stops?

Scrolls a page in WebKitGTK by fractional amounts, reads the pixels off the
screen and compares them with the page at a whole-pixel position, without and
with the script of scroll_rest_alignment_js.h. "blur" is the share of the
sharpness across the scroll direction that is missing.

Linux only; needs WebKitGTK 4.1 with its GObject introspection, python3-gi and
Xvfb:

  LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a -s "-screen 0 620x420x24" \\
      python3 tool/reader_pitch_headless/webkitgtk_scroll_rest_probe.py

Exit code: 0 = sharp with the script, 1 = still blurred, 77 = this WebKit does
not blur without it either (once that holds for every WebKit we support, the
script can go).
"""
import pathlib
import sys

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
gi.require_version("WebKit2", "4.1")
from gi.repository import Gdk, GLib, Gtk, WebKit2  # noqa: E402

WIDTH, HEIGHT = 600, 400
HEADER = (
    pathlib.Path(__file__).resolve().parents[2]
    / "packages/flutter_inappwebview_linux/linux/plugin_scripts_js/scroll_rest_alignment_js.h"
)
LINES = "".join(f"<p>{i} 薄暗いじめじめ minimum HEEL</p>" for i in range(120))
STYLE = (
    "<!DOCTYPE html><meta charset=utf-8><style>html{background:#111;color:#ddd;scrollbar-width:none}"
    "body{margin:0;font:22px/36px serif}p{margin:0;white-space:nowrap}</style>"
)
VERTICAL = "<style>html{overflow-y:hidden}body{height:100vh;writing-mode:vertical-rl}</style>"
# name -> (page, scrolled object, axis of the scroll)
PAGES = {
    "horizontal document": (STYLE + LINES, "window", "top"),
    "vertical document": (STYLE + VERTICAL + LINES, "window", "left"),
    "element": (
        STYLE + f"<div id=s style='height:400px;overflow:auto;scrollbar-width:none'>{LINES}</div>",
        "document.getElementById('s')",
        "top",
    ),
}


def spin(ms):
    loop = GLib.MainLoop()
    GLib.timeout_add(ms, loop.quit)
    loop.run()


class Page:
    def __init__(self, html, script):
        content = WebKit2.UserContentManager()
        if script:
            content.add_script(
                WebKit2.UserScript.new(
                    script,
                    WebKit2.UserContentInjectedFrames.ALL_FRAMES,
                    WebKit2.UserScriptInjectionTime.START,
                    None,
                    None,
                )
            )
        self.view = WebKit2.WebView.new_with_user_content_manager(content)
        self.view.get_settings().set_hardware_acceleration_policy(WebKit2.HardwareAccelerationPolicy.ALWAYS)
        self.window = Gtk.Window(type=Gtk.WindowType.POPUP)
        self.window.set_default_size(WIDTH, HEIGHT)
        self.window.add(self.view)
        self.window.show_all()
        self.view.load_html(html, "about:blank")
        spin(2500)

    def run(self, source):
        self.view.evaluate_javascript(source, -1, None, None, None, None)
        spin(900)

    def sharpness(self, axis):
        """Mean brightness step between neighbours along the scroll axis."""
        root = Gdk.get_default_root_window()
        shot = Gdk.pixbuf_get_from_window(root, 0, 0, WIDTH, HEIGHT)
        data, stride, step = shot.get_pixels(), shot.get_rowstride(), shot.get_n_channels()
        near = stride if axis == "top" else step
        total = count = 0
        for y in range(40, HEIGHT - 40):
            for x in range(40, WIDTH - 40):
                at = y * stride + x * step + 1
                total += abs(data[at] - data[at + near])
                count += 1
        return total / count

    def close(self):
        self.window.destroy()
        spin(50)


def blur(html, target, axis, script):
    page = Page(html, script)
    sign = "-" if axis == "left" else ""
    worst = 0.0
    page.run(f"{target}.scrollTo({{{axis}:{sign}36}})")
    sharp = page.sharpness(axis)
    # One line per step, so that whole-pixel stops all show the same pixels.
    for behavior in ("auto", "smooth"):
        page.run(f"{target}.scrollTo({{{axis}:{sign}36}})")
        page.run(f"{target}.scrollBy({{{axis}:{sign}36.5,behavior:'{behavior}'}})")
        worst = max(worst, 1 - page.sharpness(axis) / sharp)
    page.close()
    return worst


def main():
    script = HEADER.read_text(encoding="utf-8").split('R"JS(')[1].split(')JS"')[0]
    version = ".".join(
        str(f()) for f in (WebKit2.get_major_version, WebKit2.get_minor_version, WebKit2.get_micro_version)
    )
    print(f"WebKitGTK {version}")
    blurred_before = blurred_after = False
    for name, (html, target, axis) in PAGES.items():
        before, after = blur(html, target, axis, None), blur(html, target, axis, script)
        print(f"{name:20} blur without script {before:6.1%}   with script {after:6.1%}")
        blurred_before |= before > 0.06
        blurred_after |= after > 0.06
    if blurred_after:
        return 1
    return 0 if blurred_before else 77


if __name__ == "__main__":
    sys.exit(main())
