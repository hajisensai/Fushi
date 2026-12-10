#ifndef RUNNER_NATIVE_WINDOW_MENU_POLICY_H_
#define RUNNER_NATIVE_WINDOW_MENU_POLICY_H_

#include <windows.h>

// BUG-6032 — the main window never opens the Win32 window menu (the classic
// "Restore / Move / Size / Minimize / Maximize / Close" popup).
//
// The native caption is hidden (window_manager TitleBarStyle.hidden) and the
// Flutter title bar draws its own window controls, so the window menu is a
// stray piece of chrome from a different UI. It still opens because the
// window keeps WS_SYSMENU (WS_OVERLAPPEDWINDOW, needed for Alt+F4, the
// taskbar and Snap) and DefWindowProc turns several inputs into it:
//
//   - keyboard: a key event the Flutter framework leaves unhandled is
//     re-dispatched to DefWindowProc. An Alt tap (WM_SYSKEYUP VK_MENU), F10,
//     Alt+Space and Alt+<letter> (WM_SYSCHAR) all become
//     WM_SYSCOMMAND SC_KEYMENU, sent to the top-level window even when the
//     Flutter child HWND had the focus. An Alt tap enters the menu loop
//     without showing anything; the next Space / Enter / Down — e.g. Space to
//     reveal an SRS answer — then pops the menu at the window's top-left
//     corner, and the key never reaches Flutter;
//   - mouse: SC_MOUSEMENU (a click on the system-menu icon area) and the
//     top-level's WM_CONTEXTMENU, which DefWindowProc answers with the window
//     menu when the point hit-tests as caption / system-menu area (right-click
//     on HTMAXBUTTON, which CaptionSnapButton answers, and the Flutter view's
//     unhandled WM_CONTEXTMENU bubbling up from the child).
//
// The top-level has no other use for these messages: SC_KEYMENU / SC_MOUSEMENU
// only drive the menu loop (there is no menu bar), and a top-level window's
// DefWindowProc does nothing for WM_CONTEXTMENU except open the window menu.
// Commands the menu used to offer stay reachable through their own paths:
// Alt+F4 is SC_CLOSE straight from WM_SYSKEYDOWN, minimize / maximize /
// restore are the app-drawn caption buttons, Win+arrows and Snap Layouts.
//
// Single implementation: every top-level window with WS_SYSMENU routes its
// messages through this before any plugin or DefWindowProc
// (Win32Window::WndProc). tests/native_window_menu_policy_test.cpp pins the
// decision table and fails when another runner window gains a system-menu
// style without going through Win32Window.
inline bool OpensNativeWindowMenu(UINT message, WPARAM wparam) {
  if (message == WM_SYSCOMMAND) {
    // The low four bits of a WM_SYSCOMMAND wparam are used internally.
    const WPARAM command = wparam & 0xFFF0;
    return command == SC_KEYMENU || command == SC_MOUSEMENU;
  }
  return message == WM_CONTEXTMENU;
}

#endif  // RUNNER_NATIVE_WINDOW_MENU_POLICY_H_
