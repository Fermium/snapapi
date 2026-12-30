cask "snapapi" do
  version "0.0.0"
  sha256 "REPLACED_BY_THE_FIRST_RELEASE"

  url "https://fermium.ltd.uk/apps/snapapi/releases/#{version}/SnapAPI-#{version}.dmg"
  name "SnapAPI"
  desc "Take pictures from a camera and send them to folders or URLs"
  homepage "https://fermium.ltd.uk/apps/snapapi/"

  livecheck do
    url "https://fermium.ltd.uk/apps/snapapi/latest.json"
    strategy :json do |json|
      json["version"]
    end
  end

  auto_updates true
  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "SnapAPI.app"
  binary "#{appdir}/SnapAPI.app/Contents/Helpers/snapapi"

  uninstall quit:       "com.fermium.snapapi",
            login_item: "SnapAPI"

  zap trash: [
    "~/Library/Application Support/SnapAPI",
    "~/Library/Caches/com.fermium.snapapi",
    "~/Library/Logs/SnapAPI",
    "~/Library/Preferences/com.fermium.snapapi.plist",
  ]
end
