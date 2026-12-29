cask "cam-to-api" do
  version "0.0.0"
  sha256 "REPLACED_BY_THE_FIRST_RELEASE"

  url "https://fermium.ltd.uk/apps/cam-to-api/releases/#{version}/CamToAPI-#{version}.dmg"
  name "Cam to API"
  desc "Send webcam snapshots to your APIs"
  homepage "https://fermium.ltd.uk/apps/cam-to-api/"

  livecheck do
    url "https://fermium.ltd.uk/apps/cam-to-api/latest.json"
    strategy :json do |json|
      json["version"]
    end
  end

  auto_updates true
  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "Cam to API.app"
  binary "#{appdir}/Cam to API.app/Contents/Helpers/camtoapi"

  uninstall quit:       "com.fermium.camtoapi",
            login_item: "Cam to API"

  zap trash: [
    "~/Library/Application Support/Cam to API",
    "~/Library/Caches/com.fermium.camtoapi",
    "~/Library/Logs/Cam to API",
    "~/Library/Preferences/com.fermium.camtoapi.plist",
  ]
end
