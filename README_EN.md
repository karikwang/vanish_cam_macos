# VanishCam for macOS

[简体中文](./README.md) · English

If you need to step away from a video call, you could always turn off your camera. Or you could borrow Goku’s Instant Transmission trick from *Dragon Ball* 🤓

VanishCam takes a picture of the room while you’re out of frame. Sit back down, put your index and middle fingers together and touch them to your forehead for one second. You disappear, leaving an empty chair on screen. Lower your hand and repeat the gesture to come back.

[Download VanishCam Beta 2.8](https://github.com/karikwang/vanish_cam_macos/raw/refs/heads/main/release/VanishCam-Beta-2.8.zip) · [Swift source](./Native/)

The download is for Apple silicon Macs running macOS 13 or later. The ZIP contains the app and both sound effects. You won’t need Python. This beta is ad hoc signed and hasn’t been notarized by Apple. If macOS blocks the download, you can [build it from source](./Native/README.md).

The app’s controls are in Chinese. The steps below include the labels you’ll see on screen.

## Getting started

### 1. Capture the empty room

1. Unzip the download, open `VanishCam Beta 2.8.app` and choose your camera. VanishCam prefers your Mac’s built-in microphone. To use a headset mic, choose it under **更多** (More) first.
2. Click **打开摄像头** (Open camera) and allow camera access. If BlackHole 2ch is installed, VanishCam also requests microphone access. Once you grant it, opening the camera sends your voice to BlackHole.
3. Keep the camera steady, click **采集背景** (Capture background) and step out of view before the five-second countdown ends. The preview stays on your Mac during the countdown. Once the background is ready, VanishCam turns on gesture recognition and sends video to OBS Virtual Camera automatically.
4. Sit back down and press Space. You should see the empty chair. Press Space again to come back.

If you’re using an iPhone, look for **连续互通** (Continuity Camera) next to its name in the camera list. Mount the phone before capturing the background. Even a small shift can make the desk or door frame jump when you disappear.

### 2. Try a gesture

While you’re visible, choose an effect. Lower your hands after each gesture, then repeat it to come back.

| Effect | Gesture |
| --- | --- |
| 渐变隐身 · Fade | Make a V sign. |
| 替身术 · Substitution | Press your palms together so the camera can see both hands. |
| 粒子消散 · Particles | Make a V sign. |
| 瞬间移动 · Instant Transmission | Touch your forehead with your index and middle fingers held together for one second. |

You can try the effects on your Mac without installing OBS or BlackHole. To share them on a call, follow the steps below.

### 3. Share video on a call

Install [OBS Studio](https://obsproject.com/), start the virtual camera once and allow the extension when macOS prompts you. Stop the virtual camera and quit OBS, leaving the extension installed. From then on, just open VanishCam. You can skip window capture in OBS.

Choose `OBS Virtual Camera` in your meeting app’s video settings. If you select your Mac’s built-in camera or your iPhone, other people will see the unprocessed video.

### 4. Let people hear the effects

Instant Transmission and Substitution both have sound effects. To share them on a call, install [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole).

1. In your meeting app, select `BlackHole 2ch` as the microphone and your headphones as the speaker. Keep your Mac’s audio output on your headphones too, so you don’t send the call audio back into the meeting.
2. Open the camera. Check that people can hear you, then try Instant Transmission. **发送音效** (Send sound effects) is on by default. The slider adjusts only the effects.
3. Turn off **发送音效** to send just your voice. Leave the meeting microphone set to `BlackHole 2ch` either way. To silence the effects on your Mac too, turn off **本机播放音效** under **更多**.

To mute yourself, use the mute button in your meeting app. Closing the camera in VanishCam or quitting the app stops audio transmission to BlackHole.

## Keyboard shortcuts

With VanishCam in front, press Space to toggle visibility, or use `V` to disappear and `R` to return. Press `T` for gesture recognition, `C` to switch cameras, `W` to capture a new background, `F` for full screen and `Q` to quit.

While the camera is open, `⌘ ⇧ T` toggles gesture recognition and `⌘ ⇧ C` switches cameras even when another app is in front. Closing the camera releases both shortcuts.

## Troubleshooting

| What you see | What to try |
| --- | --- |
| You’re still in the picture after disappearing | Press `W` and stay out of frame until the countdown ends. You might have been in the background shot. |
| A bright outline or double image | Capture a new background if the camera moved or the lighting changed. |
| Your iPhone is missing | The camera list updates automatically. Check [Apple’s Continuity Camera requirements](https://support.apple.com/en-us/102546) or try a USB cable. |
| The video stopped after switching cameras | Press `W` to capture a new background. Output resumes automatically. |
| You’re unsure whether the meeting app is receiving video | Close the physical camera in VanishCam. Choose **更多 → 发送 OBS 测试图 · 90 秒** to send a 90-second test pattern. Look for changing bars and squares in the meeting preview. |

Before a call, close the camera in VanishCam and open **更多**. With **发送音效** on, choose **检测人声和音效** to check your microphone and both effects. With it off, choose **检测人声** for a voice-only check. Speak during the five-second test. VanishCam checks the returning signal without saving a recording. Other apps listening to BlackHole can receive it, so end calls and recordings first.

## Source and earlier versions

The [Native directory](./Native/) contains the Swift source, tests and build instructions for Beta 2.8. The `VanishCam.app` at the repository root is the earlier Python version. See the [original instructions](https://github.com/karikwang/vanish_cam_macos/blob/376d71ede953301c8c47e007514d548d60789f28/README_EN.md) if you use that version.

The original idea and implementation came from Nico Auriemma’s [vanish_webcam](https://github.com/Nicovic17/vanish_webcam). See [LICENSE](./LICENSE) for the code license. Rights to the audio clips and the anime works belong to their respective owners.
