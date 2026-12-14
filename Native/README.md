# VanishCam Beta 2.9

[简体中文使用说明](../README.md) · [English guide](../README_EN.md) · [Download for Apple silicon](https://github.com/karikwang/vanish_cam_macos/raw/refs/heads/main/release/VanishCam-Beta-2.9.zip)

## 从源码编译 / Build from source

在 Mac 上安装 Xcode Command Line Tools，下载或克隆仓库后，在仓库根目录运行下面的命令。

Install Xcode Command Line Tools on your Mac, then run these commands from the repository root.

```sh
cd Native
bash test.sh
bash build-preview.sh
open "build/VanishCam Beta 2.9.app"
```

脚本会按当前 Mac 的架构编译，在 `Native/build/` 生成临时签名的 App 和 ZIP。最低系统版本为 macOS 13。编译和日常使用都不需要 Python。

The script builds for the current Mac’s architecture and writes an ad hoc signed app and ZIP to `Native/build/`. The deployment target is macOS 13. Building and running the app requires no Python installation.

## 测试 / Tests

`test.sh` 用模拟手势和合成画面检查四种特效、手势触发、启动预览、相机列表变化和视频缓冲区。白边测试会对比整帧过渡和叠加特效后的画面。还会模拟 OBS 连接与重试、人声连续传输、音效开关、音量调节和回读。测试不会启用实体摄像头或麦克风。要确认本机的 OBS 和 BlackHole 连接，请在「更多」里点「暂停采集」，再打开同一菜单，分别运行两项 5 秒检测。

`test.sh` uses synthetic frames and hand landmarks to test all four effects, gesture triggers, automatic startup, camera list changes and video buffers. The edge tests run with and without overlays. The suite also simulates OBS connection and retry, continuous microphone audio across 1,000 effects toggles, gain changes and audio loopback. It leaves the physical camera and microphone off. To check OBS and BlackHole on your Mac, pause capture and run both five-second checks under **更多** (More).

## 项目结构 / Project layout

- [App](./App/) 包含相机采集、手势识别、画面合成、视频输出和音频输出。The macOS app handles capture, gestures, rendering, video output and audio mixing.
- [Camera](./Camera/) 和 [Shared](./Shared/) 包含开发中的相机扩展及共享代码。The standalone camera extension is still in development. The downloadable beta uses OBS Virtual Camera and does not install its own extension.
- [Resources](./Resources/) 包含音效、图标、木桩和瞬移速度线用的随机数表。The precomputed values in `teleport.bin` follow the seeds in [goku_effect.py](../goku_effect.py). Only regenerating the table with [generate_strokes.py](./Tools/generate_strokes.py) requires Python and NumPy.

独立相机扩展需要在 Xcode 里为 App 和扩展配置支持系统扩展的同一签名团队与 App Group。测试脚本会分别编译这两个目标，不验证扩展安装或注册。

To work on the standalone extension, open `VanishCam.xcodeproj` in Xcode. Configure both targets with the same signing team and App Group. The team must support system extensions. The tests compile both targets separately and do not install or register the extension.
