// A tiny app that plays Contents/Resources/clip.wav once and quits. Two copies with different
// bundle IDs give Lanes two separate apps to route.
import AppKit
import AVFoundation

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
guard let url = Bundle.main.url(forResource: "clip", withExtension: "wav"),
      let player = try? AVAudioPlayer(contentsOf: url) else { exit(1) }
player.play()
RunLoop.main.run(until: Date().addingTimeInterval(player.duration + 0.5))
