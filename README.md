# DouyinVCam 0.0.6

DouyinVCam 是面向抖音 iOS 的视频通话虚拟摄像头插件，由开源项目
[WeChatVCam](https://github.com/5hux1n/WeChatVCam)（微信版）移植而来。
你可以从相册选择本地视频，在抖音私信视频通话中用它替换摄像头画面。
抖音内的悬浮按钮（三指双击显示/隐藏）可打开设置，调整画面适配、旋转和发送镜像。
iOS 系统设置也提供核心开关和选片入口。
抖音「设置」页顶部也有入口：优先以原生方式往设置页的数据模型
（AWESettingsViewModel 的 sectionDataArray）里注入一节「抖音虚拟视频」
（与 DY778 等插件同法），注入不成功时才退回在列表头部叠一张入口卡片。

## 与微信版的区别

核心换帧机制与宿主 App 无关（运行时动态 hook 采集 delegate 的
`captureOutput:didOutputSampleBuffer:fromConnection:`），予以保留。
微信版中针对微信私有类的部分在抖音里没有对应类，已摘除：

- 麦克风 PCM 替换（AUAudioDevice / VOIPMgr / VOIPCSMgr / MMConfSDKAudioMgr）
- 本地预览镜像修正（XImageViewRenderer / VoIPMPFlutterTextureManager）

因此抖音版 v1 **只替换画面**。AVCapture 音频 delegate 路径的原声混音
（VCAudioMixer）保留在代码中，但抖音视频通话走字节自研 RTC，
采集是否经过 AVCaptureVideoDataOutput delegate 只能真机验证，
第一版可能出现「画面换了、声音还是麦克风」的情况。**本版本未经真机验证。**

## 安装测试包

只提供 Rootless（无根）包：`com.sahil.douyinvcam_0.0.6_iphoneos-arm64.deb`，
安装后重新启动抖音。插件要求 iOS 15.0 或更新版本。

## 从源码构建

在 macOS 安装 Theos、iPhoneOS 16.5 SDK 和 ldid：

```sh
export THEOS=~/theos
export THEOS_PACKAGE_SCHEME=rootless
make package
```

或用 `sh scripts/build-all.sh`（只构建 rootless）。GitHub Actions 亦可自动构建
（.github/workflows/build.yml，手动触发）。
