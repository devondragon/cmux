# Written by scripts/dmux/release.sh in devondragon/cmux. Change it there.
cask "dmux" do
  version "VERSION"
  sha256 "SHA256"

  url "https://github.com/devondragon/cmux/releases/download/dmux-v#{version}/dmux-macos-arm64.dmg"
  name "dmux"
  desc "Terminal with vertical tabs for coding agents, a modified version of cmux"
  homepage "https://github.com/devondragon/cmux"

  livecheck do
    url "https://github.com/devondragon/cmux/releases/latest/download/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "dmux.app"
  binary "#{appdir}/dmux.app/Contents/Resources/bin/cmux", target: "dmux"

  uninstall launchctl: "application.com.devondragon.dmux.cua.*",
            quit:      "com.devondragon.dmux"

  # dmux keeps some files in folders of official cmux. Name only those of dmux.
  zap trash: [
    "~/.config/dmux",
    "~/.local/state/cmux/lifecycle/com.devondragon.dmux",
    "~/.local/state/cmux/staging-dmux-last-socket-path",
    "~/Library/Application Support/cmux/*com.devondragon.dmux*",
    "~/Library/Application Support/cmux/cmux-cua/helper/com.devondragon.dmux",
    "~/Library/Application Support/cmux/session-history/*com.devondragon.dmux*",
    "~/Library/Application Support/cmux/staging-dmux-last-socket-path",
    "~/Library/Application Support/cmux/sudo/com.devondragon.dmux",
    "~/Library/Application Support/com.devondragon.dmux",
    "~/Library/Caches/com.devondragon.dmux",
    "~/Library/HTTPStorages/com.devondragon.dmux",
    "~/Library/HTTPStorages/com.devondragon.dmux.binarycookies",
    "~/Library/Logs/cmux/*com.devondragon.dmux*",
    "~/Library/Preferences/com.devondragon.dmux.plist",
    "~/Library/WebKit/com.devondragon.dmux",
  ]
end
