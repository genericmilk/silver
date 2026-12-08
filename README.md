<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="Silver app icon">

# Silver

**A Git client that feels like it shipped with your Mac.**

Native SwiftUI. On-device Apple Intelligence. Nothing to configure.

<p>
  <a href="https://github.com/genericmilk/silver/releases/latest"><img src="docs/badges/download.svg" alt="Download v1.0.0" height="20"></a>
  <img src="docs/badges/macos.svg" alt="macOS 26 or later" height="20">
  <img src="docs/badges/swift.svg" alt="Swift 6" height="20">
  <img src="docs/badges/universal.svg" alt="Universal: Apple silicon and Intel" height="20">
</p>

<a href="https://github.com/genericmilk/silver/releases/latest"><b>Download Silver for Mac →</b></a>

<br><br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/changes-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/changes-light.png">
  <img src="docs/images/changes-light.png" alt="Silver showing a side-by-side diff with a commit message written by Apple Intelligence" width="100%">
</picture>

</div>

<br>

## A home for your repositories

Silver opens to a project library, not an empty window. Pin the repositories you live in, and give each one a colour and an SF Symbol or your own image so you can spot it at a glance. Search with a few keystrokes and press Return. Press **⌘T** anywhere to jump to another project.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/picker-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/picker-light.png">
  <img src="docs/images/picker-light.png" alt="The Silver project library with pinned and recent projects, each with its own colour and icon" width="100%">
</picture>

## Commit messages, written for you

Press **Write** and Silver drafts a summary and description from the files you've checked. It describes what the change does, like "Add login controller and session handling", rather than listing the files it touches. By default it uses Apple Intelligence through the on-device Foundation Models framework, so **your code never leaves your Mac**. The draft is just a starting point: edit it, rewrite it, or ignore it.

You can switch to **Claude**, **OpenAI** or **OpenRouter** with your own API key if you like. Keys are stored in the macOS Keychain, and nothing is sent until you choose Write.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/intelligence-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/intelligence-light.png">
    <img src="docs/images/intelligence-light.png" alt="Intelligence settings with Apple Intelligence ready on this Mac" width="520">
  </picture>
</p>

## History you can actually read

Search the last 500 commits on any branch. Select one to see who made it, when, and every file it touched. Diffs come with line numbers, folded context and synchronised side-by-side scrolling. Images and audio show as real before and after previews, not "binary file changed".

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/history-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/history-light.png">
  <img src="docs/images/history-light.png" alt="Commit history with an image preview of a newly added app icon" width="100%">
</picture>

## Everything you need, nothing you don't

<table>
<tr>
<td width="50%" valign="top">

### ✓ Changes
Every changed file starts checked. Uncheck what you don't want and commit. Silver leaves your staged and unstaged work exactly as it was. If you prefer, explicit staging is still there.

</td>
<td width="50%" valign="top">

### ⑂ Branches
Create, switch, fetch, pull and push. Pull automatically merges diverged history, and a push rejected by incoming commits fetches, merges and retries. GitHub large-file rejections automatically move files over 100 MiB in unpublished commits to Git LFS and retry the upload. Silver keeps the original commits as a local recovery backup. Uncommitted work and staging are preserved; conflicting commits cancel the update and leave your work intact. If uncommitted work blocks a switch, **Bring Changes** carries it to the new branch, and Silver keeps a backup if anything conflicts.

</td>
</tr>
<tr>
<td valign="top">

### ◐ Diffs
Inline or side-by-side, with aligned replacement rows, optional wrapping and context you expand inline. Syntax highlighting covers Swift, JavaScript, TypeScript, Python, PHP, Ruby, C-family languages, HTML/XML, CSS, SQL and common configuration formats. You never see raw hunk markers or hashes.

</td>
<td valign="top">

### ⌫ Safe discards
Discard one file or everything. The confirmation tells you exactly what will be lost, and new files go to the Trash rather than disappearing.

</td>
</tr>
<tr>
<td valign="top">

### Aa Make it yours
Light or dark, nine accent colours, interface and code fonts, density and line spacing. In Settings → Editor, customise separate light and dark palettes for code, syntax, gutters and added/removed lines, including background strength, with live previews and resettable presets. Silver remembers how wide you like the sidebar and each pane.

</td>
<td valign="top">

### ⌘ Keyboard first
The actions you use most have shortcuts, including commit, refresh and switching projects. Silver follows the macOS conventions you already know, in a window or in full screen, and can go full screen whenever you open a project.

</td>
</tr>
</table>

<p align="center">
  <img src="docs/images/appearance-dark.png" alt="Appearance settings with accent colours, typography and density options" width="520">
</p>

## Install

1. Download **Silver-1.0.0.dmg** from the [latest release](https://github.com/genericmilk/silver/releases/latest).
2. Open it and drag **Silver** to **Applications**.
3. Silver is ad-hoc signed rather than notarised, so macOS asks before the first launch. Open **System Settings → Privacy & Security** and click **Open Anyway**. Alternatively, run:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Silver.app
   ```

**Requirements:** macOS 26 or later, on Apple silicon or Intel. Writing with Apple Intelligence needs a Mac that supports it, with Apple Intelligence turned on.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Open Repository | <kbd>⌘</kbd> <kbd>O</kbd> |
| Clone Repository | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>O</kbd> |
| New Repository | <kbd>⌘</kbd> <kbd>N</kbd> |
| Switch Project | <kbd>⌘</kbd> <kbd>P</kbd> |
| Project Library | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>L</kbd> |
| Commit | <kbd>⌘</kbd> <kbd>Return</kbd> |
| Refresh | <kbd>⌘</kbd> <kbd>R</kbd> |
| Toggle Sidebar | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |

## Privacy

- **No accounts, analytics or telemetry.**
- Silver runs `/usr/bin/git` directly with argument arrays and uses your existing credential helper or SSH keys. Configure authentication outside Silver, as you do for the command line.
- Apple Intelligence runs entirely on your Mac. A hosted provider receives a (possibly truncated) diff only when you press **Write** with that provider selected.
- Silver never commits, pushes or discards anything on its own.

## Build from source

Requires Xcode 26 or later.

```sh
git clone https://github.com/genericmilk/silver.git
cd silver
./scripts/build.sh        # builds a Debug copy and launches it
```

Or open `Silver.xcodeproj` and run the **Silver** scheme. `project.yml` is the [XcodeGen](https://github.com/yonaskolb/XcodeGen) source; after changing the project structure, run `xcodegen generate`. The checked-in project builds without XcodeGen.

The first build downloads checksum-verified Git LFS 3.8.1 binaries from the official release and bundles a universal helper. Subsequent builds use the cached copy. No separate Git LFS installation is needed to use Silver.

### Tests

```sh
./scripts/test.sh
```

The test script prepares the same Git LFS helper used by the app. After that initial download, the tests use disposable local repositories and local bare remotes, so they need no network access or credentials. They cover commits with bodies, selected-file commits that leave excluded work alone, staging, literal filenames, branch switching with Bring Changes and conflict backups, failed-switch recovery, detached HEAD, rename detection, binary and media previews, diff alignment, cloning, fetching, pulling, pushing, automatic divergence recovery, large-file rejection and LFS uploads, preserved uncommitted work, and conflict rollback. With Git LFS already on your PATH, you can also run `swift test` directly.

<details>
<summary><b>Implementation notes</b></summary>

<br>

- Silver is built with SwiftUI on macOS 26, with AppKit only where the system requires it, such as window chrome and the Dock icon.
- The app is not sandboxed because it runs Git against local paths, hooks and credentials. It uses the hardened runtime.
- Checking a file in Changes doesn't touch the Git index. Commit includes only the checked files and keeps excluded staged and unstaged changes intact.
- Merge commits are compared against their first parent.
- Imported project images are stored as small PNGs in Application Support, so moving the original doesn't break the icon.
- Provider requests follow the [Apple Foundation Models](https://developer.apple.com/documentation/foundationmodels/generating-content-and-performing-tasks-with-foundation-models), [Claude Messages](https://platform.claude.com/docs/en/api/messages/create), [OpenAI Chat Completions](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create) and [OpenRouter Chat Completions](https://openrouter.ai/docs/api/api-reference/chat/send-chat-completion-request) interfaces. Model identifiers can be edited in Settings, and long diffs are shortened file by file so every checked file fits in the model's context.
- Project icons spring on arrival and hover, diffs cross-fade with a Core Animation transition, and each commit fires a small `CAEmitterLayer` burst. All motion can be turned off in Settings and respects Reduce Motion.

</details>

