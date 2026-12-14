<p align="center"><img src="docs/images/icon.png" width="112" alt="AutoDL监控器"></p>

<h1 align="center">AutoDL监控器</h1>

<p align="center">在桌面查看 AutoDL 实例和 GPU 余量，有空卡时收到提醒。</p>

<p align="center">
  <a href="https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/AutoDL-Monitor-1.5.1-mac-universal.dmg"><img src="https://img.shields.io/badge/macOS-下载%20DMG-21835A?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Mac 版"></a>
  <a href="https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/AutoDL-Monitor-1.5.1-win-x64.exe"><img src="https://img.shields.io/badge/Windows-下载%20EXE-0969DA?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows 版"></a>
</p>

<p align="center"><a href="#mac-guide">Mac 操作指南</a>　·　<a href="#win-guide">Windows 操作指南</a>　·　<a href="#faq">常见问题</a></p>

## 下载与安装

| 你的电脑 | 推荐下载 | 其他格式 |
| --- | --- | --- |
| macOS 15 及以上 · Apple 芯片或 Intel | [**下载 Mac 版 DMG**](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/AutoDL-Monitor-1.5.1-mac-universal.dmg) | [ZIP 压缩包](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/AutoDL-Monitor-1.5.1-mac-universal.zip) |
| Windows 10 / 11 · x64 | [**下载 Windows 安装包 EXE**](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/AutoDL-Monitor-1.5.1-win-x64.exe) | [免安装 ZIP](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/AutoDL-Monitor-1.5.1-win-x64-portable.zip) |

**Mac** 打开 DMG，把「AutoDL监控器」拖到「应用程序」文件夹。

**Windows** 运行 EXE 安装。使用免安装版时，请先解压整个 ZIP，再打开 `win-unpacked` 文件夹中的 `AutoDL监控器.exe`。

[查看 SHA-256 校验值](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.5.1/SHA256SUMS.txt) · Mac 版使用本地签名，未经 Apple 公证。Windows 版没有发布者签名。首次打开时系统可能提示安全警告。

本项目采用 [MIT 许可证](LICENSE) 开源。直接使用请选择上表中的安装包。开发者请查看[源码与构建](#源码与构建)。

[全部版本](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases) · [反馈问题](https://github.com/zhuhaoxiang1/AutoDL-Monitor/issues)

## 第一次使用

想在有卡时收到提醒？**登录 → 选择目标实例 → 确认自动开机已关闭 → 发送测试通知**。保持客户端运行，等目标主机出现符合要求的空卡即可。两端都可以给整个区域的某个型号订阅提醒。

> [!IMPORTANT]
> **开机、无卡开机、克隆和创建都可能产生费用。** 只想收提醒时，请关闭菜单栏或托盘里的「自动开机」。还要检查各区域的「克隆」「创建」规则，这两种任务单独控制。关闭窗口不会停止后台监控，也不会关停云端实例。

下图均从本地客户端的演示界面截取。账号、余额、实例和库存为示例数据。点击图片可查看大图。

<a id="mac-guide"></a>

## Mac 操作指南

[选择实例](#mac-target) · [通知设置](#mac-alerts) · [区域库存](#mac-stock) · [克隆与创建](#mac-orders) · [菜单栏](#mac-panel) · [账单](#mac-bill)

### 1. 登录并确认账号

首次启动时，在应用内的 AutoDL 登录页完成登录，客户端会自动连接。已有 Token 时也可点「使用 Token」→「粘贴」→「连接 AutoDL」。登录后进入 **设置 → 账号**。

![Mac 设置中的账号列表、切换和添加账号按钮](docs/images/mac-account.png)

- **添加账号** 打开另一个登录页。**切换** 改变当前查看的账号，其他账号仍可在后台监控。
- **铅笔** 修改本机显示名称。**垃圾桶** 移除该账号的本机登录记录，操作前先核对账号。
- **当前查看** 标记接下来要操作的账号。开机或创建前请再次核对。

<a id="mac-target"></a>

### 2. 选中要等卡的实例

打开 **监控台**，点标题右侧的实例名。图中选中的是 `rtx4090-lab`，位于北京 B 区，需要一张 RTX 4090。

![Mac 监控台的实例下拉框、目标主机空卡、区域选择和手动开关机](docs/images/mac-dashboard.png)

| 在哪里点 | 点了会怎样 |
| --- | --- |
| 顶部实例名 ▾ | 切换监控目标。下方会显示该实例所需卡数、主机和状态。 |
| 暂停监控 / 恢复监控 | 暂停或恢复后台监控与提醒。暂停不会关机。 |
| 右上角 ↻ | 立即刷新，查看最新状态。 |
| 区域名 / ＋其他区 | 切换正在浏览的库存。要换监控目标，仍需选择实例。 |
| 实例行的「无卡」 | 以无 GPU 模式启动，适合传文件、改环境。启动后确认状态为「无卡」。 |
| 开机 / 关机 | 手动启动或停止这一行的实例。关机前保存任务，并确认是否仍开启自动开机。 |

**读懂 2/8**　图中目标主机共有 8 张卡，当前空闲 2 张。这台实例只需 1 张，所以显示「发现空闲显卡」。库存会变动，出现空卡时仍可能被其他人租走。

<a id="mac-alerts"></a>

### 3. 先发一次测试通知

进入 **设置 → 提醒**，先点「允许通知」，在 macOS 中授权，再点「发送测试」。如果没有收到，检查系统设置里的「通知 → AutoDL监控器」。

![Mac 提醒设置，包含检查频率、通知权限、测试和余额阈值](docs/images/mac-settings.png)

- **1 秒 / 3 秒 / 5 秒** 设置目标主机的检查间隔，默认 3 秒。区域库存独立刷新。
- **余额不足提醒阈值** 选择希望被提醒的金额。图中选择了 ¥20。点 **刷新余额** 可重新获取余额。

<a id="mac-stock"></a>

### 4. 订阅某个区域的空卡

在监控台选好区域，向下滚到 **本区空闲显卡**。这个表列出普通资源池的型号，包括当前空卡为 0 的型号。

![北京 B 区库存，RTX 4090 合计空闲 4 张，单机最多 2 张。H800 暂无空卡](docs/images/mac-stock.png)

**示例：等一台有 4 张 RTX 4090 的机器。** 图中这一型号的「空闲卡」为 4，「台数」为 3，「单机最多」为 2。4 张卡分布在三台机器上，还没有一台满足 4 卡要求。

1. 点型号左侧的 **▸** 查看主机明细。点右侧 **铃铛** 订阅该型号。实心铃铛表示已订阅，再点可取消。
2. 在上方 **普通资源池通知** 找到这条规则。也可以用 **＋添加型号** 添加暂时没有空卡的型号。
3. 点 **≥1 卡** 切换到 **≥4 卡**。普通池按单台机器判断。只等提醒时，到这一步就完成了。
4. 点规则末尾的 **×** 删除规则。若已启用付费任务，请先确认任务和订单状态。

![普通资源池通知的克隆源、卡数阈值、克隆、创建和删除按钮](docs/images/mac-rules.png)

<a id="mac-orders"></a>

### 5. 按需使用克隆、创建和 Pro

| 操作 | 适用场景 | 确认前检查 |
| --- | --- | --- |
| 自动开机 | 想继续用原来的实例 | 当前账号、目标实例、GPU 数量 |
| 克隆 | 想从已有实例复制环境到新实例 | 「克隆源」、目标型号、卡数和存储要求 |
| 创建 | 想从镜像新建实例 | 镜像、CUDA、卡数、磁盘和计费方式 |

**克隆源** 下拉框决定从哪台实例复制。给同一个源选择多个克隆候选时，候选之间只克隆一台。不同的创建规则可以分别下单。出现「待核对」时，先到 AutoDL 控制台核对实例和订单，再决定是否重试。

![西北 B 区的独立 Pro 资源池，包含克隆 Pro、无卡、开机和添加 Pro 型号](docs/images/mac-pro.png)

- **克隆 Pro…** 打开手动克隆选项。先关停源实例，再核对目标 GPU、CPU、内存和系统盘容量。
- **＋添加 Pro 型号** 建立 Pro 池规则。**刷新型号** 重新获取可选型号。Pro 的空卡数量按数据中心合计，仍须满足实际调度和规格要求。
- 如果只想看看其他区域，点 **回到监控目标所在区** 就能返回。示例中浏览的是西北 B 区，顶部目标仍在北京 B 区。

<a id="mac-panel"></a>

### 6. 在菜单栏控制自动开机

点屏幕顶部的应用图标打开快捷面板。**图中自动开机已开启**，只收提醒时请把它关掉。

<p align="center"><img src="docs/images/mac-panel.png" width="370" alt="Mac 菜单栏快捷面板，绿色自动开机开关处于开启状态"></p>

- **切换监控目标** 下方的实例名用于切换目标。**自动开机** 会在满足条件时尝试开机。
- **立即开机 / 无卡开机** 立即请求启动。**刷新** 重新读取状态，**控制台** 打开 AutoDL 网站。
- **打开监控台** 回到主窗口。右下角 **电源图标** 退出本地客户端，正在运行的云端实例仍需单独关机。

<a id="mac-bill"></a>

### 7. 查账单

左侧点 **账单**，用 **14 天 / 30 天** 切换范围。把鼠标移到柱子上查看当日消费。**完整账单** 可打开 AutoDL 账单页面，右上角 **↻** 刷新账单。

![Mac 账单中的近期消费、可用余额和按日消费柱状图](docs/images/mac-billing.png)

[回到下载区](#下载与安装) · [常见问题](#faq)

<a id="win-guide"></a>

## Windows 操作指南

以下截图来自 Windows 版打包后的 Electron 界面，使用 Mac 上的离线演示数据。系统标题栏、通知、登录窗口和托盘位置以 Windows 为准。

### 1. 登录与添加账号

点 **浏览器授权（推荐）**，在应用打开的 AutoDL 登录窗口完成验证。已有 Token 时，也可展开 **手动填写 AutoDL Token**。

![Windows 登录页的浏览器授权和手动填写入口](docs/images/win-login.png)

登录后进入 **设置 → 账号**，点 **＋ 添加账号** 或 **Token 登录** 连接第二个账号。点账号名旁的铅笔改名。点左下角账号名切换查看，其他账号仍在监控。**删除** 会移除这个账号在本机的登录记录，请先检查已启用的任务。

![Windows 设置中的账号列表、添加账号和 Token 登录按钮](docs/images/win-account.png)

### 2. 选择目标与操作实例

打开 **监控台**，点标题旁边的大号实例名，或点下方实例行左侧的名称。图中 `rtx4090-lab` 所在主机有 **2/8** 张空卡，北京 B 区的普通资源池共有 **4** 张 RTX 4090 空闲。开原实例要看目标主机。

![Windows 监控台的目标实例、区域、开关机、型号通知和库存明细](docs/images/win-dashboard.png)

| 按钮 | 怎样用 |
| --- | --- |
| 暂停监控 / 恢复监控 | 控制后台检查与提醒。暂停不会关机。右上角 ↻ 可以手动刷新。 |
| 区域名 / ＋ 其他区 | 浏览其他区域，顶部监控目标保持不变。点「回到监控目标所在区」返回。 |
| 无卡 | 请求以无 GPU 模式开机，适合传文件、改环境。启动后检查是否显示「无卡运行」。 |
| ▶ 开机 / ■ 关机 | 启动或关闭同一行的实例。关机前保存任务，并核对自动开机开关。 |
| Jupyter | 在浏览器中打开运行中实例的 Jupyter 页面。实例提供访问地址后才会显示。 |

### 3. 订阅空卡、克隆与创建

1. 在 **本区空闲显卡** 点型号左侧的 **▸** 查看可租主机。点最右边的 **铃铛** 订阅，再点取消。显示「暂无空卡」的型号也能订阅。
2. 在 **普通资源池通知** 里选择最低卡数。例如，设成 **≥4 卡** 时，至少有一台机器同时空出 4 张才提醒。只想收到通知时，到这里就可以了。
3. 想复制环境时，先选择已关机的 **克隆源**，再点对应规则的 **克隆**。想用镜像新建实例时点 **创建**，检查镜像、卡数、磁盘扩容和计费方式。
4. 确认后，符合条件时会自动付费下单。点 **停止任务** 取消等待。同一个克隆源的多个候选只克隆一台，不同的创建规则可分别下单。订单结果未知时，先在 AutoDL 核对，再点 **已核对**。

![Windows 西北 B 区的独立 Pro 实例、手动克隆和添加型号入口](docs/images/win-pro.png)

**Pro 资源池** 按数据中心统计，与普通资源池分开。点 **＋ 添加 Pro 型号** 设置 Pro 通知和自动任务。点已关机 Pro 实例旁的 **克隆 Pro…** 可选择规格并手动克隆。请核对内存、系统盘与价格，资源池空卡总数不能保证一定能开机。

### 4. 调整提醒与字号

进入 **设置 → 提醒**，选择 **1 秒 / 3 秒 / 5 秒**，默认 3 秒。点 **发送测试** 检查系统通知。可选预设余额阈值，或输入自定义金额再点 **保存**。进入 **设置 → 外观** 调整字号。

![Windows 提醒设置中的检查频率、余额提醒和测试通知](docs/images/win-settings.png)

### 5. 在任务栏托盘控制自动开机

单击任务栏右下角的应用图标打开快捷面板。找不到时展开隐藏图标。**图中自动开机已开启**，只想收到通知时请把它关掉。

<p align="center"><img src="docs/images/win-panel.png" width="370" alt="Windows 托盘面板中的监控目标、自动开机、无卡和开机按钮"></p>

- **切换监控目标** 会改变自动开机作用的实例。请先核对账号、目标和开关。
- **打开监控台** 返回主窗口。**控制台** 打开 AutoDL 网站。
- 关闭主窗口后，应用仍在托盘运行。点 **退出** 可停止本地监控，云端运行中的实例需单独关机。

### 6. 查看消费

打开 **账单**，查看今日、近 7 天和本月消费。点 **14 天 / 30 天** 切换图表，指向柱子查看当天金额，点 **完整账单** 到 AutoDL 核对明细。

![Windows 账单页面的消费汇总、账户余额和每日消费](docs/images/win-billing.png)

## 源码与构建

[macOS 源码](macos/) · [Windows 源码](windows/) · [下载主分支源码 ZIP](https://github.com/zhuhaoxiang1/AutoDL-Monitor/archive/refs/heads/main.zip) · [MIT 许可证](LICENSE)

从 v1.5.1 起，两个客户端的源码、图标、测试和构建脚本都在本仓库中。此前版本的 GitHub 源码快照仅含图文指南。以下命令从仓库根目录开始运行。

### macOS

在装有 Xcode 命令行工具和 macOS 15 或更新版 SDK 的 Mac 上构建。使用 Swift、SwiftUI 和 AppKit，脚本会合并 Apple 芯片与 Intel 两个架构并进行本地签名。

```sh
zsh macos/scripts/test-accounts.sh
zsh macos/scripts/test-region-alerts.sh
zsh macos/scripts/test-sub-account.sh
zsh macos/scripts/test-monitor.sh
zsh macos/scripts/build-app.sh
open -n dist/AutoDL监控器.app --args --demo
```

### Windows

使用 Node.js 22.22 和 npm 10 验证构建。首次安装需要下载 Electron 及构建工具。以下命令在 `windows` 目录内安装锁定的依赖、运行测试并生成 x64 安装程序。

```sh
cd windows
npm ci
npm test
npm run dist
```

安装包和解压版位于 `windows/release/`。在有图形界面的开发机上，可以进入 `windows` 目录运行 `npm run demo`，用示例数据预览界面。

### 隐私与贡献

两个客户端都可用演示模式查看界面。测试使用模拟数据，无需真实 AutoDL 账号。提交改动前请检查暂存区，不要提交登录凭证、账号配置、抓包文件或个人实例截图。旧版留下的本地配置和云端授权不会随升级自动删除。

项目代码采用 [MIT 许可证](LICENSE)。第三方依赖各自适用其原有许可证。

<a id="faq"></a>

## 常见问题

**为什么收不到提醒？**

先检查监控目标和暂停状态，确认应用仍在菜单栏或托盘运行。发送测试通知，检查系统通知权限和专注模式。区域提醒还要核对资源池、型号及卡数阈值。

**没有空卡也能订阅吗？**

两端都可以。在普通资源池找到「暂无空卡」的型号，点击铃铛，再确认它出现在上方通知规则中。

**下载哪个文件？**

Mac 选 DMG，Windows 选 EXE。Windows 免安装版要解压整个 ZIP，不能只复制 EXE。Apple 芯片 Mac 已验证主要界面。Intel Mac 和 Windows 尚未完成真机验证。

**遇到问题怎么反馈？**

在 [Issues](https://github.com/zhuhaoxiang1/AutoDL-Monitor/issues) 写明系统、客户端版本、操作步骤和报错。公开截图前请遮挡账号、Token、连接地址、实例标识和账单等私人信息。

[回到下载区](#下载与安装) · [Mac 指南](#mac-guide) · [Windows 指南](#win-guide)

