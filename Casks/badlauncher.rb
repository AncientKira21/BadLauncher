cask "badlauncher" do
  version "2.4.3"
  sha256 "92145cf9f5acfc9e30c63570e56774bf7234898af5aa8d7f4936da13620cae58"

  url "https://github.com/AncientKira21/BadLauncher/releases/download/#{version}/BadLauncher-#{version}.pkg"
  name "BadLauncher"
  desc "Customizable macOS Launchpad replacement"
  homepage "https://github.com/AncientKira21/BadLauncher"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :tahoe"

  pkg "BadLauncher-#{version}.pkg"

  uninstall pkgutil: "com.ancientkira.badlauncher",
            delete:  "/Applications/BadLauncher.app"

  zap trash: [
    "~/Library/Application Support/LaunchNext",
    "~/Library/Caches/com.ancientkira.badlauncher",
    "~/Library/Preferences/com.ancientkira.badlauncher.plist",
    "~/Library/Saved Application State/com.ancientkira.badlauncher.savedState",
  ]
end
