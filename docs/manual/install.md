# 安装和第一次使用

## 需要准备什么

- 一台 macOS 14 或更新的 Mac，或者一台 Windows 电脑。
- **Claude Code**：Backroom 靠它干活，[按官方说明安装](https://code.claude.com/docs/en/setup)。不需要 Anthropic 账号。
- 一个 **DeepSeek API key**，或者别的兼容 Anthropic 接口的服务。用本机的 Ollama 就不需要 key。

## 安装

1. 在[下载页](https://github.com/hoshea05/backroom/releases/latest)下载安装包：Mac 选结尾是 `-mac.dmg` 的，Windows 选 `Backroom.Setup` 开头的 `.exe`。
2. Mac：打开 dmg，把 Backroom 拖进“应用程序”文件夹。Windows：双击安装。
3. 第一次打开时系统可能会拦，因为安装包没有注册开发者签名。
   - Mac：系统设置 → 隐私与安全性 → **仍要打开**。
   - Windows：**更多信息** → **仍要运行**。

## 建好配置文件夹

Backroom 用自己的配置文件夹 `~/.claude-ds`，不会动你原来的 `~/.claude`。在终端里运行一次：

```sh
git clone -b mac/dev https://github.com/hoshea05/backroom.git && cd backroom
./scripts/setup-ds-config.sh
```

Windows 用 PowerShell：

```powershell
git clone -b win/dev https://github.com/hoshea05/backroom.git; cd backroom
powershell -ExecutionPolicy Bypass -File scripts\setup-ds-config.ps1
```

重复运行也没关系，已有的文件会保留。

## 填 API key

1. 打开 Backroom，按 ⌘,（Windows 是 Ctrl+,）进入设置，点 **Providers**。
2. 选中 DeepSeek，点 **Add Key…**，粘贴你的 key。

key 在 Mac 上存进系统钥匙串，在 Windows 上加密保存。

## 试一下

按 ⇧⌘N 开一个新对话，随便问一句。有回答就说明装好了。没有的话看[遇到问题](troubleshooting.md)。

接下来：[添加你的项目](projects.md)。
