# HoloTree

基于 [Ghostlight](https://github.com/nyllon-software/ghostlight) 折叠屏离轴裸眼 3D 渲染与眼动追踪引擎打造的 **iPhone Duo** 原生 3D 圣诞树摆件应用（Swift 6 + Metal，最高 120 Hz，零第三方依赖）。

## 核心特性

- **折叠双屏裸眼 3D**：将笔记本姿态展开的 iPhone Duo 建模为上半立墙与下半水平桌面，结合前置摄像头 3 级降级眼动追踪与 Kooima 离轴非对称投影，让 3D 圣诞树立体悬浮在折痕前方的纯黑 OLED 舞台上。
- **精致 3D 程序化圣诞树**：10 层错落有机的下垂松枝树冠（逐顶点针尖微霜/微金过渡）、鎏金底座、双螺旋彩带、高光金属彩球、约 116 颗自发光彩灯串与加法辉光光晕、8 角刻面伯利恒之星与跨折痕 3D 星芒、树底蝴蝶结礼盒，支持在黑曜石地板上投射软阴影与镜面倒影。
- **双外观与三套配色**：一键切换「写实实体 / 科幻全息」，内置「经典红金 / 冰雪蓝银 / 暖金香槟」三套配色与四种灯光秀（星光闪烁 / 温柔呼吸 / 螺旋流动 / 温暖常亮）。
- **跨折痕 3D 飘雪与悬浮祝福牌**：支持 3D 空间立体飘雪与可自定义文字的悬浮 3D 祝福标牌。
- **圣诞八音盒氛围音**：纯 Swift 合成的柔和钢片琴/八音盒（默认静音，按需一键开启）。
- **桌面摆件交互与 LiveContainer 兜底**：仅下半水平屏响应旋转/缩放/控制栏，提供一键隐藏全部按钮的“纯净摆件模式”并保持常亮；诊断面板内置手动折叠角与折痕切分兜底开关，兼容 LiveContainer 或 iloader 安装。

## 安装说明（LiveContainer / iloader）

1. 从 GitHub Actions 的最新构建产物中下载 `HoloTree-unsigned.ipa`。
2. **LiveContainer**：直接导入 `.ipa` 并保持自动重签开启；建议使用全屏单应用模式启动，并关闭 `Spoof SDK Version`。若宿主版本未透传 iPhone Duo 折叠特性，可在应用内「设置 → LiveContainer / 手动折叠兜底」中开启手动折叠角与折痕分割。
3. **iloader / SideStore**：直接选择该 `.ipa` 签名安装即可。

## 构建环境

- 需要 Xcode 27.1+ 及对应 iOS 27.1+ SDK（本仓库通过 GitHub Actions `xcode-27` 自动选用最高可用 Xcode 27.x SDK 构建并运行 iPhone Duo 模拟器单元测试）。
