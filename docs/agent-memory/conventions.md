# my-body repo conventions

- 任何新增的 `make` 目标都必须同步更新 [README.md](../../README.md) 的「常用命令」表格，并在需要时追加使用说明小节（例如 `make screenshots`）。
- 新增或调整 Makefile 目标后，记得顺带检查依赖提示段落是否需要更新。
- `FullPhotoView`（`MyBody/Views/Detail/DetailView.swift`）是 DetailView 和 EditRecordView 共用的全屏看图组件；改一处即可覆盖两处。已内置缩放/平移（`ZoomablePhoto`）。
