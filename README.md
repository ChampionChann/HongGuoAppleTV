# HongGuoAppleTV

在 Apple TV（tvOS）上看红果短剧的**非官方原生客户端**。SwiftUI + AVKit + JavaScriptCore，复用上游 [ILikeVideo/HongGuoTV](https://github.com/ILikeVideo/HongGuoTV) 公开的客户端后端与播放算法资产。

**推荐安装路线：Xcode 免费 Apple ID 签名直装 + ATVLoadly 自动续签**，不需要 $99/年的 Apple Developer Program。

---

## 一、为什么是这条路线

| 路线 | 花钱 | 原生遥控器 | 结论 |
|---|---|---|---|
| TestFlight 发布 | ¥688/年 | ✅ | 必须加入 Apple Developer Program 并过 Beta 审核，放弃 |
| **Xcode 免费签名 + ATVLoadly 续签** | **0** | **✅** | **采用** |
| AirPlay 投网页版 | 0 | ❌ | 临时可用，手机要常亮 |
| WebView 壳侧载 | — | — | tvOS 无 Safari / 不支持 WebKit，系统层面不可行 |

`hongguoweb.curatedlifefinds.com` 提供的是 PC 网页版和桌面浏览器插件，没有任何 tvOS 安装包；浏览器方案只能投屏，不能侧载。

## 二、安装步骤

### 1）首次安装：Xcode 直装（约 10 分钟）

1. **Apple TV 进入配对**：`设置 → 遥控器和设备 → 遥控器 App 与设备`，停留在这个界面。
2. **Mac 配对**：Xcode → `Window → Devices and Simulators`，同一局域网下在 `Discovered` 里选中你的 Apple TV，输入电视上显示的配对码。
3. **登录 Apple ID**：Xcode → `Settings → Accounts` 登录一个普通 Apple ID（建议**非主力小号**）。
4. **打开签名**：用 Xcode 打开 `HongGuoAppleTV.xcodeproj` → Target `HongGuoAppleTV` → `Signing & Capabilities` → 勾选 `Automatically manage signing`，Team 选你的 Personal Team；如 Bundle ID 冲突，把 `com.championchann.HongGuoAppleTV` 改成自己账号下唯一的标识。
5. **运行**：工具栏运行目标选你的 Apple TV，点 ▶ Run。首次可能需要同 Apple ID 的 iPhone 收一次验证码。

> 免费账号签名的证书/描述文件 **7 天过期**，过期后 App 打不开，需重新签名安装。

### 2）长期免维护：ATVLoadly 自动续签

[bitxeno/atvloadly](https://github.com/bitxeno/atvloadly) 会在到期前自动重签，并支持追 GitHub Releases 自动更新 App：

- **macOS 桌面版（15+）**：`brew install --cask bitxeno/tap/atvloadly`
- **Docker / NAS**：按官方仓库的 `docker-compose.yml` 部署在局域网常开设备上
- 打开它的网页，按提示与 Apple TV 配对、登录同一个 Apple ID
- 添加本仓库的 Releases 作为更新源（或手动上传 `HongGuoAppleTV-unsigned.ipa`）

之后每次本仓库自动同步上游产出的新 IPA，ATVLoadly 会自动续签并更新电视上的 App。

> 免费 Apple ID 限制：最多 10 个 App ID、同时激活 3 个 App。系统大版本升级后需重新配对；新 tvOS 版本（如 tvOS 27）可能不被 ATVLoadly 第一时间支持，建议关闭 Apple TV 自动更新。

## 三、上游更新如何自动同步到 Apple TV

```
GitHub Actions（每 6 小时 / 手动触发）
  → 检查 ILikeVideo/HongGuoTV 最新 release
  → 更新 release.json、从 release APK 提取当前播放算法、按需从 Tizen .wgt 重新提取签名库
  → build 号 +1、重新生成 pbxproj、commit + tag v1.0.N
  → macOS runner 编译出未签名 tvOS IPA 并发布到本仓库 Releases
  → ATVLoadly 追 Releases 自动安装 + 自动续签
```

- `scripts/sync_upstream.py`：读取上游最新 release，下载 `release.json` → `Resources/upstream.json`；**若 Android TV APK 变化，从 `assets/algorithms/builtin.json` 提取当前播放算法 → `Resources/algorithm.json`**（这是上游最频繁更新的部分；算法过时会被官方接口以「HTTP 200 + 空响应体」拒绝）；若 Tizen web 包变化（新稳定版已不带 WGT，会回扫最近含 WGT 的 release），调用 `scripts/extract_upstream_assets.py` 重新提取 `sign-lib.js` / `algorithm-worker.js`；更新 `.sync-state.json` 的 build 号与算法版本。
- `tools/gen_xcodeproj.py`：按目录内容确定性生成 `project.pbxproj`，版本号从 `.sync-state.json` 读取。
- `sync-upstream.yml`：只在**上游确有变化**时才 commit / 发版；`build-ipa.yml`：代码变动时编译校验并上传 artifact。
- 若以后有了付费开发者账号，可在 `build-ipa.yml` 里加一个可选的 TestFlight 上传 job（当前默认不包含）。

## 四、功能

- 推荐 / 榜单 / 收藏 三个内容页，卡片式焦点导航，Siri Remote 可用
- 作品详情：简介、集数网格、收藏、继续观看（本地记录进度）
- 播放：AVPlayerViewController 原生播放条、拖动进度、音轨/字幕菜单、播完自动下一集
- 取源链路：上游 `transport` 代理 + 请求签名 + 匿名播放身份登记 + 片源解密，全部在 JavaScriptCore 中执行上游纯计算模块

## 五、已知限制与风险

- 依赖上游后端（`tv-admin.curatedlifefinds.com`）与官方接口的可用性；上游改签名/算法时，需等本仓库自动同步出新版本。
- 7 天签名有效期（免费账号），靠 ATVLoadly 续签；tvOS 27 上未做实机验证。
- 部分加密片源可能超出 AVPlayer 直接播放的能力，会提示「没有可播放片源」。
- 搜索框是**当前页内筛选**，暂无全站搜索、账号、云端书架。
- 收藏与观看进度仅存在本机 `UserDefaults`。
- 本仓库不含任何影视内容，不托管、不分发、不绕过版权保护措施；详见 [DISCLAIMER.md](DISCLAIMER.md)。

## 六、本地构建

```bash
python3 tools/gen_xcodeproj.py
xcodebuild -project HongGuoAppleTV.xcodeproj -target HongGuoAppleTV \
  -configuration Release -sdk appletvos \
  SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
mkdir -p ipa/Payload
cp -R build/Release-appletvos/HongGuoAppleTV.app ipa/Payload/
(cd ipa && zip -qr HongGuoAppleTV-unsigned.ipa Payload)
```

产物 `ipa/HongGuoAppleTV-unsigned.ipa` 是**未签名**包，供 Xcode 免费签名或 ATVLoadly 重签使用。

## 七、目录结构

```
HongGuoAppleTV/
├── App/          SwiftUI 界面、状态、播放器桥
├── Core/         配置、JavaScriptCore 桥、后端客户端、模型、取源编排
├── Resources/    上游提取的 JS 资产、jsc-shims.js、版本元数据
├── tools/        Xcode 工程生成器
├── scripts/      上游资产提取与自动同步脚本
└── .github/      Actions：同步发版、IPA 编译
```

`jsc-shims.js` 是关键兼容层：tvOS 没有 WebKit，JavaScriptCore 缺少 `AbortSignal` 等 Web API，且原生 `atob` 会把 base64 的 `=` 填充解成 NUL 字节，导致上游算法自检失败；这里做了最小补齐与修正。
