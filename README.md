# MacTortoiseSVN

<p align="center">
  <img src="Sources/MacSVNWorkbench/Resources/MacTortoiseSVNIcon.png" alt="MacTortoiseSVN" width="120">
</p>

<p align="center">
  <strong>
    <a href="#english">English</a> · <a href="#中文">中文</a>
  </strong>
</p>

---

# English

A native macOS SVN client inspired by TortoiseSVN, rebuilt around macOS app, extension, sandbox, and process-boundary constraints.

Not just a Windows UI clone — a fast standalone SVN workbench, thin Finder integration, cached badge status, and a service-oriented backend that handles large working copies without making Finder do heavy work.

## Download

[Download Latest Release](https://github.com/MorningStar-Lu/MacTortoiseSVN/releases/latest)

1. Download `MacTortoiseSVN.zip`, unzip and drag to `/Applications`
2. Grant file access permission on first launch
3. Enable MacTortoiseSVN in Finder Extensions. Click **Add Working Copy** in the workbench and choose the checked-out folder. Keep the workbench running for live badges on the current working copy.
4. For an HTTPS working copy, use **Actions → Connect to Repository…** to check access. Leave the username blank to try the saved SVN account. If macOS asks to let `svn` use a Keychain item, **Always Allow** lets subsequent SVN processes use that item. Verify any certificate fingerprint with a trusted source before saving it.

If the menu appears but badges are missing, another Finder extension may be handling the same folder. Try enabling MacTortoiseSVN first, then re-enable the overlapping extensions. The default cache holds up to 4,096 entries per working copy, prioritizing changes.

> Requires macOS 14+. The existing archive in `dist/` is arm64. Build from source below for the current Mac and the bundled SVN client.
>
> The workbench and XPC service use `Contents/Resources/bin/svn` in the app. To test a custom client, launch the executable with `MACSVN_SVN_BINARY` set to its absolute path.

## Features

- **Standalone Workbench** — Native SwiftUI macOS client for commit, update, log, browse, diff
- **Finder Overlay Badges** — File status icons (modified / added / conflicted / unversioned) displayed in the bottom-right corner of files and folders in Finder
- **Finder Context Menus** — Update, commit, add, compare, refresh or open in the workbench
- **Status Service** — FSEvents triggers a background status scan and refreshes visible badges from the SQLite cache
- **Rust Backend** — mtsvn-rs command bridge with safe svn invocation
- **Security Hardened** — `--` option terminators, parameterized SQL, audit token validation
- **Localization** — Chinese / English UI

## Architecture

```text
MacTortoiseSVN.app          Finder Sync Extension (.appex)
├── SwiftUI Workbench       ├── Badge reads from SQLite cache
├── Commit / Add / Diff     ├── Context menu commands
├── Status cache publish     └── Shared commands and status
└── SVNCore client

StatusServiceHost            Rust Core (mtsvn-rs)
├── FSEvents watcher         ├── svn_backend (command wrapper)
├── SQLite badge cache       ├── status_engine (badge pipeline)
└── Debounced refresh        └── Swift process bridge
```

## Build

Use Swift 6, the macOS SDK, Rust and Cargo. The first build downloads and verifies Apache Subversion 1.14.5, Serf 1.3.10, AWS-LC 5.19.0 and the CMake 3.31.10 build tool. It caches the tools in `.build/subversion` and signs the app locally. Integration tests use the cached `svnadmin`.

```sh
# Build, install in /Applications and register Finder Sync
./scripts/install_workbench_app.sh

# Tests
cargo test --locked --manifest-path rust/Cargo.toml
./scripts/test_swift.sh

# Build only
./scripts/build_workbench_app.sh
```

Ad-hoc builds share Finder commands and status in `~/Library/Application Support/MacTortoiseSVN/FinderSync/`. Builds signed with App Group access use the group container.

## Remaining Work

- Production signing and notarization
- Larger-scale performance and stress testing
- Native diff / merge UI
- Broader SVN backend coverage
- Stable IPC boundary between Swift and Rust

## License

Licensed under the **GNU AGPL v3** — see [LICENSE](LICENSE).

## Support

If this project helps you, sponsorship is welcome.

<p align="center">
  <img src="Docs/Assets/wechat-pay.png" alt="WeChat Pay" width="360">
</p>

---

# 中文

受 TortoiseSVN 启发的原生 macOS SVN 客户端，围绕 macOS 应用、扩展、沙盒和进程边界约束重新设计。

不只是 Windows UI 的克隆——快速的独立 SVN 工作台、轻量 Finder 集成、缓存状态 Badge、面向服务的后端，让大工作副本不会拖慢 Finder。

## 下载

[下载最新 Release](https://github.com/MorningStar-Lu/MacTortoiseSVN/releases/latest)

1. 下载 `MacTortoiseSVN.zip`，解压后拖入 `/Applications`
2. 首次打开需授权文件访问权限
3. 在系统设置的“访达扩展”中启用 MacTortoiseSVN。点击工作台的「添加工作副本」（Add Working Copy），选择已检出的目录。保持工作台运行，当前工作副本的角标会随文件变化自动刷新。
4. 对于 HTTPS 工作副本，选择「操作 → 连接仓库…」检查访问权限。用户名留空可使用 SVN 保存的账号。如果 macOS 询问是否允许 `svn` 访问钥匙串，选择「始终允许」可让后续 SVN 命令使用该凭据。如遇证书提示，请先通过可信渠道核对指纹，确认一致后再保存。

如果右键菜单可用但角标消失，可能有其他访达扩展同时接管了该目录。可以先启用 MacTortoiseSVN，再重新启用监控同一目录的其他扩展。每个工作副本默认缓存最多 4096 项，优先显示变更。

> 需要 macOS 14+。仓库原有的 `dist/MacTortoiseSVN.zip` 是 arm64 版本。下方脚本会为当前 Mac 构建带内置 SVN 的应用。
>
> 工作台与 XPC 状态服务共用应用内的 `Contents/Resources/bin/svn`。调试其他版本时，可在启动应用可执行文件前将 `MACSVN_SVN_BINARY` 设为指定客户端的绝对路径。

## 功能特性

- **独立工作台** — 原生 SwiftUI macOS 客户端，支持提交、更新、日志、仓库浏览、Diff
- **访达文件状态标识** — 绿色勾表示正常，M 表示已修改，+ 表示已添加，! 表示冲突，? 表示未纳管。缓存优先保留变更项。
- **访达右键菜单** — 支持更新、提交、添加、比较、刷新和打开工作台
- **状态服务** — FSEvents 触发后台扫描，通过 SQLite 缓存更新可见文件的角标
- **Rust 后端** — mtsvn-rs 命令桥，安全的 svn 命令调用
- **安全加固** — `--` 选项终止符、参数化 SQL、审计令牌校验
- **本地化** — 中文 / 英文界面

## 架构

```text
MacTortoiseSVN.app          Finder Sync 扩展 (.appex)
├── SwiftUI 工作台           ├── 从 SQLite 缓存读取 Badge
├── 提交 / 添加 / Diff       ├── 右键菜单命令
├── 状态缓存发布              └── 共享命令和状态
└── SVNCore 客户端

StatusServiceHost            Rust 核心 (mtsvn-rs)
├── FSEvents 监听器           ├── svn_backend（命令包装）
├── SQLite Badge 缓存         ├── status_engine（Badge 管道）
└── 合并文件事件后刷新         └── Swift 进程桥
```

## 构建

准备好 Swift 6、macOS SDK 和带 Cargo 的 Rust 工具链。首次构建会下载并校验 Apache Subversion 1.14.5、Serf 1.3.10、AWS-LC 5.19.0 的源码和 CMake 3.31.10 构建工具，编译结果缓存到 `.build/subversion`。应用在本地签名，集成测试使用同步构建的 `svnadmin`。

```sh
# 构建、安装到 /Applications 并注册访达扩展
./scripts/install_workbench_app.sh

# 运行测试
cargo test --locked --manifest-path rust/Cargo.toml
./scripts/test_swift.sh

# 仅构建应用
./scripts/build_workbench_app.sh
```

本地临时签名（ad-hoc）版本通过 `~/Library/Application Support/MacTortoiseSVN/FinderSync/` 共享访达命令和状态。签名具备 App Group 权限时使用群组容器。

## 待完成

- 正式签名与公证
- 大规模性能与压力测试
- 原生 Diff / Merge 界面
- 更完整的 SVN 后端覆盖
- Swift 与 Rust 之间稳定的 IPC 边界

## 开源协议

本项目基于 **GNU AGPL v3** 开源，详见 [LICENSE](LICENSE)。

## 支持项目

如果这个项目对你有帮助，欢迎赞助。

<p align="center">
  <img src="Docs/Assets/wechat-pay.png" alt="微信支付" width="360">
</p>
