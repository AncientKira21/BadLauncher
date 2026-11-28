cask "badlauncher" do
  version "2.4.3"
  sha256 "9bd682367839ab6356067423b3a73a0c3aa640afadb7fc12cc985bde9bf1d653"

  url "https://github.com/AncientKira21/BadLauncher/releases/download/v#{version}/BadLauncher-#{version}.pkg"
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
