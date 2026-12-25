# DYDebugKit UI 设计参考

本轮打开 Apple Human Interface Guidelines 与 Pulse 项目页面，用于选取通用交互原则。实现没有复制 Pulse 的界面截图或资源。

## Apple Human Interface Guidelines

https://developer.apple.com/design/human-interface-guidelines/

应用到：系统字体与动态字级、SF Symbols、系统分组背景和语义颜色、可读的触控尺寸、辅助功能标签、减弱动态时取消入场动画。

## Pulse

https://github.com/kean/Pulse

项目说明将其定位为 Apple 平台本地日志与网络请求检查工具，采用原生 SwiftUI 视图。这里借鉴的是诊断工具的信息分层：选取范围、当前状态、结果核对与分享动作分开呈现。

## 本项目设计结果

- 面板：底部卡片、遮罩、当前 App 上下文、明确范围选择；高度跟随内容，窄屏与大字模式可滚动。
- 任务：独立显示准备、写入、打包、完成状态。只有来源提供总量时才显示数值进度。
- 结果：显示实际 ZIP 大小、文件数、截图状态及可恢复的缺项信息。
- 悬浮入口：原生渐变圆按钮，支持拖动吸附、安全区钳制、记住位置和 VoiceOver。
- 设置：按名称或 Bundle ID 搜索，全部/已选筛选，分组索引，固定保存入口与原子设置提交反馈。
- 隐私：截图逐次选择且默认关闭；设置面板和插件共用同一目标资格规则。
