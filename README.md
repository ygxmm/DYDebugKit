# DYDebugKit

面向获准调试应用的 iOS 诊断工具：悬浮入口、页面快照、类头文件导出和本地 ZIP 分享。

## 构建

需要 Theos：

```sh
make clean package FINALPACKAGE=1
```

首次安装默认注入系统设置 `com.apple.Preferences`，用于确认插件已加载。插件进入目标 App 后会自动显示悬浮入口，不需要双指长按；仍可在系统设置的 DYDebugKit 面板选择任意允许的 App。完全退出并重开目标 App 后生效。SpringBoard 和 App Extension 不会启用探针。

## 使用

- 插件启动后自动显示悬浮入口。可拖动入口；位置会贴近安全区边缘并记住。
- 选择“当前页面”或“全部类”。截图默认关闭，仅在当前页面模式单独开启。
- 生成期间可收起面板；任务会继续，点悬浮入口可查看进度。
- 生成完成后先核对范围、文件数和 ZIP 大小，再手动分享或丢弃。
- 分享完成或取消后清理该任务文件。设置修改需显式保存，并重开目标 App 才生效。

页面包包含树、控制器、页面文本、探针和本页类头文件；即使不附截图，页面文字仍可能带隐私信息。截图仅在目标和同场景窗口尺寸、遮盖区域均通过校验时写入；无法确认时本次不附图。导出错误详情不会包含底层异常原文。

## 界面参考

新面板参考 Apple Human Interface Guidelines 的原生排版、可访问性与深浅色规则，并参考 Pulse 的日志工具层次；布局、插图和交互为本项目重新实现。

- https://developer.apple.com/design/human-interface-guidelines/
- https://github.com/kean/Pulse
