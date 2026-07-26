# 主线程阻塞 / 0x8BADF00D 调试经验

## 已踩过的坑（2026-07-26）

- **`PHAsset.exifCaptureDate` 是同步阻塞实现**（`Extensions.swift`）：内部用 `DispatchSemaphore.wait()` 等 `PHImageManager.requestImageData` 回调。**在 MainActor / 主线程调用会立即死锁**——回调永远等不到主线程，10 秒后 iOS 看门狗 SIGKILL（bug_type 309, namespace FRONTBOARD, 0x8BADF00D）。
- **`fullImageData()` 同样的模式**：`isSynchronous = true` + semaphore.wait()，也必须在后台线程调。
- **修法**：调 `exifCaptureDate` / `fullImageData` 一律包 `Task.detached { ... }.value`，或走 `ScanViewModel.fetchExifCaptureDateOffMain(localIdentifier:)`。
- **Swift 并发超时对死锁无效**：`Task.detached` + `Task.sleep` 在主线程死锁时不会执行（cooperative pool 饥饿 + MainActor.run 永远排队）。要诊断主线程死锁只能用 GCD + `DispatchQueue.main.async` 探测 + `print()` 输出到 Xcode Console。
- **UI 超时也无效**：主线程死了，任何 `DispatchQueue.main.async { update UI }` 都永远不会执行——错误浮层、按钮回调、状态刷新全部失灵。唯一可靠诊断是把信息 print 到 stderr/console，或事后取 `.ips` 崩溃报告。

## 取设备 .ips 崩溃报告的方法

```bash
# 列出
xcrun devicectl device info files --device <UDID> --domain-type systemCrashLogs | grep <AppName>
# 拉下来（--destination 必须是文件路径，不能是目录）
xcrun devicectl device copy from --device <UDID> --domain-type systemCrashLogs \
  --source '<AppName>-YYYY-MM-DD-HHMMSS.ips' --destination /tmp/foo.ips
# 解析（第一行是 metadata JSON，第 2 行起是 body JSON）
tail -n +2 /tmp/foo.ips > /tmp/body.json
python3 -c "import json; d=json.load(open('/tmp/body.json')); print(d['termination'])"
```

主线程栈：`d['threads'][0]['frames']`，配合 `d['usedImages'][i]['name']` 解析 imageIndex。

## 真机调试常用命令

- 设备列表：`xcrun devicectl list devices`
- 列进程：`xcrun devicectl device info processes --device <UDID> --json-output /tmp/p.json`
- 这台 macOS 没有 `log stream --device`，也没有 `idevicesyslog`（未装 libimobiledevice），只能用 .ips 事后分析。

## 测试

- 单元测试：`make test-unit`（iPhone 17 Pro 模拟器，54/54 截至 2026-07-26）。
- TDD 必须先写失败测试、看到红、再写最小实现。
