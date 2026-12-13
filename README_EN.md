# VanishCam for macOS

[简体中文](./README.md) · English

If you need to step away from a video call, you could always turn off your camera. Or you could borrow Goku’s Instant Transmission trick from *Dragon Ball*.

VanishCam takes a picture of the room while you’re out of frame. Sit back down, put your index and middle fingers together and touch them to your forehead for one second. You disappear, leaving an empty chair on screen. Lower your hand and repeat the gesture to come back.

[Download VanishCam Beta 2.5](https://github.com/karikwang/vanish_cam_macos/raw/refs/heads/main/release/VanishCam-Beta-2.5.zip) · [Swift source](./Native/)

The download is for Apple silicon Macs running macOS 13 or later. The ZIP contains the app and both sound effects. You won’t need Python. This beta is ad hoc signed and hasn’t been notarized by Apple. If macOS blocks the download, you can [build it from source](./Native/README.md).

The app’s controls are in Chinese. The steps below include the labels you’ll see on screen.

## Getting started

### 1. Capture the empty room

1. Unzip the download and open `VanishCam Beta 2.5.app`. Choose a camera, click **打开摄像头** (Open camera) and allow camera access when prompted.
2. Leave the video output on **仅本机预览** (Local preview). Hold the camera steady, click **采集背景** (Capture background) and step out of view before the five-second countdown ends.
3. Once the countdown ends, sit back down and press Space. You should see the empty chair. Press Space again to come back.

If you’re using an iPhone, look for **连续互通** (Continuity Camera) next to its name in the camera list. Mount the phone before capturing the background. Even a small shift can make the desk or door frame jump when you disappear.

### 2. Try a gesture

While you’re visible, choose an effect and turn on **手势识别** (Gesture recognition). Lower your hands after each gesture, then repeat it to come back.

| Effect | Gesture |
| --- | --- |
| 渐变隐身 · Fade | Make a V sign. |
| 替身术 · Substitution | Press your palms together so the camera can see both hands. |
| 粒子消散 · Particles | Make a V sign. |
| 瞬间移动 · Instant Transmission | Touch your forehead with your index and middle fingers held together for one second. |

That’s all you need for a local preview. To let people on a call see the effect too, follow the next step.

### 3. Use it on a call

1. Install [OBS Studio](https://obsproject.com/). If OBS Virtual Camera isn’t available yet, open OBS, start the virtual camera once and allow the extension when macOS prompts you. Stop the virtual camera and **quit OBS**, leaving the extension installed.
2. After capturing the background in VanishCam, set **画面输出** (Video output) to `OBS Virtual Camera`. You can skip window capture in OBS.
3. Choose `OBS Virtual Camera` in your meeting app’s video settings as well. Try disappearing and coming back in the preview before joining a call.

If the meeting app still has your built-in camera or iPhone selected, other people will see the unprocessed feed. The two sound effects play on your Mac. The virtual camera carries video only.

## Keyboard shortcuts

With VanishCam in front, press Space to toggle visibility, or use `V` to disappear and `R` to return. Press `T` for gesture recognition, `C` to switch cameras, `W` to capture a new background, `F` for full screen and `Q` to quit.

To keep your meeting window in front, enable **全局快捷键** (Global shortcuts). Use `⌘ ⇧ T` to toggle gesture recognition and `⌘ ⇧ C` to switch cameras.

## Troubleshooting

| What you see | What to try |
| --- | --- |
| You’re still in the picture after disappearing | Press `W` and stay out of frame until the countdown ends. You might have been in the background shot. |
| A bright outline or double image | Beta 2.5 blends whole frames to reduce the outline. Capture a new background if the camera moved or the lighting changed. |
| Your iPhone is missing | The camera list updates automatically. Check [Apple’s Continuity Camera requirements](https://support.apple.com/en-us/102546) or try a USB cable. |
| The video stopped after switching cameras | Switching cameras or taking a new background shot resets the output to local preview. Capture the background, then select `OBS Virtual Camera` again. |
| You’re unsure whether the meeting app is receiving video | Close the physical camera in VanishCam. Click **向虚拟相机输出 90 秒测试图** to send a 90-second test pattern. Look for changing bars and squares in the meeting preview. |

## Source and earlier versions

The [Native directory](./Native/) contains the Swift source, tests and build instructions for Beta 2.5. The `VanishCam.app` at the repository root and the [DMG](./release/VanishCam_macOS.dmg) still contain the Python version. See the [original instructions](https://github.com/karikwang/vanish_cam_macos/blob/376d71ede953301c8c47e007514d548d60789f28/README_EN.md) if you use that version.

The original idea and implementation came from Nico Auriemma’s [vanish_webcam](https://github.com/Nicovic17/vanish_webcam). See [LICENSE](./LICENSE) for the code license. Rights to the audio clips and the anime works belong to their respective owners.
