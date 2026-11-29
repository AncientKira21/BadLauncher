# BadLauncher

<!-- **Languages**: [English](README.md) | [简体中文](i18n/README.zh.md) | [繁體中文](i18n/README.zh-TW.md) | [日本語](i18n/README.ja.md) | [한국어](i18n/README.ko.md) | [Français](i18n/README.fr.md) | [Español](i18n/README.es.md) | [Deutsch](i18n/README.de.md) | [Русский](i18n/README.ru.md) | [हिन्दी](i18n/README.hi.md) | [Tiếng Việt](i18n/README.vi.md) | [Italiano](i18n/README.it.md) | [Čeština](i18n/README.cs.md) | [Polski](i18n/README.pl.md) -->

![GitHub downloads](https://img.shields.io/github/downloads/AncientKira21/BadLauncher/total)

## Download

**[Download here](https://github.com/AncientKira21/BadLauncher/releases/latest)** - Get the latest release (`.dmg`, `.pkg`, or `.zip`)

- **Website**: [ancientkira21.github.io/projects](https://ancientkira21.github.io/projects)
- **Docs**: Unavailable

⭐ Consider starring [BadLauncher](https://github.com/AncientKira21/BadLauncher) and especially [LaunchNext](https://github.com/RoversX/LaunchNext) and [LaunchNow](https://github.com/ggkevinnnn/LaunchNow)!

🖥️ Please also try my not-so-popular open-source Minecraft mod MCArem, I've spent over 4 months on it 🥺

| | |
|:---:|:---:|
| ![](./public/BadLauncher.png) | ![](./public/WindowedMode.png) |
| ![](./public/Settings1.png) | ![](./public/Settings2.png) |

macOS Tahoe removed the Launchpad, and the current Spotlight is cool, but it should be separate, not merged. Please, Apple, at least allow us to switch back. Before that, here is BadLauncher, an almost 1:1 clone of the OG macOS Launchpad so you can have your favorites back.

*Built upon [LaunchNow](https://github.com/ggkevinnnn/LaunchNow) by ggkevinnnn and [LaunchNext](https://github.com/RoversX/LaunchNext) by RoversX - huge thanks to the original projects!❤️*

*LaunchNow has chosen the GPL-3 license. LaunchNext and BadLauncher follow the same licensing terms.*

### Install with Homebrew 🍺

```bash
brew tap AncientKira21/badlauncher https://github.com/AncientKira21/BadLauncher
brew install --cask AncientKira21/badlauncher/badlauncher
```

BadLauncher includes its own built-in updater. The Homebrew cask installs the `.pkg` package and is mainly for installation and manual upgrades.

⚠️ **If macOS blocks the app, run this in Terminal:**
```bash
sudo xattr -r -d com.apple.quarantine /Applications/BadLauncher.app
```
**Why**: BadLauncher releases are not Apple-notarized (Developer ID membership costs $99/year), so macOS Gatekeeper may quarantine downloaded builds. This command removes the quarantine flag to let it run. **Only use this command on apps you trust.**

### Code Signing Status

Local and release builds are signed with a personal Apple Development certificate (not Apple-notarized). If macOS warns on first launch, run the quarantine command above or allow it in **System Settings → Privacy & Security**.

Building from source? See [Configure local code signing](#configure-local-code-signing).

### What BadLauncher Delivers
- ✅ **One-click import & migration** - import directly from macOS's native Launchpad SQLite database (`/private$(getconf DARWIN_USER_DIR)com.apple.dock.launchpad/db/db`), LaunchOS, Launchpad Manager (`.lmy`), Launchpad DB folders (`db`, `db-shm`, `db-wal`), or full BadLauncher/LaunchNext backups
- ✅ **Classic Launchpad experience** - works like the beloved original interface with Classic Liquid Glass, Classic Launchpad, and LaunchOS search bar styles
- ✅ **Hold Option (`⌥`) to uninstall apps** - native 120Hz jiggle mode with `×` badges and native macOS uninstall dialogs
- ✅ **Custom app icons & gallery** - switch between Apps, Launchpad, Launchpad 10.15, or import `.png`, `.icns`, and `.icon` files (plus Finder Get Info icon capture)
- ✅ **Multi-language support** - full internationalization with English, Simplified Chinese, Traditional Chinese, Japanese, French, Spanish, German, Russian, and more
- ✅ **Hide icon labels & custom icon sizes** - adjust icon dimensions, wallpaper blur, and sorting to fit your preferences
- ✅ **Smart folder management** - Core Animation Liquid Glass folders supporting paged and vertical scroll layouts
- ✅ **Fuzzy search and keyboard navigation** - find apps quickly, even with partial or imperfect input
- ✅ **CLI / TUI support** - inspect and operate your layout from the terminal (`badlauncher`)
- ✅ **Hot Corner and native gesture support** - open BadLauncher with corners, trackpad gestures, and 4 / 5 finger options
- ✅ **Drag apps directly to the Dock** - available in Next Engine + Core Animation
- ✅ **Clean right-click context menus** - Open, Show in Finder, Add App to Dock, Move to (pages & folders), Hide/Unhide, Get Info, and Rename
- ✅ **Full backup, restore, and `.lmy` / DB folder export** - back up layouts, settings, saved custom icons, and your active app icon, or transfer layouts to/from older Macs
- ✅ **Built-in auto-updater** - checks GitHub Releases and updates in place with Markdown release notes

### What We Lost in macOS Tahoe
- ❌ No custom app organization
- ❌ No user-created folders
- ❌ No drag-and-drop customization
- ❌ No visual app management
- ❌ Forced categorical grouping


### Data Storage
Application data is safely stored in:
```
~/Library/Application Support/LaunchNext/Data.store
```

### Native Launchpad Integration
Reads directly from the system Launchpad database:
```bash
/private$(getconf DARWIN_USER_DIR)com.apple.dock.launchpad/db/db
```

## Installation

### Requirements
- macOS 26 (Tahoe) or later
- Apple Silicon or Intel processor
- Xcode 26 (for building from source)

### Build from Source

1. **Clone the repository**
   ```bash
   git clone https://github.com/AncientKira21/BadLauncher
   cd BadLauncher
   ```

2. **Open in Xcode**
   ```bash
   open BadLauncher.xcodeproj
   ```

3. <a name="configure-local-code-signing"></a>**Configure local code signing**
   - A paid Apple Developer membership is not required to build or contribute to BadLauncher.
   - Select the **BadLauncher target**, open **Signing & Capabilities**, set **Team** to your team, or `None`, and select any as the signing certificate.
   - Keep Hardened Runtime enabled.
   - Xcode may mark the project file as modified after changing these local settings. Do not include signing-only changes in a pull request.

   | **Xcode local signing settings for BadLauncher** | **Signed release status** |
   | :---: | :---: |
   | <img src="./public/local-code-signing.png" alt="Xcode local signing settings for BadLauncher" width="620"> | <img src="./public/notarized-release-status.png" alt="Signed BadLauncher release status" width="300"> |

4. **Build and run**
   - To launch the app with `⌘+R`, select `My Mac` as the run destination—not `Any Mac`.
   - `Any Mac (arm64, x86_64)` is intended for generic builds and archives; it cannot launch the app for debugging.
   - Press `⌘+B` if you only want to build.

### Command Line Build & Packaging

**Regular Build:**
```bash
xcodebuild -project BadLauncher.xcodeproj -scheme BadLauncher -configuration Release
```

**Universal Binary Build (Intel + Apple Silicon):**
```bash
xcodebuild -project BadLauncher.xcodeproj -scheme BadLauncher -configuration Release ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO clean build
```

**Ship as DMG, PKG, and ZIP:**
```bash
./scripts/ship.sh both   # or: dmg | pkg
```

## Usage

### Getting Started
1. **First Launch**: Complete the guided Setup screen (choose System Launchpad, Classic Preset, LaunchOS, Full Backup, `.lmy` Layout, or Launchpad DB Folder)
2. **Select**: Click to select apps, double-click to launch
3. **Search**: Type to instantly filter applications
4. **Organize**: Drag apps to create folders and custom layouts
5. **Uninstall**: Hold `⌥ Option` to jiggle icons and click `×`
6. **Automate**: Enable CLI in Settings if you want terminal workflows

### Import & Backup Your Launchpad
1. Open Settings (`⌘,`)
2. Click the **"Backup"** tab
3. Choose **Full Backup** (layouts, settings, custom icons), **Launchpad Manager Layout (`.lmy`)**, **System Launchpad Database Folder (`db`, `db-shm`, `db-wal`)**, or scheduled folder backups


### Display Modes
- **Compact**: Floating window with rounded corners
- **Fullscreen**: Full-screen mode for maximum visibility
- **Legacy Engine** and **Next Engine + Core Animation** are available in Settings
- BadLauncher can keep separate settings for fullscreen and compact
- Optional fullscreen menu bar hiding is available; does not need to hide dock.

## Advanced Features

### Search and Folder Experience
- **Fuzzy Search**: Match apps with partial names, abbreviations, and imperfect input
- **Configurable Search Delay**: Tune search debounce timing in Settings
- **Folder Layout Modes**: Choose between Launchpad-like paged folders and vertical scrolling folders
- **Core Animation Folder Rendering**: Smoother folder interaction for larger folders

### Smart Background Interaction
- Intelligent click detection prevents accidental dismissal
- Context-aware gesture handling
- Search field protection

### Performance Optimization
- **Icon Caching**: Intelligent image caching for smooth scrolling
- **Lazy Loading**: Efficient memory usage
- **Background Scanning**: Non-blocking app discovery

### Automation and Activation
- **CLI / TUI**: Manage BadLauncher from the terminal
- **Hot Corner**: Open BadLauncher from a configurable screen corner
- **Experimental native gestures**: 4 / 5 finger pinch and tap actions, including external trackpad device selection
- **Dock drag**: Drag apps directly into the macOS Dock in Next Engine + Core Animation

### App Management
- **Context menu actions**: Open, Show in Finder, Add App to Dock, Move to pages/folders, Hide/Unhide, Get Info, and Rename
- **Option-key uninstall**: Hold `⌥ Option` to jiggle icons and remove apps with native macOS confirmation dialogs

### Update and Backup Tools
- **Update tab**: Check for updates and read Markdown release notes inside Settings
- **Backup tools**: Export and restore full backups (including custom icons), `.lmy` layouts, and macOS Launchpad `db` folders
- **Notification update**: Modern notification API support

### Multi-Display Support
- Automatic screen detection
- Per-display positioning
- Seamless multi-monitor workflows

## Troubleshooting

### Common Issues

**Q: App won't start?**
A: Ensure macOS 26.0+ and check system permissions.

**Q: Which engine should I use?**
A: `Next Engine + Core Animation` is recommended for the best experience. `Legacy Engine` is still available if you need the older compatibility path.

**Q: Why doesn't the CLI command exist yet?**
A: Enable the command line interface in Settings first. BadLauncher can install and remove the managed `badlauncher` command for you.

## Contributing

We welcome contributions! Please:

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/amazing-feature`)
3. Commit changes (`git commit -m 'Add amazing feature'`)
4. Push to branch (`git push origin feature/amazing-feature`)
5. Open a Pull Request

### Development Guidelines
- Follow Swift style conventions
- Add meaningful comments for complex logic
- Test on multiple macOS versions
- Maintain backward compatibility

### Documentation

- [Folder Liquid Glass](Documentation/FolderLiquidGlass.md) — design constraints
  behind the Core Animation grid's glass folder icons, what is verified, and what
  still needs main-app acceptance.
- [Grid diagnostics](scripts/diagnostics/README.md) — manual probes for the grid
  and glass overlay, with their commands and coverage limits.

Unit tests live in `BadLauncherTests` and run with:

```sh
xcodebuild test -scheme BadLauncher -destination 'platform=macOS'
```

## The Future of App Management

As Apple moves away from customizable interfaces, BadLauncher represents a push toward user control and personalization. I still hope Apple brings Launchpad back.

**BadLauncher** isn't just a Launchpad replacement—it's a statement that user choice matters.

---

**BadLauncher** - Reclaim Your App Launcher 🚀

*Built for macOS users who refuse to compromise on customization.*

## Development Tools

- Claude Code 
- Cursor 
- OpenAI Codex CLI
- Perplexity
- Antigravity

- Experimental gesture support is built on [OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) and the fork by [KrishKrosh](https://github.com/KrishKrosh/OpenMultitouchSupport).❤️
- Apple Intelligence (Beta) animated glow visuals are inspired by [IntelligenceGlow](https://github.com/Livsy90/IntelligenceGlow) by Livsy90 and [AppleIntelligenceGlowEffect](https://github.com/jacobamobin/AppleIntelligenceGlowEffect) by jacobamobin, powered on-device by Apple's `FoundationModels` framework. ✨
