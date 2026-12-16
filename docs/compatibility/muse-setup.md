# Muse 桌面版接入 X Island

更新日期 2026-12-15 · macOS · 实验功能，当前源码新增，2.4.1 正式版尚未包含。

X Island 用应用标识 `com.meta.endo` 识别 Meta Muse。开启后，岛上可以显示你指定任务的进度、提问、待审批、完成和失败，并可打开 Muse。**只显示 Muse 明确写入本机的报告。** 处理审批、回复问题、取消任务仍在 Muse 内完成。

## 开启上报

1. 在 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」找到 Muse。安装检测仅确认 Mac 上有这款应用。
2. 点「开启文件上报」。X Island 在当前用户主目录新建私有文件夹 `~/XIsland-Muse`。首次开启需要使用这个独立目录，已被其他文件或目录占用时不会覆盖。
3. 点「复制并打开 Muse」，在需要跟踪的对话里粘贴并审阅说明。也可以用「复制上报说明」单独复制。只在你同意后让 Muse 将报告写到**这台 Mac** 的上述文件夹。在 Muse 或 macOS 内自行决定文件操作权限。
4. 确认 X Island 显示「已收到文件上报」，检查「Muse 接入测试」是否出现在岛上。再试一个真实任务，确认每次状态变化都能对应同一个任务编号。

只需在要跟踪的对话中使用这段说明。新对话是否沿用取决于 Muse 自身设置。并非所有任务都会自动上报。若 Muse 只能写云端文件或无法访问该目录，请停止本次配置，不必为接入扩大系统权限。

## 状态与边界

| Muse 报告 | 岛上显示 |
| --- | --- |
| `running` | 进行中或继续处理 |
| `waiting` | 等待回答，请在 Muse 中处理 |
| `approval` | 等待审批，请在 Muse 中处理 |
| `completed` | 任务完成，沿用 X Island 的完成提醒与未读规则 |
| `failed` | 任务失败，可在 Muse 中查看原因 |

点击任务前置或打开 Muse。任务编号只在本地合并报告，没有聊天深链。等待状态不会生成可批准、可拒绝或可代答的按钮。X Island 不会借此读取通知中心、聊天记录、账号或其他文件夹。其他程序也可能向该文件夹写入文件，所以「已收到文件上报」不能证明写入者身份。

## 文件格式

这是 X Island 定义的约定。每次状态改变新建一个 UTF-8 JSON 文件，文件名按 `任务编号.序号.json` 排列。编号使用 6 至 48 个小写英文字母、数字或中间连字符，每个新任务换一个编号。序号从 1 开始递增，最多 6 位且不补零。示例中的两个文件属于同一个任务。

| 文件名 | 文件内容 |
| --- | --- |
| `abc123def456.1.json` | `{"title":"整理周报","state":"running"}` |
| `abc123def456.2.json` | `{"title":"整理周报","state":"completed"}` |

只填 `title` 和 `state`。标题不超过 96 个字符，每个文件不超过 2 KiB。建议只写简短、无敏感信息的标题，标题和状态会进入 X Island 会话记录。请勿写入凭据、原始提示、客户资料或命令。结束后的新任务需要使用新编号。不要在同名文件上反复覆盖。

## 失败后重试与关闭

- **没有 Muse 行**　检查 X Island 是否包含此功能、Meta Muse 桌面版是否已安装。只有 `muse` 终端命令时不会识别为桌面应用。
- **目录不可用**　在 Finder 按 ⇧⌘G 输入 `~/XIsland-Muse`。如已有无关文件，请先自行备份并改名。检查目录是否被移动、链接到别处、允许其他用户访问或积累了过多文件。移走旧报告后重新开启。保留 X Island 创建的隐藏标记文件。
- **一直等待上报**　确认 Muse 写在这台 Mac 的正确目录中。用新编号和新文件重试。已存在的文件、旧序号、符号链接、硬链接和无法解析的内容都会跳过。目录超过 4,096 个条目时停止监听。
- **关闭或重启**　在 X Island 设置关闭 Muse 接入，之后不会再读新报告。已有报告由用户保管。重新开启或重启只观察之后写入的新文件，不补报离线期间的任务。

## 官方依据与实测范围

[Meta 的 Mac 文件说明](https://www.meta.com/help/superintelligence/1126304576638594/)描述了用户指定的本机文件操作。[自定义连接器](https://www.meta.com/help/superintelligence/1687253048996149/)和 [Muse Code 终端 hooks](https://dev.meta.ai/docs/muse-code/extending)有各自的使用范围。本次未找到可直接订阅 Muse 桌面端所有任务的公开事件接口。

本机已用 macOS LaunchServices 识别 Muse 16.1。隔离目录测试验证了五种状态、乱序去重、关闭再开启、后台保存排队及恢复历史。2026-12-15 单独的人工测试在 600 秒内没有收到指定文件，未确认 Muse 是否实际执行，客户端写回仍待验证。可用 `swift test --filter 'MuseIntegrationTests|SessionCheckpointPipelineTests|SessionManagerMirrorIsolationTests'` 复跑常规用例。

### 开发者复现桌面写回

在项目根目录运行以下命令，只用于隔离验收。

~~~sh
probe="$(mktemp -d /private/tmp/XIsland-Muse-Test.XXXXXX)"
printf '%s\n' "$probe/XIsland-Muse/musecheck01.1.json"
X_ISLAND_TEST_MUSE_INBOX="$probe" swift test --filter MuseIntegrationTests.testManualMuseDesktopReport
~~~

测试开始后，在 Muse 桌面端请它只在这台 Mac 新建刚才打印出的文件，内容须为 `{"title":"Muse 接入测试","state":"completed"}`。测试使用固定的任务编号，日常接入则每个任务使用新编号。测试最多等 600 秒，收到文件后会检查任务完成和接入状态。只有同时核对 Muse 端实际操作和本机收到的内容，才能记录真实写回。无人操作或超时不能说明客户端不支持。
