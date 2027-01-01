## BUG-7054 · 制卡重放页、texthooker、卡片浏览预览里查词时按返回，直接离开页面
- **报告**：2027-01-01（开发者复核登记，反馈 xUdDPkrFbX）
- **真实性**：✅ 真 bug，但清单与反馈不全一样。查词弹窗挂在根 Overlay、不是路由，宿主页不拦返回就会连页带弹窗退出。没拦的是 `web_video_fushi_page.dart`（在线视频的网页播放 / 制卡重放页）、`texthooker_page.dart`、以及只挂 `SrsCardLookupHost` 的卡片浏览预览与详情；复习答题页原来已经拦了（反馈 wJmcCQBVn1），播放器主页面、手机遥控、查词 tab、app 内浏览器也各有返回阶梯
- **[x] ① 已修复** — 新增 `fushi/lib/src/lookup/lookup_popup_pop_scope.dart`，弹窗（含搜索期占位）开着时返回先关一层；上述宿主都接它，卡面查词由宿主 `SrsCardLookupHost` 统一拦，复习页自己那份删掉
- **[x] ② 已加自动化测试** — `fushi/test/lookup/lookup_popup_pop_scope_test.dart`、`fushi/test/srs/srs_card_lookup_test.dart`、`fushi/test/pages/texthooker_page_test.dart`，守卫 `fushi/test/lookup/lookup_popup_back_guard_test.dart`（新宿主不接就红）
- **备注**：网页播放页要真 WebView2 才起得来，只有守卫覆盖，没有在真机上复测
