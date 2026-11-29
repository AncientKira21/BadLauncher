cask "badlauncher" do
  version "2.4.3"
  sha256 "729913c15ce8da41b5d117685e4b6dd16db35c2740411b50a87a313bce949a30"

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
