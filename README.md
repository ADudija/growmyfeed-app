<div align="center">

<img src=".github/icon.png" width="128" height="128" alt="GrowMyFeed icon">

# GrowMyFeed

**Your agent writes. You swipe. Your feed grows.**

A native macOS app that turns your own AI agent into a content studio for TikTok and Instagram slideshows.

**🌐 [adudija.github.io/growmyfeed-app](https://adudija.github.io/growmyfeed-app/)**

[![Download](https://img.shields.io/badge/Download-latest%20release-D97757?style=for-the-badge&logo=apple&logoColor=white)](../../releases/latest)
&nbsp;
![macOS 15.4+](https://img.shields.io/badge/macOS-15.4%2B-111?style=for-the-badge&logo=apple)
&nbsp;
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?style=for-the-badge&logo=swift&logoColor=white)

</div>

---

<p align="center">
  <img src=".github/screens/swipe.png" alt="Swipe through drafts your agent made" width="900">
</p>

## 📸 A look inside

<table>
<tr>
<td width="50%"><img src=".github/screens/ask.png" alt="Ask your agent for posts in Magic"><br><sub><b>Magic</b> · ask your agent for posts, keep or skip each one</sub></td>
<td width="50%"><img src=".github/screens/edit.png" alt="Edit any slide"><br><sub><b>Edit</b> · change words, style, position and pictures</sub></td>
</tr>
<tr>
<td width="50%"><img src=".github/screens/settings-Agent.png" alt="Pick your agent"><br><sub><b>Your agent</b> · Claude Code, Codex, OpenClaw or Hermes</sub></td>
<td width="50%"><img src=".github/screens/settings-Feedback.png" alt="Send feedback"><br><sub><b>Feedback</b> · ideas and bug reports straight from the app</sub></td>
</tr>
</table>

## ✨ What it does

| | |
|---|---|
| 🤖 **Brings your own agent** | Uses the agent you already pay for (Claude Code, Codex, OpenClaw or Hermes), signed in with your own account. No extra AI bill. |
| 🖼️ **Makes slideshows** | Hooks, captions and photo slides written for *your* feed, from a short brief about your account. |
| 👆 **Swipe to approve** | Every draft waits for you. Swipe right to keep it, left to skip it. Nothing is posted without your say. |
| 📅 **Plan and schedule** | A calendar for the week, reminders when it's time to post, and **Send to phone** to post from the Instagram or TikTok app. |
| 📈 **Learns what works** | Looks at how your posts did and tells your agent what to make more of. |
| 🔌 **Works inside your agent** | Turn on one switch and ask for posts straight from your agent's own chat, through a built-in MCP server. |
| 🗂️ **Your files stay yours** | Drafts and pictures live in a folder on your Mac. |

## 📥 Download

1. Grab the latest `GrowMyFeed.dmg` from **[Releases](../../releases/latest)**.
2. Drag **GrowMyFeed** into **Applications** and open it.
3. Pick your agent in the welcome screen and write a few lines about your account.

Updates arrive by themselves inside the app (**GrowMyFeed › Check for Updates…**).

> **Connecting Instagram directly** is waiting for Meta's app review. Until then, use **Send to phone**.

## 🧱 How it's built

```
App/        SwiftUI macOS app: swipe deck, calendar, settings, menu bar and notch
Shared/     Models, storage, posting, licensing (shared by the app and the CLI)
CLI/        `growmyfeed` command line + MCP server your agent talks to
Tests/      Unit tests
web/        Cloudflare Pages Functions: TikTok/Instagram sign-in, picture hosting, feedback
worker/     Cloudflare Worker that publishes scheduled posts
server/     Tests for the web functions (Vitest)
scripts/    Icon and release tooling (Sparkle updates)
```

No secrets live in this repository. App IDs, client secrets and signing keys are set as Cloudflare secrets or in a git-ignored `Config/Secrets.xcconfig`.

## 🛠️ Build from source

Requirements: Xcode 16.3+, macOS 15.4+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
```

```bash
xcodegen generate && open GrowMyFeed.xcodeproj
```

Server tests:

```bash
cd server && npm install && npm test
```

Deploying your own sign-in server is described in [`server/README.md`](server/README.md).

## 💬 Feedback and ideas

Use **Settings › Feedback** (or **Help › Send Feedback…**) in the app, or [open an issue](../../issues).

## 🔒 Security

Found a security problem? Please don't open a public issue. Email **support@growmyfeed.app** instead.

## 🙏 Credits

Sample photos from [Unsplash](https://unsplash.com) (see [`img/CREDITS.txt`](img/CREDITS.txt)). Updates by [Sparkle](https://sparkle-project.org). Agent logos are trademarks of their owners.

<div align="center">
<sub>Made on a Mac, for people who would rather post than plan.</sub>
</div>
