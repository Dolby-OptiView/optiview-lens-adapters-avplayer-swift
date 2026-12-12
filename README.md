# OptiView Lens adapter for AVPlayer

`LensAdaptersAVPlayer` supports iOS and tvOS 13 and up, requires Xcode 26.2 or later,
and does not require THEOplayer.

## Installation

### Swift Package Manager

Add `https://github.com/Dolby-OptiView/optiview-lens-adapters-avplayer-swift` to your app and select the `LensAdaptersAVPlayer` product. It uses the Lens SDK's
[SwiftPM distribution](https://github.com/Dolby-OptiView/optiview-lens-sdk-swift).

### CocoaPods

Add the [OptiView spec repository](https://github.com/Dolby-OptiView/cocoapods-specs)
to your Podfile:

```ruby
source 'https://github.com/Dolby-OptiView/cocoapods-specs.git'
source 'https://cdn.cocoapods.org/'

target 'MyApp' do
  pod 'OptiView-Lens-Adapters-AVPlayer'
end
```

The pod provides the `LensAdaptersAVPlayer` module and brings in `OptiViewLensSDK`,
whose module is `LensSDK`.

## Usage

Join Lens with one adapter per player on the main queue:

```swift
import AVFoundation
import LensAdaptersAVPlayer
import LensSDK

let adapter = AVPlayerLensAdapter(player: player)
let handle = try Lens.join(LensJoinOptions(namespace: namespace, player: adapter))
```

Join before assigning the first item to observe startup. Keep the handle
while the player is in use and call `handle.dispose()` at teardown. Other
integrations joining Lens with the same `AVPlayer` share its Lens session.
The adapter does not enable or modify AVPlayer's CMCD request headers.

On iOS and tvOS 18+, `onMetricEvent` exposes Apple's startup, stall, seek,
variant, error, and playlist, segment, and key request events. Request
details and Apple's session ID are not sent to Lens: the player adapter API
reports playback facts, not individual requests. Treat raw events as private
because they can contain signed URLs. The adapter reports a loading variant
when Apple identifies it, not a rendered quality or a complete ladder.
Errors carry AVFoundation's code without an HTTP status: in iOS 18 simulator
and macOS playback, failed playlist and segment requests produced no request
metric event and no error log entry. Low latency stays unknown: AVFoundation
has no public API saying an item plays as low-latency HLS.

On older systems the adapter uses player and item observations, notifications,
and access logs. Call `adapter.seek(to:)` to report seeks initiated by your
app; a time jump alone does not identify a seek. An access log can identify
an observed variant, but not the variant now being fetched or rendered.
Live edge and program time are read from seekable ranges and the item's
current date when available.
With `automaticallyWaitsToMinimizeStalling` off, AVPlayer reports buffer underruns as pauses.

Run the offline tests from the repository root:

```sh
swift test --package-path sdks/avplayer
```

## Staging example

The iOS 18+ project in `Example` plays a video-only variant of Apple's public HLS
test stream. Pass `--multivariant` to use its master playlist instead. The app
links `LensSDKDev` for staging only and displays the Lens session ID,
playhead and AVMetrics counts. Use **Flush Lens** to send pending reports.
Open the project in Xcode and run it on a simulator, or build an unsigned
device IPA from `Example`:

```sh
xcodebuild -project LensAVPlayerExample.xcodeproj -scheme LensAVPlayerExample \
  -destination 'generic/platform=iOS' -derivedDataPath .build/device \
  CODE_SIGNING_ALLOWED=NO build
mkdir -p .build/ipa/Payload
ditto .build/device/Build/Products/Release-iphoneos/LensAVPlayerExample.app \
  .build/ipa/Payload/LensAVPlayerExample.app
(cd .build/ipa && zip -r LensAVPlayerExample.ipa Payload)
```
