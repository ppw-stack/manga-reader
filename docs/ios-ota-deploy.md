# MangaReader 远程 OTA 安装与发版指南

本指南基于 **自有公网服务器（Docker Caddy + HTTPS）+ GitHub Actions / Mac 本地脚本 + SideStore + LocalDevVPN**，实现免付费 Apple 开发者账号（$99/年）、脱离数据线随时远程装包与更新。

> 文中 `<>` 包裹的内容均为占位符，请替换为你自己的服务器、域名与路径。仓库不包含任何真实服务器地址或凭据。

---

## 1. 服务器架构摘要（示例）

- **HTTPS 入口**：`https://<your-domain>/<random-path>/source.json`
- **Caddy 容器**：`<caddy-config-dir>`（示例：`/mnt/docker/caddy`；`caddy-alidns:2`，自动通过 AliDNS 签发并续期 TLS 证书）
- **文件挂载**：宿主机 `<ios-ota-dir>`（示例：`/mnt/docker/caddy/ios-ota`）以只读方式（`:ro`）挂载至容器 `/srv/ios-ota`
- **最小权限部署账号**：`<deploy-user>`（仅对 `<ios-ota-dir>` 具有读写权限，无 `sudo` 权限）
- **缓存与清理策略**：`*.json` 与 `*.ipa` 返回 `Cache-Control: no-cache, no-store, must-revalidate`；每次发版自动保留最近 3 个历史 `.ipa`

---

## 2. 配置 GitHub Actions Secrets（用于云端一键发版）

在 GitHub 仓库进入 **Settings → Environments → `deploy` → Environment secrets → Add environment secret**，添加以下 6 项：

| Secret 名称 | 说明 | 示例 / 获取方式 |
|---|---|---|
| `SERVER_HOST` | 公网服务器 IP 或域名 | `<your-server-ip-or-domain>` |
| `SERVER_PORT` | SSH 端口 | `22` |
| `SERVER_USER` | 最小权限部署用户名 | `<deploy-user>` |
| `SERVER_SSH_KEY` | 专用部署私钥全文 | 在本机执行 `cat ~/.ssh/<your-<deploy-user>-key>` 复制全部内容 |
| `SERVER_TARGET_DIR` | 服务器随机隔离目录绝对路径 | 查看本机 `.env.ota` 中的 `SERVER_TARGET_DIR` |
| `OTA_BASE_URL` | 公网 HTTPS 访问基础路径 | 查看本机 `.env.ota` 中的 `OTA_BASE_URL` |

> **安全提示**：`.env.ota` 已加入 `.gitignore`，请勿提交到 Git 仓库；私钥应使用专用部署账号并限制权限。

---

## 3. 首次在 iPhone 上部署 SideStore（使用当前 Mac）

仅首次需要 USB 数据线连接 Mac，完成后即可彻底脱离电脑。

1. **iPhone 安装并开启 LocalDevVPN**：
   - 使用外区 Apple ID 在 App Store 搜索下载 **LocalDevVPN**。
   - 打开点击 **Connect**，允许添加 VPN 配置，确认状态栏出现 VPN 图标。
2. **Mac 下载 iloader**：
   - 前往 [iloader.app](https://iloader.app) 或 [GitHub Releases (nab138/iloader)](https://github.com/nab138/iloader/releases) 下载安装 macOS 版 **iloader**。
3. **刷入 SideStore 与配对文件**：
   - 用数据线连接并解锁 iPhone，在手机上点击**信任此电脑**。
   - 打开 Mac 上的 **iloader**，登录你的免费 Apple ID（推荐使用备用账号），选中 iPhone 后点击 **Install SideStore (Stable)**，等待自动完成安装并写入配对文件。
4. **信任证书并开启开发者模式**：
   - iPhone 进入 **设置 → 通用 → VPN 与设备管理**，信任你的开发者证书。
   - 进入 **设置 → 隐私与安全性 → 开发者模式**，打开开关并重启手机。
5. **完成 SideStore 首次自我刷新**：
   - 拔掉数据线，保持手机连接 **Wi-Fi** 且 **LocalDevVPN 处于开启状态**。
   - 打开 SideStore，登录同一个 Apple ID，在 **My Apps** 点击 SideStore 右侧的 **7 DAYS** 完成首次自我刷新。

---

## 4. 订阅公网源与日常发版

### 4.1 首次添加订阅源
1. 保持 **LocalDevVPN 开启**，打开 **SideStore → Sources → 右上角 `+`**。
2. 粘贴你的公网源地址 `https://<your-domain>/<random-path>/source.json`（见本机 `.env.ota`）并确认。
3. 在源列表中点击 **MangaReader → Get** 完成安装；安装后即可关闭 LocalDevVPN。

### 4.2 日常发版（二选一）

#### 方式 A：本机 Mac 一键编译并推送（最快，不消耗 Actions 额度）
```bash
# 发布新版本（可附带更新说明）
RELEASE_NOTES="修复阅读器翻页与缓存优化" ./scripts/publish-ota.sh 1.0.1
```

#### 方式 B：GitHub Actions 云端发布（随时随地网页触发）
1. 将代码 `git push` 到 GitHub。
2. 在仓库进入 **Actions → Release iOS OTA → Run workflow**，填入版本号（如 `1.0.1`）和更新说明并运行。
3. 构建完成后，在 iPhone 临时打开 **LocalDevVPN**，进入 SideStore 下拉刷新并点击 **Update** 即可。

---

## 5. 7 天自动续签（iPhone 快捷指令自动化）

免费 Apple ID 签出的 App 每 7 天需续签一次（保留全部漫画与阅读记录）。建议配置无感自动续签：

1. 打开 iPhone **快捷指令 → 自动化 → 右上角 `+`**。
2. 选择 **特定时间**（例如每周日 03:00，或每天充电时）→ **立即运行**。
3. 依次添加 3 个动作：
   - **LocalDevVPN → Connect**（开启本地 VPN）
   - **SideStore → Refresh All Apps**（刷新全部应用）
   - **LocalDevVPN → Disconnect**（关闭本地 VPN，恢复日常网络/代理）
