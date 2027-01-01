## BUG-7056 · Android 从系统设置页返回时闪退：权限插件调用空回调
- **报告**：2027-01-01 归类（应用内反馈 `1dFNn_Uy4r`、`PUkHCeC-k7`、`T-YPaJdzgt`、`q8JcB7jSMs`，均 3.4.2，栈为 `Failure delivering result … request=210` → `NullPointerException`）
- **真实性**：✅ 真 bug，在 `permission_handler_android` 10.2.1。`PermissionManager.java:101` 对「所有文件访问」等特殊权限的返回结果无条件调用 `successCallback.onSuccess(...)`，而 `successCallback` 只在 `requestPermissions` 里赋值（`:226`）。停在系统设置页时进程或 Activity 被系统重建，结果就送到一个从没发过请求的新实例上，空指针让恢复页面失败、整个 app 闪退。同一处还有第二个问题：一次请求里既有已授权的项、又要开设置页时，`:301` 先回一次、`:101` 再回一次，同一个 MethodChannel 结果回两次也会抛异常。
- **[x] ① 已修复** — 在途请求收进 `ci/patches/hosted/permission_handler_android-10.2.1/…/PendingPermissionRequest.java`：只认自己正在等的请求码，没有人在等就返回 false；要等的结果都到齐才回一次，回完即清；中途抛错则作废，不再补回。两个结果入口（`onActivityResult` / `onRequestPermissionsResult`）走同一份。
- **[x] ② 已加自动化测试** — `fushi/android/app/src/test/kotlin/com/baseflow/permissionhandler/PendingPermissionRequestTest.kt`（CI 的 `:app:testDebugUnitTest`）：没有请求时来结果不崩、多个结果到齐只回一次、作废后不回、新请求不认旧请求码。
- **备注**：
  - 「进程或 Activity 重建」由「回调只可能在没发过请求的实例上为空」推出，没有在真机上复现。复测：开发者选项打开「不保留活动」，进「所有文件访问」授权页再返回。
  - 反馈 `-SQNOKGt8Q` 同为恢复页面失败，栈没有核对到这一行，不计入。
