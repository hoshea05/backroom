# 账单对账

Backroom 把每一轮对话用了多少 token、大概花了多少钱都记下来。月底可以把 DeepSeek 的账单导进来，看两边对不对得上。

点窗口右上角的余额，再点 **See all**，或者点右上角 **…** 里的 **Costs and Bill** 打开。

## 平时：看每一轮花了多少

每行是一轮：几点、哪个项目的哪个对话、用的模型、token 和费用。**in** 是没有缓存的输入，**cached** 是缓存命中的输入，**out** 是输出，见[名词解释](glossary.md)。

起标题、判断要想多深、Auto 模式的安全检查，这些是 Backroom 自己发的小请求，也要钱，每天合成一行。

记录只有数字，没有对话内容。对话删掉以后，这里显示 Deleted conversation，数字还在。隐身对话只显示 Incognito session。

## 月底：和账单对

1. 打开 DeepSeek 开放平台的用量页面，选好月份，导出。你会得到一个 ZIP 文件。
2. 在 Backroom 里点 **Import Bill…** 选这个文件，或者直接拖进窗口。不用解压。
3. 对不上的排在上面，对得上的在下面。点一行，能看到那段时间里的每一轮。

**账单按小时统计，不列出单次请求**，所以没办法直接一轮对一轮。Backroom 的做法是把同一个小时里的所有轮次加起来，和账单那个小时比。这个小时对上了，里面的每一轮就都对上了。一轮跨了两个小时，就把这两个小时合在一起比。

token 差 1% 以内、费用差 2% 以内算对得上。

## 对不上的原因

| 提示 | 意思 |
|---|---|
| Only on the bill | 账单有，这里没有。多半是在 Backroom 以外用的，比如在终端里 |
| The bill has more | 账单更多。同一时间在别处也用了，或者有一轮被中途打断，没来得及记 |
| Backroom has more | 这里更多。用的是另一个 API key 或账户，或者账单导出得太早 |
| Only in Backroom | 这里有，账单完全没有。多半是另一个 API key 或账户 |
| The tokens agree, the price does not | 用量一样，价钱不同。一轮跨过了全价和半价的交界、碰上法定节假日，或者设置里的单价过时了 |
| From before Backroom kept this record | 那时候还没开始记录 |
| The bill was exported before this | 导出账单时，这一轮还没发生。再导出一次就好 |

账单里有几个 API key 时，可以在 **API key** 里只选 Backroom 用的那个，别处的用量就不会混进来。

这里的时间都是北京时间，和账单一致。账单只存在你的电脑上，不会上传，账号和 key 也不会存下来。
