; fushi/windows/installer/fushi.iss
; 由 CI 用 ISCC 编译；AppVersion / SourceDir / OutputDir 由命令行 /D 传入。
; Fushi 改名（Phase 3）：AppId GUID 不变 => 对旧 Hibiki 安装做覆盖升级；
; 升级路径上的旧名残留（hibiki.exe / 快捷方式 / 注册表 ProgID）在本脚本内清理。
#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\build\installer"
#endif
; 资源管理器封面缩略图处理器（native/fushi_shell_thumbs）的 CLSID。必须与
; native/fushi_shell_thumbs/src/lib.rs 的 THUMBNAIL_PROVIDER_CLSID 逐字一致
; （守卫：native/fushi_shell_thumbs/tests/registration_contract.rs）。开头的 {{ 是 Inno 的花括号转义。
#define FushiThumbClsid "{{7CEC7E60-07B9-4389-BFC1-7B83D334456E}"
; IThumbnailProvider 的 shellex 槽位（Windows SDK：shobjidl_core.h）。
#define ThumbnailShellExKey "ShellEx\{{e357fccd-a995-4576-b01f-234630154e96}"

[Setup]
AppId={{8F2C1A3E-7B4D-4E9A-9C21-0A1B2C3D4E5F}}
AppName=Fushi
AppVersion={#AppVersion}
AppPublisher=Fushi
DefaultDirName={localappdata}\Fushi
DefaultGroupName=Fushi
DisableProgramGroupPage=yes
; Fushi 改名：Inno 默认 UsePreviousGroup=yes，升级时从卸载键里读回上一次的
; 「Inno Setup: Icon Group」（旧安装写的是 Hibiki），于是 {group} 解析成
; ...\Programs\Hibiki，新建的 Fushi 快捷方式会落进一个叫 Hibiki 的文件夹里
; （实测用户机器上 Programs\Hibiki 现在是空目录，正是这条路径的产物）。
; 关掉它，强制用 DefaultGroupName=Fushi；遗留的 Programs\Hibiki 在
; CurStepChanged/ssPostInstall 里清理（先删旧 lnk，目录空了才 RemoveDir）。
; DisableProgramGroupPage=yes 意味着用户从来无法自定义组名，所以这里不存在
; 「覆盖用户选择」的风险。
UsePreviousGroup=no
PrivilegesRequired=lowest
; BUG-6366：Inno 6.7 起 Setup 默认给自己开 RedirectionGuard（拒走非管理员建的
; junction / 符号链接），而且子进程会继承——包括 [Run] 里 postinstall 拉起的 fushi.exe
; （装完「启动 Fushi」与每次应用内更新后的重启）。官方 7.1.1 / 6.7.4 只修了「要提权的
; 安装」，PrivilegesRequired=lowest 这种不提权的仍然继承（is7-whatsnew：
; "will be addressed in a future version"）。于是被安装器拉起的 app 连同它起的
; 每个子进程都走不了用户目录里的 junction：本机 Irodori-TTS 的 `.venv`（uv 的次版本
; junction）报 `uv trampoline failed to spawn Python child process`，服务永远起不来，
; 而用户自己从开始菜单再开一次就好。本安装器按当前用户、不提权写自己的
; {localappdata}\Fushi，没有可被 junction 劫持去提权的边界，这项缓解对它没有保护价值，
; 只会漏进 app：关掉。新装的 Irodori 环境也不再依赖 junction（IrodoriManifest.pythonRelease）。
RedirectionGuard=no
OutputDir={#OutputDir}
OutputBaseFilename=fushi-{#AppVersion}-windows-setup
Compression=lzma2
SolidCompression=yes

; 代码签名必须由 ISCC 在**编译期**做（BUG-5515），不能只在编完后给 setup.exe 外壳补签：
; Inno 安装包运行时会把真正的安装程序解到 %TEMP%\is-*.tmp\<名字>.tmp 再启动，装完还会现生成
; {app}\unins000.exe。外壳签了、这两个没签，开着「智能应用控制」/ WDAC 的 Windows 11 会拒绝
; 启动那个 .tmp（错误 4551「应用程序控制策略已阻止此文件」），安装器一步都走不动。只有设了
; SignTool，ISCC 才会把这三样（外壳、.tmp 安装程序、卸载器）一起签上。
; release-desktop.yml 在有签名凭据时传 /DFushiSignTool 与 /Sfushisign=<命令>；本地预览构建不传，照常出未签名包。
#ifdef FushiSignTool
SignTool=fushisign
SignedUninstaller=yes
#endif

; 安装器自己的图标 = app 图标（兔子）。不设的话是 Inno 默认的下载箭头，
; 于是「双击下载来的 setup.exe」和「桌面上的 Fushi」看着毫不相干。
; 这份 ico 由 a32b885d65 换成兔子，7 档尺寸（16~256）齐全，直接可用。
SetupIconFile=..\runner\resources\app_icon.ico
; 控制面板「应用和功能」里的图标同样取 app 自己的，不留 Inno 默认。
UninstallDisplayIcon={app}\fushi.exe

; MD3 surface tokens and DPI-specific brand artwork. Native button drawing and
; page layout live in md3_controls.iss / md3_layout.iss; older Inno keeps its UI.
#if VER >= EncodeVer(6,7,0)
WizardStyle=modern dynamic windows11 hidebevels
WizardBackColor=#FEF7FF
WizardBackColorDynamicDark=#141218
WizardImageBackColor=#FEF7FF
WizardImageBackColorDynamicDark=#141218
; 页眉标记是带 alpha 的 PNG：底色不跟背景一致就会在页眉右上角露出一个色块。
WizardSmallImageBackColor=#FEF7FF
WizardSmallImageBackColorDynamicDark=#141218
WizardImageAlphaFormat=defined
WizardImageFile=assets\wizard_hero_164x314.png,assets\wizard_hero_192x386.png,assets\wizard_hero_246x492.png,assets\wizard_hero_328x628.png
WizardImageFileDynamicDark=assets\wizard_hero_dark_164x314.png,assets\wizard_hero_dark_192x386.png,assets\wizard_hero_dark_246x492.png,assets\wizard_hero_dark_328x628.png
WizardSmallImageFile=assets\wizard_mark_55.png,assets\wizard_mark_64.png,assets\wizard_mark_83.png,assets\wizard_mark_110.png,assets\wizard_mark_138.png
WizardSmallImageFileDynamicDark=assets\wizard_mark_dark_55.png,assets\wizard_mark_dark_64.png,assets\wizard_mark_dark_83.png,assets\wizard_mark_dark_110.png,assets\wizard_mark_dark_138.png
#else
WizardStyle=modern
#endif

; 语言选择（issue #2716：旧版只有简体中文，非中文系统的用户看到整屏中文）。
; - LanguageDetectionMethod=uilanguage：按 Windows **显示语言**挑 [Languages] 里的项
;   （先精确匹配 LanguageID，再按主语言匹配），不看区域格式 / 系统代码页。
; - ShowLanguageDialog=auto：匹配上就直接用、不弹框；系统语言不在列表里才弹选择框，
;   默认选中列表第一项 english——这就是「回落英文」。静默安装（应用内更新）从不弹框，
;   匹配不上时同样落到 english。
; - UsePreviousLanguage=no：Inno 默认会沿用**上一次安装记下的语言**。旧版只有
;   chinesesimplified，存量用户每次升级都会被这条记录钉回中文；关掉它，每次都跟系统语言走。
LanguageDetectionMethod=uilanguage
ShowLanguageDialog=auto
UsePreviousLanguage=no

CloseApplications=no
CloseApplicationsFilter=*.exe,*.dll
; 装 / 卸书籍关联（含封面缩略图处理器）后通知资源管理器重读关联（SHChangeNotify
; SHCNE_ASSOCCHANGED），不必重启 explorer 就能看到封面。
ChangesAssociations=yes
RestartApplications=no
; 过渡期双 mutex：老 Hibiki 实例还持有旧名互斥量时，升级安装同样要等它退出。
AppMutex=FushiSingleInstanceMutex,HibikiSingleInstanceMutex
; BUG-6965：禁止两份安装器同时写同一个 {app}（反馈 T-2jEdoSC8：两条更新链并发写目录，
; 先发链的 [Run] / EnsureAppBack 撞进后发链的 DLL 替换空窗，导致 fushi.exe 启动前
; 弹「由于找不到 fbdcdio_paranoia-2.dll」）。
; 名字与 update_launcher.cpp 的 kSetupInProgressMutex、windows_updater.dart 的
; kWindowsSetupInProgressMutex 逐字一致。刻意与 FushiInstallInProgressMutex 分离：
; 后者在 ssPostInstall 放开以便 [Run] 拉起新版，SetupMutex 持续到安装器进程退出。
SetupMutex=FushiSetupInProgressMutex

[Languages]
; 覆盖 app 的全部 17 种界面语言（fushi/i18n_src/<域>/<语言>.json），守卫
; fushi/test/build/windows_installer_languages_guard_test.dart 把两边绑在一起。
; english 必须排第一：系统语言不在列表里时 Inno 回落到第一项（见 [Setup] 的语言选择三条）。
;
; 语言文件两种来源：
; - compiler:Languages\*.isl —— Inno 官方安装包随附、与编译器同版本维护（消息键永远对得上）。
;   CI 编译机装的就是钉死 SHA-256 的 Inno 6.7.3（release-desktop.yml），本机 6.7.3 实测
;   随附 Arabic / BrazilianPortuguese / Dutch / French / German / Italian / Japanese /
;   Korean / Russian / Spanish / Thai / Turkish 等 29 个；缺文件时 ISCC 直接编译失败，
;   不会静默少一种语言。
; - languages\*.isl —— 官方安装包**不随附**的四种，入库钉版本，CI 不依赖编译机恰好装过、
;   也不在构建时联网取。来源 jrsoftware/issrc @ 88f328ecf6669ffb3d51040de9abdf29994ac22b：
;     Files/Languages/ChineseSimplified.isl     SHA-256 E0B0B350E2245F3C5E65586DFE43D574F6E7F06F2261149ABA284954B3FC9A8D
;     Files/Languages/ChineseTraditional.isl    SHA-256 031684FC769259291FD563338B5ABE20B7753C88AB5A2976B83A80788DEB8455
;     Files/Languages/Unofficial/Indonesian.isl SHA-256 06232EFFF765902DDF7BE78E39F1C5471B7E35F4C7C537DEEB76692F3B5E208D
;     Files/Languages/Unofficial/Vietnamese.isl SHA-256 1ED7F5580DF3A302A6955C72DDBFA8E3C3E24D5ED22EA85F55BAD548859B3A19
;   （哈希是上游原文件的；入库后按 .gitattributes 统一 LF，本地文件哈希会不同。）
;
; 中文两项的顺序有讲究：Inno 先按 LanguageID 精确匹配（zh-CN $0804 → 简体，zh-TW $0404
; → 繁体），匹配不上再按**主语言**（低 10 位，中文都是 $04）取列表里第一个。app 的繁体
; 是 zh-HK，香港 $0C04 / 澳门 $1404 只能走主语言匹配，所以 chinesetraditional 排在
; chinesesimplified 前面；代价是新加坡 $1004 会落到繁体（同样走主语言匹配）。
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "arabic"; MessagesFile: "compiler:Languages\Arabic.isl"
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "chinesetraditional"; MessagesFile: "languages\ChineseTraditional.isl"
Name: "chinesesimplified"; MessagesFile: "languages\ChineseSimplified.isl"
Name: "dutch"; MessagesFile: "compiler:Languages\Dutch.isl"
Name: "french"; MessagesFile: "compiler:Languages\French.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
Name: "indonesian"; MessagesFile: "languages\Indonesian.isl"
Name: "italian"; MessagesFile: "compiler:Languages\Italian.isl"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "thai"; MessagesFile: "compiler:Languages\Thai.isl"
Name: "turkish"; MessagesFile: "compiler:Languages\Turkish.isl"
Name: "vietnamese"; MessagesFile: "languages\Vietnamese.isl"

; 我们自己写的文字（改写过的向导页文案 + 全部自定义消息），按语言分好。
#include "messages.iss"

[Tasks]
; 桌面快捷方式：默认勾选（保持旧行为——首装桌面即有图标），允许用户取消。
; 配合 [Icons] 的 Check: ShouldCreateDesktopIcon，仅在快捷方式尚不存在时创建，
; 应用内静默更新（/VERYSILENT，用户看不到向导、无法取消）不会重写已存在的 .lnk，
; 桌面图标位置得以保留（BUG-1014）。
; CreateDesktopIcon / AdditionalIcons 是每个 .isl 自带的标准自定义消息，随语言切换。
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

; 可选：把 Fushi 注册为视频文件的「打开方式」候选（不抢占系统默认播放器，
; 只在资源管理器右键「打开方式」里出现 Fushi，并支持拖视频到 fushi.exe）。
Name: "videoassoc"; Description: "{cm:FushiTaskVideoAssoc}"; GroupDescription: "{cm:FushiTaskGroupFileAssoc}"
; 同上，书 / 漫画文件（扩展名与 lib/src/media/import/external_book.dart 的
; kExternalBookOpenExtensions 逐一对应，守卫 test/media/import/external_book_test.dart）。
Name: "bookassoc"; Description: "{cm:FushiTaskBookAssoc}"; GroupDescription: "{cm:FushiTaskGroupFileAssoc}"

[InstallDelete]
; BUG-1449：galgame helper 现在以**普通文件**随包发在 {app}\voice_hook\<arch>\，
; 由 install_into_bundle.ps1 在构建期解压，与本体同一次构建产出。随包 zip 归档
; （旧模型的产物）必须在升级时清掉——否则它会以「随包真相源」的身份留在磁盘上：
; 一旦用户手工删过 voice_hook\<arch>\installed.sha256（排障时的常见动作），
; GalgameHelperInstaller 就会拿这份**旧** zip 回填，把安装器刚放好的新组件覆盖成旧的，
; 直接复发 BUG-1448 的「组件比本体旧」。删的是上一版留下的归档，不碰用户数据。
Type: filesandordirs; Name: "{app}\galgame_helper"
; 归属判据：本段只放「必须在复制前删、且删了不影响可运行性」的条目。
; 上面 {app}\galgame_helper 两点都满足——新包同样往 {app} 下写 helper 组件，
; 不先删就会被旧归档回填；而它本身不是可执行入口，删早了不会让 app 打不开。
;
; 旧名二进制（hibiki.exe / hibiki_update_launcher.exe / hibiki_torrent_ffi.dll /
; hoshidicts_ffi.dll）和旧名快捷方式**不在这里**：[InstallDelete] 在复制任何新文件
; 之前执行，且 Inno 明确不会在安装失败/取消时回滚这些删除。它们又都不与新文件同名，
; 所以「复制前删」没有任何必要性，却把一次中途失败的升级从「还剩个能跑的旧版」
; 变成「一个可执行文件都没有」（实测现场：{app} 下 hibiki.exe 与 fushi.exe 双双消失，
; 只剩 unins000.exe，快捷方式全成死链接）。这些条目已下沉到 [Code] 的
; CurStepChanged / ssPostInstall，即新文件全部落地之后才执行。
;
; 3.0 及更早的安装包把 runner 的原生测试 exe（fushi_windows_*_test.exe，改名前是
; hibiki_windows_*_test.exe）当成产品装进了 {app}。它们只是构建期门禁，现已移出
; bundle（runner/CMakeLists.txt 末尾）；升级时清掉旧版留下的那批。它们不是可执行入口，
; 复制前删不影响可运行性，归属本段。
Type: files; Name: "{app}\*_windows_*_test.exe"

[Files]
; 包含 fushi_update_launcher.exe：应用内更新用它等待当前 fushi.exe 退出后再启动 Inno。
Source: "{#SourceDir}\*"; DestDir: "{app}"; Excludes: "\fushi_shell_thumbs.dll"; Flags: ignoreversion recursesubdirs createallsubdirs
; 资源管理器缩略图处理器卸载时多半正被 explorer.exe 加载着、删不掉：uninsrestartdelete 让它
; 在下次重启时删除，不在 {app} 留垃圾。（升级时的占用由 [Code] FushiSetAsideThumbnailHandler 处理。）
; 本地构建的 Release 目录可能没有它（只有 release-desktop.yml 构建并核对它在场），故 skipifsourcedoesntexist。
Source: "{#SourceDir}\fushi_shell_thumbs.dll"; DestDir: "{app}"; Flags: ignoreversion uninsrestartdelete skipifsourcedoesntexist

[Icons]
Name: "{group}\Fushi"; Filename: "{app}\fushi.exe"
; BUG-1014：只在桌面快捷方式尚不存在时创建（详见旧注释；改名后判 Fushi.lnk）。
Name: "{userdesktop}\Fushi"; Filename: "{app}\fushi.exe"; Tasks: desktopicon; Check: ShouldCreateDesktopIcon

[Registry]
; Fushi 应用 ProgId：双击/「打开方式」时以 fushi.exe "<文件>" 启动。
; "%1" 即视频绝对路径，被 runner 经 set_dart_entrypoint_arguments 传给 Dart
; main(args)（见 lib/main.dart + windows/runner/utils.cpp::GetCommandLineArguments）。
; BUG-1666：fushi:// URL 协议（Anki 卡片上的词典交叉引用 fushi://lookup?word=<词>）。
; 点击后系统以 fushi.exe "<完整URL>" 启动：冷启动走 Dart main(args)，app 已开则由
; 单实例守卫经 WM_COPYDATA 转交首实例（与外部视频同一条链路），Dart 侧
; lookupWordFromDeepLink 解析后排队显式查词。无条件注册（不挂 videoassoc 任务）。
Root: HKCU; Subkey: "Software\Classes\fushi"; ValueType: string; ValueData: "URL:Fushi Lookup"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\fushi"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\fushi\DefaultIcon"; ValueType: string; ValueData: "{app}\fushi.exe,0"
Root: HKCU; Subkey: "Software\Classes\fushi\shell\open\command"; ValueType: string; ValueData: """{app}\fushi.exe"" ""%1"""

Root: HKCU; Subkey: "Software\Classes\Fushi.Video"; ValueType: string; ValueData: "{cm:FushiProgIdVideo}"; Flags: uninsdeletekey; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Fushi.Video\DefaultIcon"; ValueType: string; ValueData: "{app}\fushi.exe,0"; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Fushi.Video\shell\open\command"; ValueType: string; ValueData: """{app}\fushi.exe"" ""%1"""; Tasks: videoassoc

; 让 fushi.exe 出现在「打开方式」应用列表，并声明它支持的视频 / 书扩展名。
; 这个键两个关联任务共用：只勾其中一个也必须注册它。
; 根键单独挂 uninsdeletekey：下面那条只删 shell\open\command 子键，SupportedTypes
; 里的扩展名值卸载后会留下（视频关联原本就有这个残留）。
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe"; ValueType: none; Flags: uninsdeletekey; Tasks: videoassoc or bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\shell\open\command"; ValueType: string; ValueData: """{app}\fushi.exe"" ""%1"""; Flags: uninsdeletekey; Tasks: videoassoc or bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".mkv"; ValueData: ""; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".mp4"; ValueData: ""; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".m4v"; ValueData: ""; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".avi"; ValueData: ""; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".webm"; ValueData: ""; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".mov"; ValueData: ""; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".ts"; ValueData: ""; Tasks: videoassoc

; 把 Fushi.Video 挂到各扩展名的 OpenWithProgids（追加候选，不改默认关联）。
Root: HKCU; Subkey: "Software\Classes\.mkv\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\.mp4\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\.m4v\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\.avi\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\.webm\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\.mov\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc
Root: HKCU; Subkey: "Software\Classes\.ts\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Video"; ValueData: ""; Flags: uninsdeletevalue; Tasks: videoassoc

; 书 / 漫画：ProgId Fushi.Book + SupportedTypes + 各扩展名 OpenWithProgids 追加候选（不改默认关联）。
Root: HKCU; Subkey: "Software\Classes\Fushi.Book"; ValueType: string; ValueData: "{cm:FushiProgIdBook}"; Flags: uninsdeletekey; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Fushi.Book\DefaultIcon"; ValueType: string; ValueData: "{app}\fushi.exe,0"; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Fushi.Book\shell\open\command"; ValueType: string; ValueData: """{app}\fushi.exe"" ""%1"""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".epub"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".mobi"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".azw"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".azw3"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".pdf"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".txt"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".cbz"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".cbr"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".cb7"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\Applications\fushi.exe\SupportedTypes"; ValueType: string; ValueName: ".mokuro"; ValueData: ""; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.epub\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.mobi\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.azw\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.azw3\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.txt\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.cbz\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.cbr\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.cb7\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc
Root: HKCU; Subkey: "Software\Classes\.mokuro\OpenWithProgids"; ValueType: string; ValueName: "Fushi.Book"; ValueData: ""; Flags: uninsdeletevalue; Tasks: bookassoc

; 资源管理器封面缩略图（拍板台 WoAtPpuvwm）：epub / cbz / cbr / cb7 / pdf 显示封面而不是
; Fushi.Book 的 exe 图标。两件（Rust，native/fushi_shell_thumbs）：
; - {app}\fushi_shell_thumbs.dll：COM 进程内服务器。本安装器按用户（HKCU）注册，而系统的缩略图
;   隔离进程（COM Surrogate）激活不到 HKCU 里的 CLSID（2026-11-16 实测 REGDB_E_CLASSNOTREG），
;   所以必须 DisableProcessIsolation=1 进 explorer.exe。它在 explorer 里**不解析任何文件**，
;   只拿路径（IInitializeWithFile）转交下面的宿主进程，限时 15 秒、限内存 1 GiB 取回像素并校验。
; - {app}\fushi_shell_thumbs_host.exe：每张缩略图一次性的宿主进程，真正解析不可信文件；
;   rar / 7z 用随包的 {app}\7za\7z.dll，pdf 用 {app}\pdfium.dll（都按绝对路径加载）。
;   坏文件崩溃 / 卡死只丢一张缩略图，拖不垮资源管理器。
;
; 全部用 HKCU64：本安装器是 32 位进程，HKCU\Software\Classes\CLSID 对 32 位进程会被重定向到
; Wow6432Node，64 位的资源管理器就找不到这个 CLSID 了。
Root: HKCU64; Subkey: "Software\Classes\CLSID\{#FushiThumbClsid}"; ValueType: string; ValueData: "Fushi cover thumbnails"; Flags: uninsdeletekey; Tasks: bookassoc
Root: HKCU64; Subkey: "Software\Classes\CLSID\{#FushiThumbClsid}"; ValueType: dword; ValueName: "DisableProcessIsolation"; ValueData: 1; Tasks: bookassoc
Root: HKCU64; Subkey: "Software\Classes\CLSID\{#FushiThumbClsid}\InprocServer32"; ValueType: string; ValueData: "{app}\fushi_shell_thumbs.dll"; Tasks: bookassoc
Root: HKCU64; Subkey: "Software\Classes\CLSID\{#FushiThumbClsid}\InprocServer32"; ValueType: string; ValueName: "ThreadingModel"; ValueData: "Apartment"; Tasks: bookassoc
; ① 挂在 Fushi.Book 自己身上：用户把某种书设成用 Fushi 打开（UserChoice = Fushi.Book）时，
;    关联数组里 ProgId 排第一，这里就是生效的那个——正是「文件显示 Fushi 图标」的场景。
Root: HKCU64; Subkey: "Software\Classes\Fushi.Book\{#ThumbnailShellExKey}"; ValueType: string; ValueData: "{#FushiThumbClsid}"; Tasks: bookassoc
; ② 兜底挂在 SystemFileAssociations\.<ext> 上：默认打开方式不是 Fushi 时也有封面。
;    只在该扩展名**还没有**别的缩略图处理器时才写（FushiThumbnailSlotFree），不抢用户装的
;    CBXShell / SumatraPDF / Acrobat 等；卸载只删我们写的这个子键。
Root: HKCU64; Subkey: "Software\Classes\SystemFileAssociations\.epub\{#ThumbnailShellExKey}"; ValueType: string; ValueData: "{#FushiThumbClsid}"; Flags: uninsdeletekey; Tasks: bookassoc; Check: FushiThumbnailSlotFree('.epub')
Root: HKCU64; Subkey: "Software\Classes\SystemFileAssociations\.cbz\{#ThumbnailShellExKey}"; ValueType: string; ValueData: "{#FushiThumbClsid}"; Flags: uninsdeletekey; Tasks: bookassoc; Check: FushiThumbnailSlotFree('.cbz')
Root: HKCU64; Subkey: "Software\Classes\SystemFileAssociations\.cbr\{#ThumbnailShellExKey}"; ValueType: string; ValueData: "{#FushiThumbClsid}"; Flags: uninsdeletekey; Tasks: bookassoc; Check: FushiThumbnailSlotFree('.cbr')
Root: HKCU64; Subkey: "Software\Classes\SystemFileAssociations\.cb7\{#ThumbnailShellExKey}"; ValueType: string; ValueData: "{#FushiThumbClsid}"; Flags: uninsdeletekey; Tasks: bookassoc; Check: FushiThumbnailSlotFree('.cb7')
Root: HKCU64; Subkey: "Software\Classes\SystemFileAssociations\.pdf\{#ThumbnailShellExKey}"; ValueType: string; ValueData: "{#FushiThumbClsid}"; Flags: uninsdeletekey; Tasks: bookassoc; Check: FushiThumbnailSlotFree('.pdf')

; ── 旧 Hibiki 注册表迁移清理（无条件执行，不挂 videoassoc：用户这次没勾关联
;    也要把指向已删除 hibiki.exe 的死键清掉，否则「打开方式」里留一个坏条目）──
Root: HKCU; Subkey: "Software\Classes\Hibiki.Video"; ValueType: none; Flags: deletekey
Root: HKCU; Subkey: "Software\Classes\Applications\hibiki.exe"; ValueType: none; Flags: deletekey
Root: HKCU; Subkey: "Software\Classes\.mkv\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Classes\.mp4\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Classes\.m4v\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Classes\.avi\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Classes\.webm\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Classes\.mov\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Classes\.ts\OpenWithProgids"; ValueType: none; ValueName: "Hibiki.Video"; Flags: deletevalue

[UninstallDelete]
; 数据存储位置引导文件（见 [Code] WriteDataRootBootstrap）。app 首启即消费并删除；
; 装完从没启动过就卸载时由这里收尾，别在安装目录留一个孤儿文件。
Type: files; Name: "{app}\data_root.bootstrap"
; 应用内更新提权安装时 Inno 日志写在安装目录（BUG-3567，见 platform_updater.dart
; windowsElevatedInstallerLogPath；前缀与 kWindowsElevatedInstallLogPrefix 一致）。
Type: files; Name: "{app}\fushi-update-install-*.log"
; 着色器程序磁盘缓存（runner main.cpp ResolveProgramBinaryCacheDirectory，安装目录
; 可写时放在 exe 旁）。纯缓存，删了下次启动重编一次即可。
Type: filesandordirs; Name: "{app}\fushi.exe.ShaderCache"
; 升级时被 explorer.exe 占着、改名挪开的旧缩略图处理器（见 [Code] FushiSetAsideThumbnailHandler）。
Type: files; Name: "{app}\fushi_shell_thumbs.dll.*.old"
; 升级时被外部进程（旧 /MD launcher、explorer）映射着、改名让路的根目录 DLL（BUG-5529，
; 见 [Code] MakeWayForLockedRootDlls）。
Type: files; Name: "{app}\*.dll.*.old"

[Run]
Filename: "{app}\fushi.exe"; Description: "{cm:LaunchProgram,Fushi}"; Flags: nowait postinstall; Check: ShouldLaunchAppAfterInstall

[Code]
// -- TODO-549: app-internal self-update "AppMutex deadlock" root-cause layer --
// Regression source: TODO-431.
//
// The old app launches the new installer; Inno does its AppMutex check early
// (CheckForMutexes; per Inno source Setup.MainFunc.pas the InitializeSetup call
// runs BEFORE the CheckForMutexes loop) and finds some running instance still
// holding the single-instance mutex, so it pops "Setup has detected that the
// app is currently running". Under /VERYSILENT + /SUPPRESSMSGBOXES that
// OK/Cancel box defaults to Cancel -> Got EAbort -> immediate exit with no
// files replaced.
//
// Inno's CloseApplications / /CLOSEAPPLICATIONS go through RestartManager (by
// file usage) and are completely independent from the AppMutex check
// (CheckForMutexes), so they cannot suppress the mutex abort. The only layer
// that runs BEFORE the AppMutex check and can own the timing is this
// InitializeSetup: it actively terminates the running app (Fushi 改名过渡期
// 新旧两个 exe 名与两个 mutex 名都要照顾) and its WebView2 child processes,
// then bounded-polls until the mutex is truly released, then returns True; by
// the time Inno runs CheckForMutexes the mutex is gone, so it passes quietly.
// The [Setup] AppMutex= (both names) is kept as a fallback.

const
  FushiAppMutexName = 'FushiSingleInstanceMutex';
  LegacyAppMutexName = 'HibikiSingleInstanceMutex';
  { BUG-4028：「正在替换安装目录」门。名字与 windows/runner/main.cpp 的
    kInstallInProgressMutex 逐字一致。 }
  FushiInstallGateMutexName = 'FushiInstallInProgressMutex';
  SyncMutexAccess = $00100000; { SYNCHRONIZE }
  MutexReleasePollAttempts = 40; { 40 * 250ms = up to ~10s waiting for the kernel to reclaim the mutex }
  MutexReleasePollIntervalMs = 250;
  GracefulCloseAttempts = 8;
  { Inno 的 Pascal Script 不预定义 INVALID_HANDLE_VALUE；THandle 是无符号 32 位，
    Win32 的 (HANDLE)-1 在这里就是 $FFFFFFFF。 }
  InvalidHandleValue = $FFFFFFFF;

{ OpenMutexW: third arg is a String; Inno (Unicode) marshals it into a
  PWideChar for the W variant. Returns THandle; non-zero = the named mutex is
  still present (the app has not actually exited yet). }
function OpenMutexW(dwDesiredAccess: Cardinal; bInheritHandle: Boolean;
  lpName: String): THandle;
  external 'OpenMutexW@kernel32.dll stdcall';

function CloseHandle(hObject: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function CreateMutexW(lpMutexAttributes: Cardinal; bInitialOwner: Boolean;
  lpName: String): THandle;
  external 'CreateMutexW@kernel32.dll stdcall';

{ BUG-4028：安装目录替换期间的「请勿启动」门。

  现场（反馈 umcyzpaebn，23025→23080）：旧实例 10:31:30.44 退出、launcher 拉起安装器，
  约 0.5 s 后一个由 explorer.exe 拉起的新 fushi.exe 落在 InitializeSetup / PrepareToInstall
  的一次性清场**之后**、复制**之前**，把 fbdaom.dll 映射进去 → DeleteFile code 5 →
  /SUPPRESSMSGBOXES 默认 Abort → 整包回滚，留下「新 exe + 旧 app.so」半更新态。
  清场是快照式的：它只能处理**当时**已存在的进程，挡不住之后启动的（用户点任务栏 /
  文件关联 / 任何 shell 启动都可能）。根因是更新链上没有任何东西告诉一个新启动的
  fushi.exe「安装目录正在被替换」。

  修法：PrepareToInstall **先**建这个命名互斥量、**再**清场；ssPostInstall（全部文件已
  落地）第一件事关掉它。fushi.exe 启动第一步看到它存在就立即退出（不建引擎、不加载
  插件以外的任何东西，见 main.cpp InstallInProgress）。于是：
    - 门建好之前启动的进程，清场时一定在快照里 → 被 KillProcessesUnderDir 结束；
    - 门建好之后启动的进程，自己看到门就退出 → 不会活到复制阶段。
  复制失败回滚 / 用户取消时本进程退出，句柄随之关闭，门不会残留；launcher 的
  EnsureAppBack 在安装器退出后才拉 app，[Run] 在 ssPostInstall 之后，都不受门影响。 }
var
  FushiInstallGate: THandle;

procedure OpenFushiInstallGate();
begin
  if FushiInstallGate <> 0 then
    Exit;
  FushiInstallGate := CreateMutexW(0, False, FushiInstallGateMutexName);
  if FushiInstallGate = 0 then
    Log('install gate: CreateMutexW failed; a Fushi started now could still lock {app}')
  else
    Log('install gate: opened');
end;

procedure CloseFushiInstallGate();
begin
  if FushiInstallGate = 0 then
    Exit;
  CloseHandle(FushiInstallGate);
  FushiInstallGate := 0;
  Log('install gate: closed');
end;

{ Probe whether a named mutex exists; close the handle immediately to avoid
  leaking (and to avoid the probe itself keeping a reference alive). }
function NamedMutexExists(const MutexName: String): Boolean;
var
  Handle: THandle;
begin
  Handle := OpenMutexW(SyncMutexAccess, False, MutexName);
  Result := Handle <> 0;
  if Result then
    CloseHandle(Handle);
end;

{ 过渡期：新旧两个单实例互斥量任一存在都算「应用仍在运行」。 }
function AppMutexExists(): Boolean;
begin
  Result := NamedMutexExists(FushiAppMutexName) or
            NamedMutexExists(LegacyAppMutexName);
end;

{ 进程控制全部在 process_control.iss 里用 Win32 API 原生完成，安装器**不拉起任何
  子进程**（不再有 taskkill、不再有隐藏 PowerShell）。根因与实测见该文件文件头：
  「刚下载的 exe 静默运行 → 隐藏 PowerShell Stop-Process -Force → taskkill /F」这串
  行为被 Kaspersky 判成 PDM:Trojan.Win32.Generic（2026-10-16，带有效签名照样误报）。

  BUG-2203（仍然成立的不变式）：应用内静默更新时，本安装器是被更新的那个 fushi.exe
  的**孙进程**：
      fushi.exe → fushi_update_launcher.exe → <本 setup.exe>
  （Windows 无条件把创建者记为父进程，detached 也不例外）。旧实现曾用
  `taskkill /F /IM fushi.exe /T`，/T 递归杀整条后代树，把 launcher 和**安装器自己**
  一起杀掉（现场 2026-09-06：Inno 日志戛然而止在启动段，磁盘保持旧版，BUG-1708 的
  「失败时把 app 拉回来」兜底随 launcher 一起没了）。现在的 FushiTerminateAppProcessTree
  往下只沿 msedgewebview2.exe 这一种镜像名扩展，launcher 与安装器永远进不了目标集。

  本阶段只负责一件事：**让互斥量被释放**，而互斥量只有 fushi.exe 持有。其余 helper
  子进程（ffmpeg.exe / fushi_voice_injector.exe 之类）是「文件锁」问题，由
  PrepareToInstall 的 KillProcessesUnderDir 按**镜像路径**在复制前统一清掉（BUG-1459）。 }
#include "process_control.iss"

{ BUG-1675: 能不能真的换掉这个文件——用「独占写方式打开」实测，而不是猜。
  被别的进程映射的 DLL 在 Windows 下**可以改名但不能覆盖**，所以 RenameFile
  探测会给出假的「没被占用」；只有以 GENERIC_WRITE + dwShareMode=0 打开才复现
  安装器复制阶段的真实约束（占用时返回 INVALID_HANDLE_VALUE / 共享冲突）。 }
function CreateFileW(lpFileName: String; dwDesiredAccess: Cardinal;
  dwShareMode: Cardinal; lpSecurityAttributes: Cardinal;
  dwCreationDisposition: Cardinal; dwFlagsAndAttributes: Cardinal;
  hTemplateFile: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';

function FileLockedForWrite(const FileName: String): Boolean;
var
  Handle: THandle;
begin
  Result := False;
  if not FileExists(FileName) then
    Exit;
  { GENERIC_WRITE=$40000000, 不共享(0), OPEN_EXISTING=3, FILE_ATTRIBUTE_NORMAL=$80 }
  Handle := CreateFileW(FileName, $40000000, 0, 0, 3, $80, 0);
  if Handle = InvalidHandleValue then
    Result := True
  else
    CloseHandle(Handle);
end;

{ 扫一个 arch 目录下所有 exe/dll，返回第一个被占用的完整路径（没有则空串）。 }
function FirstLockedFileInDir(const Dir: String): String;
var
  FindRec: TFindRec;
  Lower: String;
  Full: String;
begin
  Result := '';
  if not DirExists(Dir) then
    Exit;
  if not FindFirst(AddBackslash(Dir) + '*', FindRec) then
    Exit;
  try
    repeat
      if FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY = 0 then
      begin
        Lower := Lowercase(FindRec.Name);
        { 按**后缀**判，不用 Pos 子串：`classdata.tpk` 之类不该进来，而
          `foo.dll.stale`（换入残骸）也不是安装器要覆盖的目标。 }
        Lower := Copy(Lower, Length(Lower) - 3, 4);
        if (Lower = '.dll') or (Lower = '.exe') then
        begin
          Full := AddBackslash(Dir) + FindRec.Name;
          if FileLockedForWrite(Full) then
          begin
            Result := Full;
            Exit;
          end;
        end;
      end;
    until not FindNext(FindRec);
  finally
    FindClose(FindRec);
  end;
end;

{ 被占用的 galgame helper 组件（两个架构都查），没有则空串。 }
function LockedGalHookComponent(const AppDir: String): String;
var
  Base: String;
begin
  Base := AddBackslash(AppDir) + 'voice_hook\';
  Result := FirstLockedFileInDir(Base + 'x86');
  if Result = '' then
    Result := FirstLockedFileInDir(Base + 'x64');
end;

// BUG-1786：给正在运行的 update launcher 让路。
//
// 应用内更新时 {app}\fushi_update_launcher.exe **必然**处于运行中——它就是拉起本安装器
// 的那个进程，而且必须一直活到安装结束：BUG-1708 把「安装失败后谁把 app 拉回来」这一环
// 交给了它（app 为让出文件锁已经 exit 了，Inno 走不到 [Run] 就没人负责）。于是复制阶段
// 撞上「文件正被使用」→ DeleteFile code 5 → /SUPPRESSMSGBOXES 对 Abort/Retry/Ignore
// 默认取 **Abort** → 整包回滚。排在它后面的 data\app.so（全部 Dart 代码）和 flutter_assets
// 一个都装不上，而字母序在它之前的 fushi.exe 已经落地并被保留——半更新态：新 exe + 旧
// Dart 代码，版本号（读自 exe 资源）却显示为新版，用户完全无从察觉（现场：用户连报
// 「修好的 bug 怎么没生效」）。
//
// 这里**故意不杀 launcher**：杀了它就没人在安装失败时把 app 拉回来，等于用 BUG-1708 的
// 复发换这次复制成功。Windows 允许给正在运行的 exe **改名**（同卷，只是不能删除/覆盖），
// 改名后目标路径空出来让 Inno 正常写入新文件，而那个进程的映像仍然有效、照样兜底。
//
// 新版 app 起已改为从安装目录**外**的副本运行 launcher（platform_updater.dart 的
// stageWindowsUpdateLauncher），届时这里探测不到占用、直接返回；本过程是给**存量旧版**
// 用户的救援——他们跑的仍是安装目录里的 launcher，只有靠这一步才能把这一版装完整。
procedure MakeWayForRunningLauncher(const AppDir: String);
var
  Launcher: String;
  Stale: String;
  Attempt: Integer;
begin
  Launcher := AddBackslash(AppDir) + 'fushi_update_launcher.exe';
  Stale := AddBackslash(AppDir) + 'fushi_update_launcher.old.exe';
  { BUG-1831：launcher 不在位、只剩残留 —— 上一轮让路之后那次安装**仍然回滚了**。
    改名之后 Launcher 这个路径是空的，Inno 往里写的是一个**新建**文件，而回滚会删除
    本次新建的文件（只有被覆盖的文件才原样保留）⇒ 原件已改名、新件被删，安装目录里
    再没有 launcher。此时必须把残留**改回去**：它是同一份映像，旧版 app 又只认
    fushi_update_launcher.exe 这一个路径。先删掉它等于把「还能自愈」变成「这台机器
    永远发不出更新」（安装器一次都起不来，连 Inno 日志都不会产生）。
    改回去之后本次安装照常覆盖它，一次装完即回到正常态。 }
  if not FileExists(Launcher) then
  begin
    if FileExists(Stale) then
      RenameFile(Stale, Launcher);
    Exit;
  end;
  { 没被占用就什么都不做——不给正常路径平添一次改名和一个残留文件。
    顺手清掉上一轮的残留：原件在位说明它早已完成使命，不让它无限堆积。 }
  if not FileLockedForWrite(Launcher) then
  begin
    if FileExists(Stale) then
      DeleteFile(Stale);
    Exit;
  end;
  { 让路目标必须先空出来，否则 RenameFile 直接失败、等于没让路。残留可能正是
    **拉起本安装器的那个进程**（BUG-1831 的自愈路径上 app 就是从 .old 起的 launcher），
    删不掉就换个序号名——绝不因为一个删不掉的残留放弃整次安装。 }
  Attempt := 0;
  while FileExists(Stale) do
  begin
    if DeleteFile(Stale) then
      Break;
    Attempt := Attempt + 1;
    if Attempt > 8 then
      Exit;
    Stale := AddBackslash(AppDir) + 'fushi_update_launcher.old' +
      IntToStr(Attempt) + '.exe';
  end;
  RenameFile(Launcher, Stale);
end;

// BUG-5529：给安装目录**根**下被外部进程映射着的 DLL 改名让路。
//
// 现场：更新到 3.4.0 时 {app}\msvcp140.dll 换不掉（DeleteFile code 5），整包回滚。
// 持有者是旧版 /MD 编译的 fushi_update_launcher.exe：用户机器没装 VC++ 运行库，launcher
// 按 DLL 搜索顺序落到继承来的当前目录（安装目录），把随包的 CRT（TODO-1242）映射了进去；
// 而它是本安装器刻意不杀的进程（见 MakeWayForRunningLauncher）。新版 launcher 已改为
// 静态 CRT（windows/update_launcher/CMakeLists.txt），本过程是给**存量旧 launcher** 和
// 其它杀不得的外部持有者（例如经 COM 加载缩略图处理器、连带从 {app} 解析依赖的
// explorer.exe）的救援：映射中的 DLL 不能删、但能同卷改名，改名后原路径空出来，Inno 照常
// 写入新文件，持有者手里的旧映像照样有效。
//
// 只扫根目录：voice_hook\ 下的组件被占用时**必须**中止（BUG-1675，见 LockedGalHookComponent），
// 不能改名混装。改名记在 FushiSetAsideDllFrom/To 里：安装没走到 ssPostInstall（复制失败
// 回滚 / 中止 / 取消）时由 DeinitializeSetup 改回去——回滚会删掉「新建」的文件，原路径上
// 就什么都没有了（与 BUG-1831 的 launcher 同理），不改回去 app 下次启动就缺 CRT。
var
  FushiSetAsideDllFrom: TArrayOfString;
  FushiSetAsideDllTo: TArrayOfString;
  FushiInstallReachedPostInstall: Boolean;

procedure MakeWayForLockedRootDlls(const AppDir: String);
var
  FindRec: TFindRec;
  Full: String;
  Aside: String;
  N: Integer;
begin
  if not FindFirst(AddBackslash(AppDir) + '*.dll', FindRec) then
    Exit;
  try
    repeat
      if FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY = 0 then
      begin
        Full := AddBackslash(AppDir) + FindRec.Name;
        { *.dll 通配也会经 8.3 短名命中别的后缀，只认真正以 .dll 结尾的。 }
        if (Lowercase(Copy(Full, Length(Full) - 3, 4)) = '.dll') and
           FileLockedForWrite(Full) then
        begin
          Aside := Full + '.' + GetDateTimeString('yyyymmddhhnnsszzz', #0, #0) + '.old';
          if RenameFile(Full, Aside) then
          begin
            N := GetArrayLength(FushiSetAsideDllFrom);
            SetArrayLength(FushiSetAsideDllFrom, N + 1);
            SetArrayLength(FushiSetAsideDllTo, N + 1);
            FushiSetAsideDllFrom[N] := Full;
            FushiSetAsideDllTo[N] := Aside;
            Log('set aside locked dll: ' + Full + ' -> ' + Aside);
          end
          else
            Log('set aside locked dll FAILED: ' + Full);
        end;
      end;
    until not FindNext(FindRec);
  finally
    FindClose(FindRec);
  end;
end;

{ 安装没完成：把改名让路的 DLL 放回原位。原路径已有文件（回滚恢复了被覆盖的原件等）
  就不动。由 DeinitializeSetup（md3_layout.iss）调用。 }
procedure RestoreSetAsideDllsIfInstallFailed();
var
  I: Integer;
begin
  if FushiInstallReachedPostInstall then
    Exit;
  for I := 0 to GetArrayLength(FushiSetAsideDllFrom) - 1 do
    if (not FileExists(FushiSetAsideDllFrom[I])) and FileExists(FushiSetAsideDllTo[I]) then
    begin
      if RenameFile(FushiSetAsideDllTo[I], FushiSetAsideDllFrom[I]) then
        Log('restored set-aside dll: ' + FushiSetAsideDllFrom[I])
      else
        Log('restore set-aside dll FAILED: ' + FushiSetAsideDllFrom[I]);
    end;
end;

{ 新文件已全部落地：删掉让路留下的 *.dll.*.old（含缩略图处理器的）。仍被持有的删不掉，
  留给下次安装 / 卸载（[UninstallDelete]）。 }
procedure FushiDeleteSetAsideDlls();
var
  FindRec: TFindRec;
begin
  if FindFirst(ExpandConstant('{app}\*.dll.*.old'), FindRec) then
  begin
    try
      repeat
        DeleteFile(ExpandConstant('{app}\') + FindRec.Name);
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
end;

{ Runs after the user confirms install, before file copy — the last hook where
  we can still release file locks. Empty result string = proceed. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Locked: String;
  NL: String;
begin
  Result := '';
  { BUG-4028：门必须先于清场建好——清场之后才启动的 fushi.exe 由门挡住。 }
  OpenFushiInstallGate();
  { 逐个 TerminateProcess 后同步等进程对象回收（镜像文件锁随之释放），不需要再睡。 }
  KillProcessesUnderDir(ExpandConstant('{app}'));
  { KillProcessesUnderDir 杀不到 launcher，也**不该**杀它（见上）。改名让路。 }
  MakeWayForRunningLauncher(ExpandConstant('{app}'));
  { BUG-5529：杀不得的外部进程（旧 /MD launcher、explorer）映射着的根目录 DLL 改名让路。 }
  MakeWayForLockedRootDlls(ExpandConstant('{app}'));

  { BUG-1675：KillProcessesUnderDir 按**主模块路径**杀进程，杀得掉安装目录里的
    fushi_voice_injector.exe，却杀不掉真正的占用大头——**用户正在玩的游戏**：它的
    exe 在 D:\Games\ 之类的地方，只是把安装目录下 voice_hook\<arch>\fushi_voice_hook.dll
    映射了进去。放着不管，复制阶段就换不掉这些文件，而应用内更新用的
    /VERYSILENT /SUPPRESSMSGBOXES 会把这次失败静默吞掉，落地成「新本体 + 旧 helper」，
    用户下次开游戏才看到 `voice_hook open protocol_mismatch shm=13/want 15`，
    且那条提示给的处置（关掉游戏重开）对已经写坏的磁盘状态毫无作用。

    这里**故意不强杀游戏**：ffmpeg/injector 是我们自己的无状态子进程，杀了没有代价；
    而玩家的游戏里可能有没存档的进度，为了装个更新把它杀掉是不可接受的破坏。
    所以查出占用就在**复制任何文件之前**中止，让用户自己存档退出——这一步返回非空
    字符串，Inno 会显示它并干净地放弃本次安装，磁盘保持完整旧版本。 }
  Locked := LockedGalHookComponent(ExpandConstant('{app}'));
  if Locked <> '' then
  begin
    { NL 走变量而不是把 #13#10 直接写进串联式：ISPP 会把**行首**的 `#` 当成
      预处理指令，跨行拼接时以 #13#10 开头的续行会直接编译失败。 }
    NL := Chr(13) + Chr(10);
    { 文案不再断言占用者是「游戏」：Fushi 的捕获组件可以附着到任何被用户选中的窗口，
      实测现场里锁住 fushi_voice_hook.dll 的是**微信**（连开三天，于是每次自动更新都在
      这里中止，版本卡了五天，BUG-1708）。把占用者写死成游戏会让用户对着一个根本没开的
      东西找问题。只陈述事实：哪个文件被占用、它为什么会被别的进程持有、怎么放开。
      文案按语言取自 messages.iss（issue #2716）。 }
    Result := CustomMessage('FushiLockedHead') + NL + Locked + NL + NL +
      CustomMessage('FushiLockedBody') + NL + NL +
      CustomMessage('FushiLockedNoChange');
    { 本次不装了：磁盘保持旧版，不再挡用户启动。 }
    CloseFushiInstallGate();
  end;
end;

// BUG-1014: preserve the user's desktop icon position across updates.
// Return False (skip creating the desktop shortcut) when {userdesktop}\Fushi.lnk
// already exists, so an update never rewrites it -- Explorer keeps the remembered
// grid position. On a first install the file is absent -> True -> the shortcut is
// created as before (gated by the default-checked "desktopicon" task).
function ShouldCreateDesktopIcon(): Boolean;
begin
  Result := not FileExists(ExpandConstant('{userdesktop}\Fushi.lnk'));
end;

// ── 数据存储位置（全新安装向导页）──────────────────────────────────────────
// 安装目录 ({app}) 与数据目录是两回事：书库/漫画/视频封面字幕/词典/数据库全落数据根，
// 体积可能远大于程序本身。旧行为是 app 首启无条件用默认根（<Documents>\Fushi\data +
// %APPDATA%\Fushi\Fushi），用户只能装完再去「设置 → 数据存储位置」整树迁移 + 重启。
// 这里在全新安装时多问一页；用户的选择经 {app}\data_root.bootstrap 一次性交给 app
// （lib/src/storage/installer_data_root_bootstrap.dart 首启消费后删除、之后唯一真相源
// 仍是 app 自己的 data_root 偏好）。安装器只是一次性写者，不是第二个配置来源。
//
// 只对全新安装显示：升级/重装时 app 已经有自己的数据根（默认或自定义），从安装器再
// 塞一个进去只会让既有书库「消失」；要搬走走设置里的迁移（连 DB 内绝对路径一起 rebase）。
const
  DataRootBootstrapFileName = 'data_root.bootstrap';

var
  DataRootPage: TInputDirWizardPage;
  { ShouldSkipPage 里判定并记住「本次真的向用户展示了数据目录页」。ssPostInstall 时卸载键
    已经写好，届时再调 IsFreshInstall 恒为 False，所以必须在页面阶段落下这个标记。 }
  DataRootPageOffered: Boolean;

{ Inno 卸载键：HKCU（PrivilegesRequired=lowest）\...\Uninstall\<AppId>_is1。AppId 直接
  经 ISPP 从 Setup 段取，再让 ExpandConstant 做双左括号 → 单左括号的转义——Setup 段里
  写的是双括号包着的 GUID，真值是「单左括号 + GUID + 双右括号」（尾部两个右括号是 Inno
  的既定行为，不是笔误）。手抄 GUID 会漏掉这一层，键永远匹配不上。
  注意：本注释任何一行都不能以「[」开头——Inno 段解析先于 Code 段，会当成段标签。 }
function FushiUninstallKey(): String;
begin
  Result := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\'
    + ExpandConstant('{#SetupSetting("AppId")}') + '_is1';
end;

{ 全新安装 = 卸载键不存在（没装过 / 已卸载）且 app 的平台固定落点不存在——
  %APPDATA%\Fushi\Fushi（path_provider 取 exe 版本资源 CompanyName\ProductName），
  兼看改名前的 %APPDATA%\Hibiki\Hibiki（app 首启 migrateLegacySupportDir 会把它搬成新名，
  随后认出旧库、丢弃安装器的选择）。这两条兜住「卸载但保留了数据」的重装：那种机器上
  app 首启会认出旧库，安装器不该再问。 }
function IsFreshInstall(): Boolean;
begin
  Result := (not RegKeyExists(HKCU, FushiUninstallKey()))
    and (not DirExists(ExpandConstant('{userappdata}\Fushi\Fushi')))
    and (not DirExists(ExpandConstant('{userappdata}\Hibiki\Hibiki')));
end;

{ A 等于 B、或是 B 的祖先目录（大小写不敏感、按整段路径前缀比较：尾部补反斜杠后
  'C:\Fushi\' 不会误配 'C:\FushiData\'）。 }
function IsSameOrAncestorDir(const A, B: String): Boolean;
begin
  Result := Pos(Lowercase(AddBackslash(A)), Lowercase(AddBackslash(B))) = 1;
end;

// MD3 tokens and native control drawing (Inno Setup 6.6+).
#if (VER >= EncodeVer(6,6,0)) && (VER < EncodeVer(7,0,0))
  #define Md3Chrome
#endif

#ifdef Md3Chrome
{ 标题栏染色。Inno 自己的 includetitlebar 修饰符要 7.0，我们钉的是 6.7.3，
  所以走 DWM：Win11 (build 22000+) 允许直接指定标题栏底色/字色/边框色。
  在更老的系统上这几个属性未知，DwmSetWindowAttribute 返回 E_INVALIDARG 就完事，
  不会崩也不会画错——所以不判系统版本，失败即保持原生标题栏。 }
function DwmSetWindowAttribute(Wnd: THandle; Attr: Integer; var Value: Integer;
  Size: Integer): Integer;
  external 'DwmSetWindowAttribute@dwmapi.dll stdcall';

{ 按当前明暗取 MD3 色。两套都取自 app 同源的 MD3 baseline 色板，与 [Setup] 段的
  WizardBackColor（#FEF7FF / #141218）同一族。 }
function Md3Primary(): TColor;
begin
  if IsDarkInstallMode then
    Result := StrToColor('#D0BCFF')
  else
    Result := StrToColor('#6750A4');
end;

function Md3OnSurface(): TColor;
begin
  if IsDarkInstallMode then
    Result := StrToColor('#E6E0E9')
  else
    Result := StrToColor('#1D1B20');
end;

function Md3SurfaceContainer(): TColor;
begin
  if IsDarkInstallMode then
    Result := StrToColor('#2B2930')
  else
    Result := StrToColor('#F3EDF7');
end;

function Md3Surface(): TColor;
begin
  { 与 [Setup] 段的 WizardBackColor / WizardBackColorDynamicDark 同值。 }
  if IsDarkInstallMode then
    Result := StrToColor('#141218')
  else
    Result := StrToColor('#FEF7FF');
end;

{ 把标题栏也拉进 MD3：底色接上页面 surface，标题文字用 onSurface，边框用同色
  以免露出一圈系统默认的亮边。
  TColor 本身就是 COLORREF（0x00BBGGRR），可以直接喂给 DWM，不用换字节序。
  三个属性号：34=BORDER_COLOR，35=CAPTION_COLOR，36=TEXT_COLOR，均 Win11 起支持；
  返回值不检查——老系统上失败就是保持原生标题栏，这正是想要的降级。 }
procedure Md3StyleTitleBar(Wnd: THandle);
var
  Caption, Text, Border: Integer;
begin
  Caption := Md3Surface;
  Text := Md3OnSurface;
  Border := Md3Surface;
  DwmSetWindowAttribute(Wnd, 35, Caption, SizeOf(Caption));
  DwmSetWindowAttribute(Wnd, 36, Text, SizeOf(Text));
  DwmSetWindowAttribute(Wnd, 34, Border, SizeOf(Border));
end;

#endif

function Md3UiFontName(const Fallback: String): String;
var
  Preferred: String;
begin
  { 字体跟随安装器语言（messages.iss 的 FushiUiFont）：中文用雅黑 / 正黑、日文 Yu Gothic UI、
    韩文 Malgun Gothic、泰文 Leelawadee UI，其余 Segoe UI。旧版对所有语言写死雅黑，
    日文汉字会以中文字形显示。 }
  Preferred := CustomMessage('FushiUiFont');
  if FontExists(Preferred) then
    Result := Preferred
  else if FontExists('Segoe UI Variable Display') then
    Result := 'Segoe UI Variable Display'
  else if FontExists('Segoe UI') then
    Result := 'Segoe UI'
  else
    Result := Fallback;
end;

#ifdef Md3Chrome
#include "md3_controls.iss"
#include "md3_layout.iss"
#endif

procedure InitializeWizard();
begin
#ifdef Md3Chrome
  ApplyMd3Chrome();
#endif
  DataRootPageOffered := False;
  DataRootPage := CreateInputDirPage(wpSelectDir,
    CustomMessage('FushiDataRootCaption'),
    CustomMessage('FushiDataRootDescription'),
    CustomMessage('FushiDataRootNote1') + #13#10 +
    CustomMessage('FushiDataRootNote2'),
    False, 'Fushi');
  DataRootPage.Add(CustomMessage('FushiDataRootLabel'));
#ifdef Md3Chrome
  Md3LayoutDataRootPage();
#endif
  DataRootPage.Values[0] := ExpandConstant('{userdocs}\Fushi');
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  if (DataRootPage <> nil) and (PageID = DataRootPage.ID) then
  begin
    { 静默安装（/SILENT、/VERYSILENT：无人值守部署、app 内自更新）没人回答这页，
      Inno 仍会逐页 ClickThrough——NextButtonClick 返回 False 会整个安装中止。
      静默 = 不问、不写引导文件，app 按默认根走，与改动前逐字节一致。 }
    DataRootPageOffered := (not WizardSilent()) and IsFreshInstall();
    Result := not DataRootPageOffered;
  end;
end;

{ ssPostInstall：把用户选的数据目录交给 app。默认值也照写——「选的是不是默认位置」由
  app 按它自己的默认根定义归一化，安装器不复制这条规则。 }
procedure WriteDataRootBootstrap();
var
  Lines: TArrayOfString;
  Target: String;
begin
  if not DataRootPageOffered then
    Exit;
  { DataRootPageOffered 只可能在 ShouldSkipPage 里被置真，那时 DataRootPage 必非 nil；
    显式再判一次，别让这条隐式不变式成为一次改动就能踩穿的解引用。 }
  if DataRootPage = nil then
    Exit;
  Target := RemoveBackslashUnlessRoot(Trim(DataRootPage.Values[0]));
  if Target = '' then
    Exit;
  SetArrayLength(Lines, 1);
  Lines[0] := Target;
  if not SaveStringsToUTF8File(ExpandConstant('{app}\' + DataRootBootstrapFileName), Lines, False) then
    Log('WriteDataRootBootstrap: write failed; the app will use the default data location');
end;

{ BUG-3567：提权的应用内更新把 Inno 日志写进安装目录（用户不可写，防链接重定向），
  文件名带交接时刻。安装成功后只留本次这份（Inno 的 log 常量指向的那个），其余历次的删掉，不在安装目录堆积。 }
procedure CleanupStaleElevatedInstallLogs();
var
  FindRec: TFindRec;
  Current: String;
begin
  Current := Lowercase(ExtractFileName(ExpandConstant('{log}')));
  if FindFirst(ExpandConstant('{app}\fushi-update-install-*.log'), FindRec) then
  begin
    try
      repeat
        if Lowercase(FindRec.Name) <> Current then
          DeleteFile(ExpandConstant('{app}\') + FindRec.Name);
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
end;

// ── 资源管理器封面缩略图处理器（fushi_shell_thumbs.dll）──────────────────────────
//
// FushiThumbnailSlotFree：某扩展名在合并视图（HKCR，64 位）的 .<ext>\ShellEx 与
// SystemFileAssociations\.<ext>\ShellEx 下都没有别的缩略图处理器时才返回 True；
// 已经是我们自己的 CLSID（升级重装）也算空位。
function FushiThumbnailHandlerOf(const SubKey: String): String;
begin
  Result := '';
  // ThumbnailShellExKey 里是 Inno 的 {{ 转义，过一遍 ExpandConstant 还原成单个花括号。
  if not RegQueryStringValue(HKCR64, SubKey + ExpandConstant('\{#ThumbnailShellExKey}'), '', Result) then
    Result := '';
end;

function FushiThumbnailSlotFree(const Ext: String): Boolean;
var
  Ours, A, B: String;
begin
  Ours := Uppercase(ExpandConstant('{#FushiThumbClsid}'));
  A := Uppercase(FushiThumbnailHandlerOf(Ext));
  B := Uppercase(FushiThumbnailHandlerOf('SystemFileAssociations\' + Ext));
  Result := ((A = '') or (A = Ours)) and ((B = '') or (B = Ours));
end;

// 升级时旧的 fushi_shell_thumbs.dll 多半正被 explorer.exe 加载着（进程内处理器），直接覆盖
// 会因「文件被占用」失败。被加载的 DLL 不能删、但可以改名：ssInstall（复制新文件之前）把它
// 挪成 *.old，新文件照常落地、新的缩略图请求加载新 DLL；资源管理器经 DllCanUnloadNow 卸掉
// 旧模块之后，*.old 由下次安装的 ssPostInstall / 卸载清掉。
procedure FushiSetAsideThumbnailHandler();
var
  Dll: String;
begin
  Dll := ExpandConstant('{app}\fushi_shell_thumbs.dll');
  if FileExists(Dll) then
    RenameFile(Dll, Dll + '.' + GetDateTimeString('yyyymmddhhnnsszzz', #0, #0) + '.old');
end;

// Fushi 改名的旧名残留清理，全部放在 ssPostInstall（新文件已全部落地之后），
// 不放 [InstallDelete]：后者在复制前执行，且 Inno 不会在安装失败/取消时回滚删除，
// 于是任何一次中途失败的升级都会把「还剩个能跑的旧版」变成「一个可执行文件都没有」。
// ssPostInstall 只有在文件复制成功后才会到达，删旧名二进制不再有这个窗口。
//
// 平台限制（如实记录）：Windows 不提供程序化「固定到任务栏」的公开接口，
// 所以任务栏固定项这里只能删掉指向已消失的 hibiki.exe 的死链接，
// 无法自动改指 fushi.exe、也无法重新固定；用户需要的话得手动再固定一次。
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then
  begin
    FushiSetAsideThumbnailHandler();
    Exit;
  end;
  if CurStep <> ssPostInstall then
    Exit;

  FushiInstallReachedPostInstall := True;
  FushiDeleteSetAsideDlls();

  { BUG-4028：新文件已全部落地，放开启动门（[Run] 拉起新版在此之后）。 }
  CloseFushiInstallGate();

  WriteDataRootBootstrap();
  CleanupStaleElevatedInstallLogs();

  // 旧名可执行文件：Inno 只覆盖同名文件，改了名的旧 exe 不清就会与 fushi.exe
  // 并存，旧快捷方式还能把上一版拉起来。
  DeleteFile(ExpandConstant('{app}\hibiki.exe'));
  DeleteFile(ExpandConstant('{app}\hibiki_update_launcher.exe'));

  // 旧名 native 产物（改名前 windows/CMakeLists.txt 装的是 hoshidicts_ffi.dll
  // 与 hibiki_torrent_ffi.dll）。留着一是纯垃圾，二是 torrent 引擎按名加载
  // 「exe 同目录」，等于给「新 DLL 缺失时静默加载上一版旧 ABI」留口子。
  DeleteFile(ExpandConstant('{app}\hibiki_torrent_ffi.dll'));
  DeleteFile(ExpandConstant('{app}\hoshidicts_ffi.dll'));

  // 三处旧名快捷方式全部指向已删除的 hibiki.exe，都是死链接。
  // 1) 桌面
  DeleteFile(ExpandConstant('{userdesktop}\Hibiki.lnk'));
  // 2) 开始菜单程序组（UsePreviousGroup=no 之后 {group} 已是 Fushi 组；
  //    这条覆盖「旧 lnk 与新组同目录」的情形，遗留的 Hibiki 组另行处理）。
  DeleteFile(ExpandConstant('{group}\Hibiki.lnk'));
  // 3) 任务栏固定项——[InstallDelete] 从来没清过它，正是用户实测那个
  //    「任务栏图标点了没反应」的死链接来源。
  DeleteFile(ExpandConstant('{userappdata}\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\Hibiki.lnk'));

  // 遗留的 Programs\Hibiki 程序组：旧安装留下的 Hibiki.lnk，以及
  // UsePreviousGroup=yes 时期误建在该组里的 Fushi.lnk。两个都删掉后目录空了才移除
  // （RemoveDir 只删空目录，用户自己往里放的东西不会被波及）。
  DeleteFile(ExpandConstant('{userprograms}\Hibiki\Hibiki.lnk'));
  DeleteFile(ExpandConstant('{userprograms}\Hibiki\Fushi.lnk'));
  RemoveDir(ExpandConstant('{userprograms}\Hibiki'));
end;

function InitializeSetup(): Boolean;
var
  Attempt: Integer;
begin
  Result := True;
  { No mutex = no running instance, pass straight through (first install / the
    app has already exited cleanly). }
  if not AppMutexExists() then
    Exit;

  { Gentle first: WM_CLOSE gives the app a chance to save state and release the
    mutex on its own. 过渡期新旧 exe 名（fushi.exe / hibiki.exe）都发。 }
  FushiCloseAppWindows();
  for Attempt := 1 to GracefulCloseAttempts do
  begin
    if not AppMutexExists() then
      Exit;
    Sleep(MutexReleasePollIntervalMs);
  end;

  { Still alive: force-terminate fushi.exe / hibiki.exe and the msedgewebview2.exe
    processes parented under them. 不沿整棵进程树往下杀（BUG-2203：安装器自己就在
    fushi.exe 的后代树里），也不再按名字杀全机的 WebView2（会误杀别的应用）。 }
  FushiTerminateAppProcessTree();

  { Bounded poll until the mutex is truly released; on timeout still return True
    (do not hang forever) and let the [Setup] AppMutex fallback handle it. }
  for Attempt := 1 to MutexReleasePollAttempts do
  begin
    if not AppMutexExists() then
      Exit;
    Sleep(MutexReleasePollIntervalMs);
  end;
end;

{ [Run] 自启门：应用内更新发现安装目录普通权限不可写（手动提权装进 Program Files）时，
  launcher 经 UAC 提权启动本安装器并带 /FUSHINORELAUNCH。此时由本安装器拉起的
  fushi.exe 会继承管理员令牌（外部 runas 提权，Inno 不知道原用户，runasoriginaluser
  不生效），所以跳过自启，改由仍是普通权限的 launcher 在安装结束后拉回 app。
  开关名与 platform_updater.dart 的 kWindowsInstallerNoRelaunchSwitch 一致。 }
function ShouldLaunchAppAfterInstall(): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/FUSHINORELAUNCH') = 0 then
    begin
      Result := False;
      Exit;
    end;
end;

{ BUG-1483: 选目录页写入预检。本安装器 PrivilegesRequired=lowest（不提权），
  用户手选 Program Files 这类需要管理员权限的目录时，老行为是复制阶段才蹦
  "Error 5: 拒绝访问" 中断安装；就算用户再手动提权装进去，运行期还有第二排雷：
  应用以普通权限跑，WebView2 数据目录与应用内自动更新都写不进安装目录
  （更新每次都得提权）。所以在用户点「下一步」时就实测一把可写性，拦下并给出
  明确指引，而不是让错误在安装中途/运行期反复浮现。
  探测方式：目录已存在→写探针文件再删掉；不存在→建目录链（建成后目录留给
  正式安装直接用，不回滚——马上就要装进去，且 RemoveDir 误删既有空目录的
  风险比留一个空目录大）。}
function InstallDirWritable(const Dir: String): Boolean;
var
  Probe: String;
  CreatedByProbe: Boolean;
begin
  Result := False;
  CreatedByProbe := False;
  if not DirExists(Dir) then
  begin
    if not ForceDirectories(Dir) then
      Exit;
    CreatedByProbe := True;
  end;
  Probe := AddBackslash(Dir) + '.fushi-setup-write-test';
  if SaveStringToFile(Probe, 'fushi setup preflight', False) then
  begin
    DeleteFile(Probe);
    Result := True;
  end;
  { 预检不该留下痕迹。探针文件一直是删的，**目录**却留着了，两个后果都实测复现过：
      - 用户在选目录页点了「下一步」之后取消安装，机器上凭空多出一个空目录；
      - 再次运行安装器时该目录已存在，Inno 于是弹「Folder Exists / 文件夹已存在，
        仍要安装到该文件夹吗？」——对一个**从没装过**的用户，这个确认框没有任何意义。
    只删我们自己刚建的这一级：目录本来就存在时（升级、或用户手动建过）一律不碰。
    ForceDirectories 可能建了多级，但上级几乎总是已存在的系统目录，多留一级空目录
    远好过误删用户的东西，所以这里只收回最后一级。 }
  if CreatedByProbe then
    RemoveDir(Dir);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  DataRoot: String;
begin
  Result := True;
  if CurPageID = wpSelectDir then
  begin
    if not InstallDirWritable(WizardDirValue) then
    begin
      MsgBox(CustomMessage('FushiErrNotWritable') + #13#10 + WizardDirValue + #13#10#13#10
        + FmtMessage(CustomMessage('FushiErrWritableHint'),[ExpandConstant('{localappdata}\Fushi')]) + #13#10#13#10
        + CustomMessage('FushiErrInstallAdminHint'),
        mbError, MB_OK);
      Result := False;
    end;
  end
  else if (DataRootPage <> nil) and (CurPageID = DataRootPage.ID) then
  begin
    DataRoot := RemoveBackslashUnlessRoot(Trim(DataRootPage.Values[0]));
    { 绝对路径预检，必须排在其余三条业务校验之前。TInputDirWizardPage 的编辑框允许清空、
      也照收相对路径，Inno 对自定义页的取值不做任何自动校验，而下面三条业务校验对这两种
      输入**全部放行**（Inno 6.7.3 实测，不是推断）：
        AddBackslash('') = ''           → 子目录探测变成相对路径 'documents'，DirExists 假
        IsSameOrAncestorDir 两向         → 都假
        DirExists('') = False，但 ForceDirectories('') = True，SaveStringToFile 也成功
                                        → InstallDirWritable('') 返回 True
      后果：空串一路走到 WriteDataRootBootstrap，被那里的空串兜底 Exit 掉——不写坏数据，
      但用户的选择被**静默丢弃**；相对路径更糟，安装器会在 setup 自己的工作目录（用户的
      下载目录）里真建出一个目录、写探针、再把相对路径原样写进引导文件，直到 app 侧
      installer_data_root_bootstrap.dart 的绝对路径判定才被丢掉，而那条拒绝路径是无声的。
      路径合法性不能整层下放给 app：这里就得判死并告诉用户。
      判据：盘符路径 X:\...（含盘符根 X:\，长度 3）或 UNC \\server\share。正斜杠写法
      C:/Fushi 也判非法——Inno 的目录选择框只产出反斜杠，手打正斜杠给明确报错，
      好过一路放行到 app 再无声丢弃。 }
    if (Length(DataRoot) < 3)
      or ((Copy(DataRoot, 2, 2) <> ':\') and (Copy(DataRoot, 1, 2) <> '\\')) then
    begin
      MsgBox(CustomMessage('FushiErrDataRootNotAbsolute') + #13#10#13#10
        + CustomMessage('FushiErrCurrentValue') + #13#10 + DataRoot,
        mbError, MB_OK);
      Result := False;
      Exit;
    end;
    { 数据目录与安装目录不得相同或互相包含：自动更新 / 安装回滚会整体处理安装目录，
      数据压在下面会被一起清；反过来安装目录落在数据根里则迁移会拒绝（含运行中 exe）。
      app 侧 installer_data_root_bootstrap.dart 首启再做一次同样的双向判定。 }
    if IsSameOrAncestorDir(DataRoot, WizardDirValue)
      or IsSameOrAncestorDir(WizardDirValue, DataRoot) then
    begin
      MsgBox(CustomMessage('FushiErrDataRootOverlap') + #13#10
        + FmtMessage(CustomMessage('FushiErrInstallFolder'), [WizardDirValue]) + #13#10
        + FmtMessage(CustomMessage('FushiErrDataFolder'), [DataRoot]) + #13#10#13#10
        + FmtMessage(CustomMessage('FushiErrSeparateFolderHint'),[ExpandConstant('{userdocs}\Fushi')]),
        mbError, MB_OK);
      Result := False;
      Exit;
    end;
    { app 会在所选目录下派生 documents\ 与 support\ 两棵私有子树并整树接管（子目录名的
      真相源是 Dart 侧 AppPaths.dataRootDocumentsChild / dataRootSupportChild，源码守卫
      把两侧绑在一起，改了 Dart 常量这里会当场变红而不是静默放行）；用户自己的
      目录里已经有同名子目录（典型：把 D:\Downloads 选成数据根）就不能选——否则之后的
      数据根迁移会把用户文件当 Fushi 数据整树搬走 / 删掉。app 首启同样拒绝（targetNotEmpty），
      这里提前拦，别让用户装完才发现选择被丢弃。 }
    if DirExists(AddBackslash(DataRoot) + 'documents')
      or DirExists(AddBackslash(DataRoot) + 'support') then
    begin
      MsgBox(CustomMessage('FushiErrDataRootReserved') + #13#10 + DataRoot + #13#10#13#10
        + CustomMessage('FushiErrDataRootReservedHint'),
        mbError, MB_OK);
      Result := False;
      Exit;
    end;
    if not InstallDirWritable(DataRoot) then
    begin
      MsgBox(CustomMessage('FushiErrDataNotWritable') + #13#10 + DataRoot + #13#10#13#10
        + FmtMessage(CustomMessage('FushiErrWritableHint'),[ExpandConstant('{userdocs}\Fushi')]),
        mbError, MB_OK);
      Result := False;
    end;
  end;
end;
