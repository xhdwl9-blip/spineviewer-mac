# Spine 预览 Mac

用于浏览本地 Spine 素材的 Apple Silicon macOS 应用。安装包在仓库的 Releases 页面。

- 从 Finder 把文件夹拖到左侧素材栏，可递归扫描并搜索模型。右键可定位文件或复制路径。
- 支持 JSON、SKEL 和内容为骨骼数据的部分 `.txt` / `.bytes` 文件。JSON 可搭配图集或散图预览。
- 画布支持滚轮缩放、左键拖动平移、双击复位，并可按当前取景导出透明 PNG 或 GIF。GIF 默认录制当前动画 3 秒，12 帧/秒。
- 已验证 Spine 3.2、3.4–3.8 和 4.0–4.3 的样例。只有 `.spine` 工程的素材需先从 Spine 编辑器导出。

## 本地构建

在 Apple Silicon Mac 上安装 Xcode Command Line Tools 和 .NET 8 SDK，然后运行：

```sh
./build.sh
```

构建默认会从 [SpineViewer](https://github.com/ww-rm/SpineViewer) 获取固定提交的旧版运行时源码，将签名后的应用和 DMG 保存到 `.build/`。如已下载对应版本源码，可通过 `SPINEVIEWER_SOURCE` 传入目录。若 `dotnet` 不在 PATH，可通过 `SPINE_DOTNET` 指定可执行文件。

旧版骨骼解析复用 SpineViewer 中的 Spine C# 运行时。应用内的 Spine 运行时及其许可证可在 `app/SpineViewer Mac.app/Contents/Resources` 查看。使用条件以相应的 Esoteric Software 许可证为准。
