# 远程控制另一台电脑

你可以在这台电脑上操作另一台电脑上的 Backroom，Mac 和 Windows 可以混用。两台都要装 Backroom 和 [Tailscale](https://tailscale.com)，并且登录同一个 Tailscale 网络。

## 打开

1. 在**要被控制的**电脑上：设置 → General → 打开 **Let other machines on Tailscale control this Backroom**。
2. 在你手边的电脑上：点窗口顶部的电脑图标，选那台机器。

之后整个窗口显示的都是那台机器的项目和对话，活也在那台机器上干。再点一次图标，选标着 **This Mac** 的那个就能回来。切走时，这台电脑上的工作会继续。

## 要注意

- **这个功能没有单独的密码。** 打开期间，你的 Tailscale 网络里能连到这台电脑的设备都可以控制它。和别人共用网络时请谨慎，不用就关掉。它默认是关的。
- 它只在 Tailscale 网络里开放，外面连不进来。
- 任务、团队和旁聊只能在它们所在的那台 Mac 上使用，远程只能看到和使用对话。
- **Bypass permissions** 只能在那台电脑本机上打开。
- 连接的电脑会互相告知每天花了多少，这样余额能用多久是合在一起算的。
