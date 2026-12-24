# EchoRecord — Mac 短信记账与 iPhone 离线账本

Mac 版（macOS 14+）负责只读扫描 Messages、解析中国银行信用卡消费短信，并保存主账本。iPhone 版（iOS 17+）使用 SwiftUI，提供概览、待确认和流水三个页面，浅色采用蓝白配色，深色采用灰紫配色，均跟随系统。手机也可以继续使用原来的本地网页。

## 使用前注意事项

> **换机、卸载、换签名账户或恢复 Mac 备份前，请先同步。** 确认 iPhone 的“待上传”已清空，并在 Mac 账本中核对最近几笔流水。未上传的记录只在这台 iPhone 上，且不随系统备份恢复。

- **使用配套版本。** 本分支同时提供 Mac 和 iPhone 源码。请从同一分支构建两端，先更新并启动 Mac 版。升级 Mac 前可从账本网页导出 JSON 备份，备份含短信原文，请妥善保管。
- **只在可信网络同步。** 账本使用未加密的 HTTP。建议使用自己的 iPhone 热点，避免公共 Wi-Fi，不要将端口 `8787` 映射到公网。首次连接会把本机待上传记录发往所选 Mac，请先核对地址。
- **区分两种连接。** Sideloadly 通过 USB 或已配置的 Wi-Fi 连接为 App 续签。账本同步由 EchoRecord 单独完成，需要 Mac 端运行、两端网络互通，并在 iPhone 上允许“本地网络”访问。
- **核对短信交易。** Mac 负责解析短信，iPhone 只同步交易。手动补记过的消费可能再次出现在“待确认”中，请核对商户、日期和金额，避免重复入账。当前支持中国银行特定格式的 AUD 消费短信，日期按悉尼时区计算。

## iPhone 原生版

### 构建与安装

请先按[生成 Xcode 工程](#生成-xcode-工程)中的步骤克隆本分支并安装 XcodeGen。以下命令在仓库根目录执行，需要 Xcode 和 iOS SDK。模拟器测试还需要对应的 iOS Simulator 运行时。

```sh
make release         # 配套 Mac 版本
make ipa             # build/ios/EchoRecord.ipa
make ios-test        # 默认使用 iPhone 16 Pro 模拟器
make ios-analyze
```

如需其他模拟器，运行 `make ios-test IOS_DESTINATION='platform=iOS Simulator,id=模拟器UUID'`。运行 `make ios-project` 后，打开 `EchoRecordiOS.xcodeproj`，选择 EchoRecord 方案即可调试。iPhone 工程只依赖系统框架，与 Mac 共用交易和接口模型。

### 真机安装与自动续签

`make ipa` 导出未签名的 iPhone 真机包，需要签名后才能安装。也可以直接在 Xcode 中选择自己的开发团队和已连接的 iPhone 运行。

1. 使用 [Sideloadly](https://sideloadly.io/) 时，先确认软件来源和 macOS 验证结果。若系统无法验证发布者，请先核实风险，不要关闭系统安全保护。
2. 用数据线连接并解锁 iPhone，确认信任自己的 Mac。在 Sideloadly 中选择这台设备，导入 `build/ios/EchoRecord.ipa`，勾选 **AutoRefresh**，再点 **Start**。只在本机完成签名验证，切勿在 GitHub Issue 或截图中公开密码、验证码、账本 PIN 或配对二维码。
3. 首次启动若提示需要开发者模式，按系统提示在“设置 → 隐私与安全性 → 开发者模式”中开启，重启后确认。若提示开发者未受信任，到“设置 → 通用 → VPN 与设备管理”核对开发者身份，只信任自己的签名账户。
4. 免费个人签名通常有效 **7 天**。安装后检查 Sideloadly 的自动刷新列表中是否有 EchoRecord。保持后台服务运行，并在到期前让 Mac 开机、联网，确保能通过 USB 或已配置的 Wi-Fi 识别 iPhone。可在访达的设备“通用”页面勾选“接入 Wi-Fi 时显示此 iPhone”并应用。

**勾选 AutoRefresh 后仍要检查续签结果。** 如果 App 到期无法打开，先用 USB 连接，检查后台服务和刷新记录。需要重新签名时，保留原 App，使用相同的签名账户和应用标识尝试覆盖安装，避免先删除本机数据。

### 首次同步

1. 运行同一版本的 Mac 端。让 Mac 连接 iPhone 个人热点，或让两端处于同一可信私有网络。仅本机地址 `127.0.0.1` 无法用于手机连接。
2. 在 Mac 菜单栏的 EchoRecord 中选择“设置与更多” → “复制账本地址”，点击“网页 PIN”旁的“显示”。二维码用于原来的 Safari 网页。
3. 在 iPhone 点右上角的 Mac 图标，输入账本地址和六位 PIN，点“连接并同步”，并允许访问本地网络。地址支持 `.local` 主机名或私网 IPv4，端口为 8787。
4. 在“流水”中点“手动记账”。即使没有网络也会先保存在设备上并标为“待上传”。短信交易的确认和忽略需要在线。

登录后，每次回到前台、在前台每隔一分钟、添加流水或下拉刷新时，App 都会尝试同步。离线时可以查看上次同步的分类、已确认流水、待确认交易及本机待上传记录。固定账单、备份恢复和修改已确认交易仍在网页操作。

### 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 找不到 Mac 或提示连接失败 | 确认 Mac 已唤醒并运行 EchoRecord，检查 iPhone 的本地网络权限。在 Mac 端选择“设置与更多 → 刷新地址”。若 `.local` 无法解析，改用菜单中当前显示的私网 IPv4 地址。 |
| 重新打开后要求输入 PIN | iPhone 只在内存中保留登录会话。应用进程结束或会话过期后，请重新输入 Mac 菜单栏显示的六位网页 PIN。 |
| 上传中断，仍显示“待上传” | 重新连接原账本并下拉刷新。重试会沿用同一笔交易的编号，Mac 会去重，无需再记一笔。 |
| 恢复备份后提示账本已变更 | 整体恢复会更换账本标识。先核对并另行保存待上传记录，确认无遗漏后再移除本机队列，选择“断开并清除缓存”，重新连接。移除本机记录不会撤销已上传的交易。 |
| 有银行短信但未出现待确认记录 | 先检查 Mac 的“信息”能否收到该短信，再检查完全磁盘访问、扫描状态及支持的短信格式。 |

## 当前实现状态

- SwiftUI iPhone 原生端、离线流水和局域网双向同步。
- SwiftUI `MenuBarExtra` 菜单栏应用。
- 登录后自动启动、暂停/立即扫描、扫描状态与错误提示。
- 每 10 秒增量读取 `~/Library/Messages/chat.db`，扫描游标持久化；识别 `95566`、`+8695566`、`+86（955）66` 等中国银行号码格式。
- Messages 数据库强制使用 SQLite 只读模式，不包含短信写入、修改或删除代码。
- 支持 `text` 和现代 macOS `attributedBody` 中的短信正文提取。
- 中国银行 VISA Apple Pay AUD 消费短信解析。
- GUID、ROWID 和正文哈希去重。
- 待确认、已确认、已忽略三种交易状态。
- 商户分类规则、持久化商户别名、手动记账、编辑和删除。
- 支持按月查看已确认支出、交易笔数、平均每笔金额、上月支出、分类和商户明细，以及近六个月的支出趋势。
- 固定账单与订阅维护；根据至少三笔已确认消费生成可编辑建议，只有用户确认后才创建。
- 概览列出所选月份的待付固定账单，并汇总笔数和金额。
- 流水默认显示今天至一周前的记录，并支持自定义日期筛选与稳定游标分页。
- CSV 数据导出与版本化 JSON 本地备份/整体恢复。
- Hummingbird 2 嵌入式网页服务。
- iPhone 热点地址检测、`.local` 地址优先和 IP 回退。
- 一次性二维码配对、6 位 PIN、Keychain、12 小时会话和失败锁定。
- 响应式手机网页与本地安全响应头。
- 完整的单元与 Web API 集成测试，全部使用临时模拟数据库，不读取真实短信。

## 产品目标

### 使用场景

1. iPhone 收到银行信用卡消费短信。
2. Apple 的短信转发功能将 SMS 同步到同一 Apple Account 下的 Mac。
3. EchoRecord 在 Mac 上发现新短信并提取金额、商户、日期和卡尾号。
4. 识别结果进入待确认状态，不直接污染正式账本。
5. Mac 连接 iPhone 个人热点后，用户打开 iPhone 原生应用同步，或使用 Safari 私有网页。
6. 用户确认商户和分类，交易才计入月度统计。

### 首版边界

- 使用短信转发时，Mac 和 iPhone 必须使用同一 Apple Account，并已开启短信转发。
- 使用手机网页时，Mac 和 iPhone在身边，Mac 连接该 iPhone 的个人热点。
- 不支持手机在外、Mac 留在家中的远程访问。
- 只支持 AUD，不进行多币种或汇率换算。
- 第一版只识别已提供的中国银行信用卡消费格式。
- 初次识别的商户名称以短信内容为准；用户可将 `McDona` 等银行描述改成真实店名并记住，之后同一原始商户会自动使用该名称。
- 退款、撤销、预授权和其他银行格式只记录为未识别银行消息，不自动入账。
- 不配置公网服务、HTTPS、Face ID、银行开放接口或短信过滤扩展。

## 系统架构

```mermaid
flowchart LR
    A["iPhone 银行短信"] -->|"短信转发"| B["Mac Messages"]
    B -->|"只读 SQLite"| C["MessagesDatabaseReader"]
    C --> D["BankMessageParser"]
    D -->|"识别成功"| E["LedgerStore / SQLite"]
    D -->|"格式不支持"| F["未识别银行消息"]
    E --> G["待确认交易"]
    G -->|"用户确认"| H["正式账本与统计"]
    E --> I["Hummingbird 本地服务"]
    I -->|"个人热点"| J["iPhone Safari"]
    I <-->|"本地 HTTP"| K["iPhone SwiftUI 与离线队列"]
```

### macOS 菜单栏程序

- 使用 Swift、SwiftUI 和 `MenuBarExtra`。
- 使用 `SMAppService.mainApp` 控制登录时启动。
- 菜单栏显示运行状态、待确认数量和待付提醒。点击“打开账本”即可在 Mac 上使用，未连接热点时也可查看 PIN。
- “设置与更多”提供自动启动、上次扫描时间、暂停与立即扫描、网络信息、复制地址、刷新地址和重置 PIN。仅在缺少短信读取权限时显示系统设置入口。
- App Sandbox 关闭，因为程序需要在用户授权后读取 Messages 数据库；Hardened Runtime 保持开启。

### Messages 只读适配层

- 默认数据库位置为 `~/Library/Messages/chat.db`。
- 每次扫描都使用 `SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX` 打开。
- 查询只包含 `SELECT`，没有 `INSERT`、`UPDATE`、`DELETE` 或写入型 `PRAGMA`。
- 每批最多读取 500 条收到的信息，并将最后处理的 ROWID 保存到自己的账本数据库。
- 即使短信正文为空或无法解码，扫描游标也会继续前进，避免卡死在同一批数据。
- 只有正文包含 `【中国银行】` 或 `您的信用卡` 的候选消息才会存入账本数据库，普通私人短信不会被复制到 EchoRecord。
- 适配层被单独隔离，因为 Messages 数据库结构不是 Apple 公开 API，macOS 大版本升级后可能需要调整。

### 短信解析规则

首版支持：

```text
您的信用卡5333VISA Apple Pay于2026年08月13日，在McDona消费AUD9.45元。【中国银行】
```

输出：

| 字段 | 值 |
| --- | --- |
| 卡尾号 | `5333` |
| 支付方式 | `VISA Apple Pay` |
| 日期 | `2026-08-13` |
| 商户 | `McDona` |
| 金额 | `945` 分 |
| 币种 | `AUD` |

金额从字符串直接转换成整数分，不使用浮点数存储。解析器允许少量空格、中英文逗号和一位/两位小数差异，但必须完整匹配中国银行 AUD 消费格式。

### 本地数据模型

账本位于：

```text
~/Library/Application Support/MacSMSLedger/ledger.sqlite3
```

主要实体：

- `ImportedMessage`：源 GUID、ROWID、正文哈希、银行短信原文、接收时间和解析状态。
- `Transaction`：状态、类型、卡尾号、支付方式、交易日期、原始/确认商户、整数金额、分类和备注。
- `Category`：分类名称与颜色。
- `MerchantRule`：标准化商户键到分类的映射。
- `MerchantAlias`：银行原始商户键到用户确认店名的映射，并用于后续短信与历史汇总。
- 为兼容旧账本和 JSON 备份，保留历史预算数据的读取和恢复能力。查看概览不会生成新的预算快照。
- `ScheduledBill`：用户确认的固定账单，包括预计金额、周/月/年周期、下次日期、启用状态和备注。
- 固定账单建议与永久忽略记录：从已确认交易和商户别名推测重复消费，但不会自动创建账单。

交易状态固定为：

- `pending`：短信已识别，等待用户确认。
- `confirmed`：正式交易，进入统计和 CSV 导出。
- `ignored`：用户确认不是有效支出，不进入统计。

默认分类包括餐饮、交通、购物、账单、娱乐、医疗、教育、旅行和其他。

### 私有网页服务

- 使用 Hummingbird 2，并作为 macOS App 的一部分运行。
- 服务只绑定当前选中的私有 IPv4 地址；没有热点或私有局域网时只绑定 `127.0.0.1`。
- 优先显示能够解析到当前接口的 `.local` 地址，否则使用热点分配的数字 IP。
- 网页资源随 App 打包，不引用 CDN、分析服务或其他外部 URL。
- 使用 Content Security Policy、`nosniff`、`no-referrer`、禁止 iframe 和 `no-store`。

主要接口：

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| GET | `/api/status` | 查询当前网页会话 |
| POST | `/api/login` | 使用 6 位 PIN 登录 |
| POST | `/api/logout` | 注销当前会话 |
| GET | `/api/mobile/info` | 查询当前账本标识和同步协议版本 |
| POST | `/api/mobile/manual` | 校验账本并按交易 UUID 幂等入账 |
| GET | `/api/dashboard` | 指定月份的实际支出、固定账单、分类和商户汇总及六个月趋势 |
| GET | `/api/categories` | 分类列表 |
| GET | `/api/pending` | 分页查询待确认交易 |
| GET | `/api/transactions` | 按日期筛选并分页查询已确认流水 |
| GET / POST | `/api/scheduled-bills` | 查询或添加固定账单 |
| PUT / DELETE | `/api/scheduled-bills/:id` | 编辑或删除固定账单 |
| GET | `/api/scheduled-bill-suggestions` | 查询尚未处理的重复账单建议 |
| POST | `/api/scheduled-bill-suggestions/:id/confirm` | 使用可编辑内容确认建议并创建账单 |
| POST | `/api/scheduled-bill-suggestions/:id/dismiss` | 永久忽略该商户的建议 |
| POST | `/api/transactions/:id/confirm` | 确认交易并可建立商户规则 |
| POST | `/api/transactions/:id/ignore` | 忽略待确认交易 |
| POST | `/api/transactions/manual` | 手动记账 |
| PUT | `/api/transactions/:id` | 编辑已确认交易 |
| DELETE | `/api/transactions/:id` | 删除交易 |
| GET | `/api/export.csv` | 导出已确认流水 |
| GET | `/api/backup.json` | 下载版本化完整账本备份 |
| GET | `/api/export.json` | 完整账本备份的兼容地址 |
| POST | `/api/backup/restore` | 校验并整体恢复账本备份 |

`/api/pending` 和 `/api/transactions` 返回 `{ items, nextCursor }`。可使用 `limit`（默认 50，最大 200）与不透明的 `cursor` 继续加载；流水接口还支持 `from`、`to` 两个 `YYYY-MM-DD` 闭区间参数，日期按 `Australia/Sydney` 账本时区解释。网页首次打开时默认填写今天和一周前，用户仍可清除或改成任意范围。

`/api/dashboard` 可使用 `month=YYYY-MM` 选择账本月份。网页概览会列出最早和最晚已确认交易之间的连续月份；切换后，总支出、交易数、分类、商户明细及六个月趋势都以所选月份为准。

固定账单支持 `weekly`、`monthly`、`yearly`。建议只有在同一标准商户至少出现三笔、周期与金额相对稳定时才显示，预计金额取最近三次的中位数。用户可在确认前修改商户、金额、周期和下次日期，也可永久忽略。概览会用已确认交易匹配当期账单，已支付的账单不计入待付合计。

确认或编辑短信交易时可发送 `rememberMerchant: true`。应用会以不可变的银行原始商户描述为键保存当前店名，并同步用于历史同源交易及未来新短信；短信原文不会被修改。

### 配对与 PIN

- Mac 使用安全随机数生成一次性 128 位配对令牌，并显示为二维码。
- iPhone 扫码成功后，配对令牌立即轮换，旧二维码不能再次使用。
- 后续登录使用随机生成的 6 位数字 PIN。
- PIN 和会话 HMAC 密钥存储在 macOS Keychain。
- 网页只保存 `HttpOnly`、`SameSite=Strict` 会话 Cookie。
- 会话有效期为 12 小时；重置 PIN 会注销所有会话。整体恢复账本也会注销会话并轮换旧二维码配对令牌。
- 连续 5 次 PIN 错误后锁定 5 分钟。
- 首版使用个人热点内 HTTP，因此只应在自己的热点且没有陌生设备时使用。

## 在 Mac 上构建

### 环境要求

- macOS 14 或更高版本（Hummingbird 2 的最低要求）。
- 最新稳定版 Xcode。
- Homebrew。
- 免费 Apple Account 即可；不需要付费 Apple Developer Program。

### 生成 Xcode 工程

```bash
brew install xcodegen
git clone --branch feature/simplify-ledger https://github.com/eason241008/EchoRecord.git
cd EchoRecord
make project
open MacSMSLedger.xcodeproj
```

命令行 Debug 构建和本机 ad-hoc 签名的 Release 构建可分别运行：

```bash
make build
make release
```

Release App 位于 `build/DerivedData/Build/Products/Release/EchoRecord.app`。`make release` 会使用固定 Bundle ID 完成本机 ad-hoc 签名和严格签名校验，可复制到 `/Applications` 进行本机验收。重新构建并替换 App 后，macOS 可能要求重新确认完全磁盘访问。对外分发仍应使用 Developer ID 签名和公证。

在 Xcode 的 Signing & Capabilities 中选择自己的 Personal Team，或者选择 **Sign to Run Locally**，然后执行 Build & Run。

### 安装与权限

1. 在 Xcode 的 Products 分组中右键生成的 App，选择 **Show in Finder**。
2. 将 App 复制到 `/Applications`，从该位置重新打开。
3. 打开“系统设置 → 隐私与安全性 → 完全磁盘访问”。
4. 为 `/Applications` 中的“EchoRecord”开启权限并重启 App。
5. 在 iPhone 设置中搜索“短信转发”，允许这台 Mac 接收短信。
6. 在 Mac Messages 中确认已经使用同一 Apple Account 登录。
7. 需要手机访问时，让 Mac 连接 iPhone 个人热点，等待自动检测。必要时从“设置与更多”选择“刷新地址”。
8. 如使用 Safari，点“手机配对”并扫描一次性二维码。如使用原生 App，请按[首次同步](#首次同步)步骤连接。

登录项功能要求 App 位于 `/Applications`。如果在 Xcode DerivedData 路径直接运行，`SMAppService` 可能无法注册登录启动。

## 使用流程

手机网页和 Mac 浏览器自动跟随设备外观。浅色使用蓝白配色，深色使用深灰和淡紫色。两种模式均通过底部导航切换概览、待确认和流水。点击概览中的月份柱可查看金额与笔数，展开分类可查看商户明细。分类条显示该分类在已确认支出中的占比。上月支出为零时不显示环比。

1. 启动 App，菜单栏应显示“运行正常”或明确的权限错误。
2. 程序约每 10 秒自动检查，也可点击“设置与更多”中的“立即扫描”。
3. 识别到消费后，菜单栏显示待确认数量。
4. 手机扫码配对，或者在 Mac 浏览器中打开账本。
5. 在“待确认”中点击商户名即可修改。修改后可选择是否同步历史和后续同名交易，选定分类后可勾选下次自动分类。展开日期旁的“详情”查看银行商户名、卡尾号和支付方式。
6. 确认后交易进入“流水”和对应月份的统计。“概览”顶部可切换月份，待确认角标统计全部月份。翻页、确认或忽略其他交易会保留尚未提交的编辑。刷新浏览器或锁定账本会清除草稿。
7. 右上角“更多”中的“固定账单与订阅”支持添加、暂停、编辑和删除，也可以检查并确认重复账单建议。
8. 在“更多”中展开“导出与恢复”，可下载 CSV 流水或 JSON 完整备份。JSON 支持在同一台 Mac、同一 Messages 数据源上整体恢复。离开时可在“更多”中锁定账本。

## 测试与验收

运行：

```bash
make test
```

可选网页回归测试使用本机 Node.js 和 Chrome，运行 `node Tests/web-smoke.mjs`。测试使用模拟数据和临时浏览器配置，覆盖分页、确认、忽略、切页、手动记账入口和备份入口。

完整本地验证可运行 `make verify`，它会依次执行 Debug、Release、带覆盖率的全量测试和 Xcode 静态分析。

测试目标包含以下场景：

- 给定示例短信，准确解析卡尾号、支付方式、日期、商户与 `AUD 9.45`。
- 接受空格、标点和一位小数差异，拒绝 USD、验证码和不完整格式。
- 同一 GUID/ROWID 重复扫描不会产生重复交易。
- 缺少 GUID 时仅使用发送者、正文哈希和接收时间的精确指纹兜底，相同正文的不同消费不会误删。
- 未识别消息不会创建交易。
- 只有 `confirmed` 交易进入月度统计和 CSV。
- 商户规则会为后续同名商户预选分类，但仍保持待确认。
- 扫描游标可持久化。
- 模拟 Messages 数据库只返回游标后的收到消息，并支持二进制 `attributedBody`。
- 扫描器不会把普通私人短信复制到账本。
- 配对令牌只能使用一次，会话能够注销。
- PIN 登录正确，连续五次失败触发锁定。
- CSV 金额使用两位小数，底层仍为整数分。
- 分页在相同交易时间下仍稳定且不重复，日期筛选覆盖月底与夏令时边界。
- 六个月支出趋势、分类和商户汇总只统计已确认的消费。
- 固定账单 CRUD、周/月/年日期推进、重复消费建议、商户别名合并、永久忽略以及已支付去重正确。
- v1 和 v2 JSON 备份均可恢复。再次导出时保留旧版预算数据、固定账单和忽略记录。无效版本、损坏关系或恢复中断不会修改原账本。
- 所有受保护的 Web API 都要求登录，并返回预期安全响应头。

真实设备验收还应包括：

- 撤销完全磁盘访问时 App 不崩溃，并显示清晰提示。
- Messages 数据库短暂锁定或不可用时，下一个扫描周期能够恢复。
- Mac 重启后扫描游标和账本仍然存在。
- Mac 连接 iPhone 热点后，Safari 能通过二维码访问。
- 断开热点后，原热点地址不再提供账本。
- 在手机网页中切换月份，确认上月支出、平均每笔、分类占比及六个月趋势同步更新。
- 编辑并确认一条固定账单建议，再确认一笔匹配交易，检查该账单从待付列表移除、待付合计同步更新。另选一条建议验证永久忽略。
- 使用 51 条以上模拟或脱敏流水验证日期筛选、“加载更多”和稳定排序。
- 下载 JSON 备份，新增一笔测试账目后整体恢复，确认账本、分类、规则和扫描游标回到备份状态，旧网页会话被注销。
- 将 App 放入 `/Applications` 后验证登录项开关；DerivedData 中运行时不把登录项失败视为产品缺陷。
- Xcode 测试过程不读取或修改真实 Messages 数据库。

## 隐私与安全说明

- “完全磁盘访问”是 macOS 的广泛系统权限；EchoRecord 的实现只读取 Messages 数据库，但用户仍应只运行自己检查和构建的代码。
- Messages 数据库属于 Apple 的非公开实现细节，不保证跨 macOS 版本兼容。
- 本项目不是银行官方产品，不应作为审计、报税或争议处理的唯一记录。
- 删除 Mac 版 App 不等于删除 Mac 的 `Application Support` 中的账本；需要清理时应先导出备份，再手动处理数据文件。
- 不要将个人账本数据库、真实短信样本、PIN、配对 URL 或导出文件提交到 Git。
- JSON v2 备份包含银行短信原文、完整账本和固定账单，也可能包含旧版预算记录，属于敏感明文文件。只应保存在自己控制的设备中，不要上传网盘、发送给他人或提交到 Git。恢复接口兼容项目先前导出的 v1 完整备份；未知的新版本仍会被拒绝。
- JSON 整体恢复首版只承诺同一台 Mac、同一 Messages 数据源；它不会恢复 Keychain PIN、配对令牌、会话或网络地址。

## 项目结构

```text
MacSMSLedger/
├── App/                     # App 生命周期和协调状态
├── Messages/                # Messages 只读适配器和银行短信解析器
├── Models/                  # 领域模型
├── Persistence/             # SQLite 封装和账本仓库
├── Services/                # 扫描、认证、网络与 Hummingbird 服务
├── Views/                   # 菜单栏和二维码界面
└── Resources/Web/           # 手机网页 HTML/CSS/JavaScript
MacSMSLedgerTests/           # 模拟数据库和业务测试
EchoRecordiOS/               # SwiftUI 界面、本地缓存与同步客户端
EchoRecordiOSTests/          # 客户端与离线恢复测试
EchoRecordiOSUITests/        # 模拟器记账和重启测试
ios.yml                      # iOS 独立工程定义
Config/Info-iOS.plist        # iPhone 本地网络权限与应用信息
Config/Info.plist            # Mac App 与隐私说明
project.yml                  # XcodeGen 工程定义
Makefile                     # 生成工程、测试和清理命令
```

## 后续路线

1. 支持把一笔交易拆分到多个分类，并增强商户规则的匹配方式与优先级。
2. 增加账单日历、可保存筛选和分类/商户对比报表。
3. 收集退款、撤销、预授权、实体卡消费及更多银行的脱敏样例，每家银行保持独立、可测试的 parser。
4. 增加账本数据库加密和可选的本地 HTTPS；如需远程访问，使用私人 VPN，而不是将端口直接暴露到公网。

## 许可

当前仓库仅供个人学习和自用。若要公开分发或接受他人贡献，请先添加明确的开源许可证和贡献说明。
