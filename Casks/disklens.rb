cask "disklens" do
  version "3.0.0"
  sha256 "0f8b7165b9f6a55a91ca749c671a19d60c648db8fd4e8937b2e0f3a2858f7cf5"

  url "https://github.com/mohitkale/disklens/releases/download/v#{version}/DiskLens-#{version}-macOS.zip"
  name "DiskLens"
  desc "Disk space analyser and cleaner that explains before it cleans"
  homepage "https://github.com/mohitkale/disklens"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "DiskLens.app"

  uninstall quit: "com.mohitkale.DiskLens"

  zap trash: [
    "~/Library/Application Support/DiskLens",
    "~/Library/Caches/com.mohitkale.DiskLens",
    "~/Library/Preferences/com.mohitkale.DiskLens.plist",
    "~/Library/Saved Application State/com.mohitkale.DiskLens.savedState",
  ]

  caveats <<~EOS
    DiskLens isn't notarized by Apple, so macOS stops the first launch.
    Open it once and dismiss the warning, then go to
    System Settings > Privacy & Security and click Open Anyway.
  EOS
end
