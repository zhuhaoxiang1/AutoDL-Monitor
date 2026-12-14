<p align="center"><img src="docs/images/icon.png" width="112" alt="AutoDL监控器"></p>

<h1 align="center">AutoDL监控器</h1>

<p align="center">在桌面查看 AutoDL 实例和 GPU 余量，有空卡时收到提醒。</p>

<p align="center">
  <a href="https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/AutoDL-Monitor-1.4.0-mac-universal.dmg"><img src="https://img.shields.io/badge/macOS-下载%20DMG-21835A?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Mac 版"></a>
  <a href="https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/AutoDL-Monitor-1.4.0-win-x64.exe"><img src="https://img.shields.io/badge/Windows-下载%20EXE-0969DA?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows 版"></a>
</p>

<p align="center"><a href="#mac-guide">Mac 操作指南</a>　·　<a href="#win-guide">Windows 操作指南</a>　·　<a href="#faq">常见问题</a></p>

## 下载与安装

| 你的电脑 | 推荐下载 | 其他格式 |
| --- | --- | --- |
| macOS 15 及以上 · Apple 芯片或 Intel | [**下载 Mac 版 DMG**](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/AutoDL-Monitor-1.4.0-mac-universal.dmg) | [ZIP 压缩包](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/AutoDL-Monitor-1.4.0-mac-universal.zip) |
| Windows 10 / 11 · x64 | [**下载 Windows 安装包 EXE**](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/AutoDL-Monitor-1.4.0-win-x64.exe) | [免安装 ZIP](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/AutoDL-Monitor-1.4.0-win-x64-portable.zip) |

**Mac** 打开 DMG，把「AutoDL监控器」拖到「应用程序」文件夹。

**Windows** 运行 EXE 安装。使用免安装版时，请先解压整个 ZIP，再打开 `win-unpacked` 文件夹中的 `AutoDL监控器.exe`。

[查看 SHA-256 校验值](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases/download/v1.4.0/SHA256SUMS.txt) · Mac 版使用本地签名，未经 Apple 公证。Windows 版没有发布者签名。首次打开时系统可能提示安全警告。

本仓库提供应用下载和图文指南。GitHub 自动生成的 **Source code** 压缩包只包含本仓库的文档和图片。请按上表选择应用文件。

[全部版本](https://github.com/zhuhaoxiang1/AutoDL-Monitor/releases) · [反馈问题](https://github.com/zhuhaoxiang1/AutoDL-Monitor/issues)

## 第一次使用

想在有卡时收到提醒？**登录 → 选择目标实例 → 确认自动开机已关闭 → 发送测试通知**。保持客户端运行，等目标主机出现符合要求的空卡即可。Mac 用户还可以给整个区域的某个型号订阅提醒。

> [!IMPORTANT]
> **开机、无卡开机、克隆和创建都可能产生费用。** 只想收提醒时，请关闭菜单栏或托盘里的「自动开机」。Mac 用户还要检查各区域的「克隆」「创建」规则，这两种任务单独控制。关闭窗口不会停止后台监控，也不会关停云端实例。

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

![北京 B 区库存，RTX 4090 合计空闲 4 张，单机最多 2 张；H800 暂无空卡](docs/images/mac-stock.png)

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

- **切换监控目标** 下方的实例名用于切换目标；**自动开机** 会在满足条件时尝试开机。
- **立即开机 / 无卡开机** 立即请求启动。**刷新** 重新读取状态，**控制台** 打开 AutoDL 网站。
- **打开监控台** 回到主窗口。右下角 **电源图标** 退出本地客户端，正在运行的云端实例仍需单独关机。

<a id="mac-bill"></a>

### 7. 查账单

左侧点 **账单**，用 **14 天 / 30 天** 切换范围。把鼠标移到柱子上查看当日消费。**完整账单** 可打开 AutoDL 账单页面，右上角 **↻** 刷新账单。

![Mac 账单中的近期消费、可用余额和按日消费柱状图](docs/images/mac-billing.png)

[回到下载区](#下载与安装) · [常见问题](#faq)

<a id="win-guide"></a>

## Windows 操作指南

以下截图来自 Windows 版所用的 Electron 前端，在 Mac 上以演示模式渲染。系统托盘、登录窗口和通知样式以 Windows 为准。此版本暂未提供 Mac 版的多账号、Pro 管理、区域订阅、自动克隆和自动创建。

### 1. 连接 AutoDL

点 **浏览器授权（推荐）**，在打开的 AutoDL 登录窗口完成验证。已有 Token 的用户可展开 **手动填写 AutoDL Token**，在本机完成连接。

![Windows 客户端登录页中的浏览器授权和手动填写入口](docs/images/win-login.png)

### 2. 选择要监控的机器

在 **监控台 → 监控目标** 右侧点实例名下拉框。左侧圆环显示所选主机的空卡，下面的 **本区空闲显卡** 显示当前资源池中各型号的可租余量。

![Windows 监控台上的目标选择器、空卡圆环和库存表](docs/images/win-dashboard.png)

- **管理实例** 打开实例列表。**暂停监控 / 恢复监控** 控制后台轮询。右上角 **↻** 立即刷新。
- 图中 RTX 4090 在目标主机上有 **2** 张空卡，整个资源池有 **5** 张。原实例能否开机看目标主机，找多卡机器看「单机最多」。

### 3. 开关机与连接

左侧点 **我的实例**。先找到对应名称和主机，再操作同一行的按钮。

![Windows 我的实例页面，显示当前目标、设为目标、开机、关机和连接按钮](docs/images/win-instances.png)

| 按钮 | 用途 |
| --- | --- |
| 设为目标 | 将这台实例设为监控对象，确认它出现「当前目标」标签。 |
| 开机 / 关机 | 启动或停止对应实例。自动开机开启时，手动关机后仍可能再次启动。 |
| 复制 SSH | 复制 SSH 连接命令，在终端中粘贴使用。 |
| Jupyter | 在浏览器中打开实例的 Jupyter。连接信息就绪后才会显示相应入口。 |
| 控制台 | 打开 AutoDL 实例管理页面。 |

### 4. 调整提醒与后台运行

进入 **设置**，选择 **1 秒 / 3 秒 / 5 秒**，默认 3 秒。修改 **余额提醒阈值** 后点 **保存**，再点 **发送测试通知** 检查系统通知。

![Windows 设置中的检查频率、余额提醒、测试通知和退出登录](docs/images/win-settings.png)

- **自动开机** 在任务栏右下角的系统托盘中。找不到图标时先展开隐藏图标，右键应用图标即可查看开关。只收提醒时保持关闭。
- 关闭主窗口后，客户端会留在托盘。要彻底停止本地监控，请右键托盘图标并选择 **退出AutoDL监控器**。
- **退出 AutoDL 登录** 用于断开本机账号。云端运行中的实例不会随之关机。

### 5. 查看消费

打开 **账单**，查看今日、近 7 天和本月消费。点 **14 天 / 30 天** 切换图表，点 **完整账单** 到 AutoDL 核对明细。

![Windows 账单页面的消费汇总、账户余额和每日消费](docs/images/win-billing.png)

<a id="faq"></a>

## 常见问题

**为什么收不到提醒？**

先检查监控目标和暂停状态，确认应用仍在菜单栏或托盘运行。发送测试通知，检查系统通知权限和专注模式。Mac 区域提醒还要核对资源池、型号及卡数阈值。

**没有空卡也能订阅吗？**

Mac 普通资源池可以。找到「暂无空卡」对应的型号，点击铃铛，再确认它出现在上方通知规则中。Windows 版可以查看零库存型号，提醒针对选中的实例。

**下载哪个文件？**

Mac 选 DMG，Windows 选 EXE。Windows 免安装版要解压整个 ZIP，不能只复制 EXE。Apple 芯片 Mac 已验证主要界面；Intel Mac 和 Windows 尚未完成真机验证。

**遇到问题怎么反馈？**

在 [Issues](https://github.com/zhuhaoxiang1/AutoDL-Monitor/issues) 写明系统、客户端版本、操作步骤和报错。公开截图前请遮挡账号、Token、SSH 地址、实例标识和账单等私人信息。

[回到下载区](#下载与安装) · [Mac 指南](#mac-guide) · [Windows 指南](#win-guide)

