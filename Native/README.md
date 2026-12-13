# VanishCam for macOS · Swift 预览版

本目录是 macOS 13 及以上的原生版本。仓库根目录的说明和安装包对应 Python 版。

### 试用

打开 VanishCam Preview，选择摄像头，点击「打开摄像头」并允许相机访问。摄像头开启后默认只在本机预览。

保持机位固定，点「采集背景」，在 5 秒倒计时结束前离开画面。回来后按空格试试隐身和现身。打开「剪刀手触发」后，比出 V 字保持半秒，放下手再比一次。这个版本用整幅画面与空背景交叉淡化。

要在会议里测试，请先确认 OBS 30 或更高版本的虚拟摄像头扩展已启用。第一次使用可以打开 OBS，启动一次虚拟摄像机，按系统提示完成授权，停止虚拟摄像机并退出 OBS。随后在 VanishCam 的「画面输出」和会议软件的摄像头设置里都选 OBS Virtual Camera。切换物理摄像头后要重新采集背景并选择输出。关闭窗口会结束程序。

### 从源码构建

在完整仓库根目录运行 `bash Native/build-preview.sh`。需要安装 Xcode Command Line Tools。脚本会将当前 Mac 架构的本机签名版和压缩包放进 `Native/build`。

### 独立摄像头扩展

用 Xcode 打开 `Native/VanishCam.xcodeproj`，给 VanishCam 和 Camera 两个目标选择同一支持系统扩展的开发团队。宿主应用使用 System Extension 和 App Groups，摄像头扩展使用同一个 App Group。团队前缀由签名配置填入。若需要改 Bundle ID，请同步更新 Shared/Video.swift、两个目标的签名设置和 App Groups。

扩展版将 Camera 嵌入主程序，使用 1280 × 720 BGRA 视频流。安装签名并满足系统分发要求的应用后，在「应用程序」中启动，点击「启用扩展」并按系统提示批准。随后在两个应用里都选择 VanishCam Camera。需要卸载扩展时先点击「移除扩展」。

当前已在 Apple Silicon 上用 swiftc 编译主程序和扩展。Xcode 构建、系统扩展激活和会议端的实际视频输出仍待验证。
