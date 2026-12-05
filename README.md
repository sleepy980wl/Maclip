# Maclip（原生轻量 macOS 录屏与直播演示工具 v1.2.2）

基于纯原生 **Swift 5.9 + SwiftUI + AppKit + ScreenCaptureKit + AVFoundation** 构建，零第三方依赖。

## 核心功能

- **多显示器支持**：自动识别外接显示器，工具栏与菜单栏均可切换目标屏幕，画笔标注、框选放大、摄像头画中画与提词器同步定位至所选屏幕。
- **底部悬浮胶囊工具栏**：`sharingType = .none` + `SCContentFilter` 双重隐藏，不入镜。
- **麦克风 & 系统声音实时电平与录中实时开关**：基于 Accelerate (`vDSP`) 向量化计算全声道 RMS（支持 Float32 / Int16 / Int24），支持录制中途随时静音或切换麦克风、开关系统声音。
- **音画时钟对齐 & 省电暂停无缝续录**：统一对齐 `CMClockGetHostTimeClock()`，暂停/恢复在 `writerQueue` 同步结算暂停时长并做单调 PTS 校验；暂停时自动降帧并挂起摄像头与麦克风。
- **屏幕画笔标注（含点抽稀）与框选区域平滑放大**：`sourceRect` 严格使用显示器局部逻辑点（DIPs，左上角原点），输出像素按 `backingScaleFactor` 计算并按像素数动态计算码率；前台按 `Esc` 取消框选或退出画笔，任意应用内按 `⌥Esc` 快速恢复全屏缩放（避免误触其他应用的 `Esc`）。
- **摄像头画中画 / 1/3 柔光人像**：支持内置、外接、接力与虚拟摄像头，自动做 `sessionPreset` 降级兼容并处理权限拒绝提示。
- **可爱猫爪指针**：4 款款式可选并持久化，点击带波纹与按压回弹动画。
- **隐形提词器**：滚动触底自动停止、空闲零 Timer 占用、讲稿与滚速持久化至 `UserDefaults`；关闭按钮同步刷新窗口排除列表。
- **会议 / 直播纯净合成输出画面**：在 `SCStreamOutput` 回调内同步拷贝 BGRA 像素缓冲区避免复用池撕裂，后台线程 30fps 节流构建不可变 `CGImage` 渲染，可与本地录像并行。
- **实时分段落盘（`movieFragmentInterval = 2s`）与异常策略**：毫秒级不重名落盘至桌面；流中断或 `⌘Q` 退出时自动封装保存；若 `AVAssetWriter` 本身进入 `.failed` 状态则保留异常前已分段落盘的部分文件而非删除。

## 编译与签名说明

环境要求：macOS 14.0+、Xcode 15+ 或 Xcode Command Line Tools。

```bash
cd Maclip
chmod +x build_app.sh

# 方式一：本地快速测试（ad-hoc 签名，注意：每次重编 CDHash 会变化，TCC 录屏权限需重新勾选）
./build_app.sh

# 方式二：推荐 — 指定固定开发证书（重编后保留 macOS TCC 权限记忆）
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./build_app.sh

# 方式三：对外分发 — 使用 Developer ID 证书并开启 Hardened Runtime，再用 notarytool 公证
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build_app.sh
```

运行：`open dist/Maclip.app`（点击菜单栏图标可切换显示工具栏、切换显示器或退出应用）。
