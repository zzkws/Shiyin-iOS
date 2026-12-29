# 誓言印章 · Shiyin for iOS

在 iPhone 或 iPad 上写下约定、署名并签署。拿到完整 HTML 凭证的人可以离线核对原话。界面为简体中文，无需注册。

**iOS / iPadOS 17 起**　[下载 2.2（20）IPA](https://github.com/zzkws/Shiyin-iOS/releases/download/v2.2-20/Shiyin-2.2-20-ios.ipa)　·　[版本与校验值](https://github.com/zzkws/Shiyin-iOS/releases)　·　[官网与合成示例](https://quietengine.site/shiyin)

## 用自己的 Apple 账户侧载

1. 按 [AltStore Classic](https://faq.altstore.io/) 或 [SideStore](https://docs.sidestore.io/) 的官方说明配置一种工具。免费个人签名通常 7 天到期，请在工具内定期刷新。签名账户和配对资料只在自己信任的设备与工具中使用。
2. 用 Safari 下载 IPA，保存到「文件」。打开所用工具的 My Apps，点 + 选择 IPA，按提示重新签名并安装。也可以在 Sources 中添加下方的地址，确认开发者为 Quiet Engine 后安装。此包不适用于 AltStore PAL。
3. 首次打开，点「写誓言」右上角问号，查看示例凭证。签署自己的内容前请先用虚构文字熟悉备份和续签。

```text
https://quietengine.site/shiyin/altstore.json
```

**已有安装请保留。** 换签名团队、账户、工具或应用标识都可能让新安装无法访问旧数据及钥匙串。请勿卸载原 App 或清除数据。更新前在原设备导出完整 JSON 备份和可用的 HTML 凭证。导入文件无法恢复私钥、认领、回应核对或控制原分享链接的权限。

## 数据与核验

本机签名后只向时间戳服务提交数字指纹。回执、区块时间与最终核对分开显示。完整证明和六次确认通过后可保存凭证。联网复核会查询公开区块记录。只有主动创建进度链接或二维码时，才会把原文、署名和证明交给分享服务。持有链接的人可以阅读和转发。签名证明密钥持有，姓名由本人填写。

## 复查与构建

这是原生 SwiftUI 的设备版工程。使用 macOS、完整 Xcode（本次为 27.3）、Node.js 22.13 或更新兼容版。构建脚本保留应用标识，不自动申请证书或安装到设备。输出文件位于 build 目录。

```sh
(cd Readers && npm ci --ignore-scripts --no-audit --no-fund && npm run build)
cmp Readers/kit/letter-kit.txt Shiyin/Resources/LetterKit.html
cmp Readers/kit/trace-kit.txt Shiyin/Resources/TraceKit.html
./Tests/check.command
./Build-IPA.command
```

[许可范围](COPYING.md) · [阅读器依赖](Readers/THIRD_PARTY_NOTICES.txt) · [构建工具声明](notices/esbuild.txt) · [联系静水载舟](mailto:hello@quietengine.site)

仅用合成样本反馈问题。请勿提交个人誓言、真实签名资料、密钥、链接授权、设备日志或 Apple 账户信息。
