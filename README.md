# Anchor: campus navigation for blind and low-vision students

Anchor guides blind and low-vision students around campus with spoken, landmark-by-landmark directions that you confirm one step at a time, plus experimental LiDAR alerts for nearby surfaces.

> The Xcode project, target and source folders are still named `UBAccessNavigator` (the project's original name). The app shows up on the iPhone as **Anchor**.

## Web version for Windows, macOS, and Linux

The `web/` folder contains a browser version of Routes, landmark guidance, Settings, and a clearly labeled Nearby simulation. Install **Node.js 22 or later**, then run these commands from the repository root:

```sh
cd web
npm start
```

Open **http://127.0.0.1:5173**. No Xcode, Docker, account, API key, or dependency installation is required to run the web app. Real LiDAR remains a native iPhone feature.

See **[web/README.md](web/README.md)** for Windows troubleshooting, team setup, feature differences, test commands, and static hosting instructions. The web app uses the same Davis Hall map file as the native project.

**This is a separately maintained browser companion, not a live SwiftUI preview.** Editing Swift screens or routing logic does not update the web app. Only the map JSON is shared. Its interface follows the native screen structure, but the browser executes JavaScript; native app testing still requires Xcode on a Mac. See [what is shared and what needs two updates](web/README.md#what-is-shared-and-what-needs-two-updates).

---

## Native iPhone version

A native iPhone app (Swift, SwiftUI) with three tabs. Each launch opens with a short animation of the Anchor logo drawing itself, ending with "anchor" in the logo's own lettering (traced from the artwork as a vector shape) (about 2 s; tap to skip; a still logo for 0.8 s instead with Reduce Motion or VoiceOver on).

- **Routes**: pick a starting point and destination. Review the route, then follow landmark-based steps that you confirm one at a time. **When guidance starts, the LiDAR camera turns on** above the steps and Anchor says "Camera is on. Anchor will warn you about obstacles in your path." It then gives the same path-aware warnings as Nearby while you walk (Settings → Obstacle camera during routes; on by default, LiDAR iPhones only).
- **Nearby** (experimental): a full-screen camera with ARKit LiDAR depth, in one of two modes (Settings → Warn about):
  - **Things in my path** (default): warns only about what you are walking toward, for example "Obstacle ahead, 2 meters." or "Stop. Wall right in front of you.", and about people, by how they move: "Person walking toward you. Stop.", "Person passing on your left. Keep going.", "Person crossing from your right. Wait." or "Person ahead, walking the same way. Slow down." Standing still it stays quiet, unless you turn sharply or lunge: then it says what is now in front of you. See [Path-aware warnings](#path-aware-warnings).
  - **Anything in front**: the nearest surface in the center of the view, "Warning, object 1.2 meters away.", adding "Back up." within 0.5 m.
  - In both modes, everything found within 5 m gets a **labeled box on the camera view** that follows it, like a hit box in a game ("Obstacle · 1.8 m", "Person · 2.4 m"): orange if it's in your path, cyan otherwise. People also get a stick figure drawn on them, and no other box is ever drawn over a person. The boxes are visual only; warnings are spoken.
- **Settings**: independent switches for spoken directions and nearby audio/haptic alerts (both alerts on by default), the Nearby mode, the alert distance (default 1.5 m) and the obstacle camera during routes. These are saved on the device. During a route, camera warnings are spoken when Speak directions is on and always vibrate.

> **The map is drafted from UB's Davis Hall floor plans (dated July 2014) and has not been checked on site.** It covers the public areas of floors 1–3: both entrances, the main hallways and corridors, elevators, stairwells, restrooms, lounges and the larger classrooms. Distances are estimates measured off the plans. Every route screen says "Drafted from floor plans", and each route carries one "Before you go" warning that doors may be locked and rooms may have changed. The floor plan PDFs are not in the repo.

---

## 1. What has and hasn't been verified

| Part | Status |
|---|---|
| `Core/` (map model, validation, Dijkstra, guidance, depth math, alert logic, path-aware warnings, spoken phrases, floor-change logic) | Compiled with Swift 6.0.3 on Linux. **158 unit tests pass** (`swift test`), including the recorded voice clip check. The path-aware tests render synthetic LiDAR frames of walls, poles, rocks and steps. |
| Launch animation | **Not seen on an iPhone yet.** The logo was redrawn as vector shapes and checked against the original artwork (97% overlap); the timing was previewed in a browser copy of the animation. |
| Outdoor GPS guidance (My location) | Routing, instructions, filtering, re-routing and the demo walk are in `Core/Outdoor/` and covered by the tests (the 8 checks from the automatic-location plan). **Not walked outside yet**, and the two Davis Hall door positions come from OpenStreetMap: confirm them on site. The SwiftUI screen and Core Location code were type-checked against stand-ins only. |
| Path-aware Nearby on a real iPhone | **Not tried yet.** The ARKit, Vision and view-model code was type-checked on Linux against stand-ins for ARKit, Vision and AVFoundation. Walk it once before relying on it; "Anything in front" is still there as a fallback. |
| `campus_map.json` (Davis Hall) | Loads and passes all validation rules, and every one of its 500+ start/destination routes is found without passing through a room (checked by the tests). **Not walked on site yet**: arrival cues, left/right wording and door positions come from the 2014 plans. |
| `UBAccessNavigator.xcodeproj` | Written by hand in Xcode 16's project format. Parsed and every internal reference checked, but **not yet opened in Xcode**. |
| SwiftUI / ARKit / speech code | **Not compiled yet.** It needs Xcode on a Mac. The first build on your Mac is the real check. (`SpeechService`, `VoiceClipLibrary`, `FloorTracker`, `AppSettings` and `AppModel` were type-checked on Linux against stand-ins for AVFoundation, UIKit and CoreMotion, which catches typos but not framework mistakes.) |

If the first build shows errors, paste them back and they can be fixed quickly.

---

## 2. Setup on your M1 MacBook Air

### Requirements
- **Xcode 16 or later.** Xcode 26 is recommended. The project uses Xcode 16's "synchronized folders," so new files in `UBAccessNavigator/` are picked up automatically.
- **iPhone with LiDAR** running **iOS 17 or later**: iPhone 12 Pro / Pro Max or any later Pro model.
- An Apple ID. A free account can install to your own iPhone; the app then expires after 7 days and you re-run it from Xcode.

### Step 1. Check your tools
```bash
xcodebuild -version                       # expect Xcode 16.x or 26.x
swift --version
xcrun --sdk iphoneos --show-sdk-version   # iOS SDK version
```

### Step 2. Run the Core tests (no simulator needed)
```bash
cd UBAccessNavigator
swift test
```
Expected result: `Executed 39 tests, with 0 failures`.

### Step 3. Compile-check both code paths from Terminal
The ARKit files are compiled **only for real devices**, so a simulator build alone doesn't check them. Run both commands:
```bash
# Simulator build (Routes, Settings, Nearby's "unsupported" path)
xcodebuild -project UBAccessNavigator.xcodeproj -scheme UBAccessNavigator \
  -destination 'generic/platform=iOS Simulator' build

# Device build without signing (also compiles the ARKit/LiDAR code)
xcodebuild -project UBAccessNavigator.xcodeproj -scheme UBAccessNavigator \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

### Step 4. Run in the Simulator
1. `open UBAccessNavigator.xcodeproj`
2. Choose any iPhone simulator, then press **⌘R**.
3. Routes and Settings work fully. Nearby says it isn't available in the Simulator, which is expected.

### Step 5. Run on your iPhone
1. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode**, then restart when asked.
2. Connect the iPhone and trust the Mac.
3. In Xcode, select the **UBAccessNavigator** target → **Signing & Capabilities** → **Team**: your Apple ID (Personal Team).
4. If Xcode says the bundle ID is unavailable, change it to something unique, such as `edu.buffalo.<yourUBITname>.UBAccessNavigator`.
5. Select your iPhone as the run destination, then press **⌘R**.
6. If iOS blocks the app on first launch, go to **Settings → General → VPN & Device Management** and trust your developer certificate.

### Fallback if Xcode won't open the project file
1. In Xcode, choose **File → New → Project → iOS App**. Name it `UBAccessNavigator`, with Interface **SwiftUI** and Language **Swift**.
2. Delete the generated `ContentView.swift` and `UBAccessNavigatorApp.swift`.
3. Drag this repo's `UBAccessNavigator/` folder contents (App, Core, Features, Services, Resources, Assets.xcassets) into the project.
4. Set **Minimum Deployments** to iOS 17.0.
5. In the target's **Info** tab, add **Privacy - Camera Usage Description** with the text: "The Nearby tab uses the camera and LiDAR scanner to estimate how far away surfaces are."

---

## 3. Deployment target: iOS 17.0

iOS 17 provides SwiftUI's `@Observable` and `@Bindable`, `sensoryFeedback`, `ContentUnavailableView`, and the two-parameter `onChange`. These keep the code shorter and easier to follow. Every LiDAR iPhone can run iOS 17 or later, so nothing is lost.

The camera preview uses RealityKit's `ARView` rather than `ARSCNView`. Apple marks SceneKit, and with it `ARSCNView`, deprecated as of iOS 26.

---

## 4. How the code is organized

```
UBAccessNavigator/
├─ Package.swift              ← lets `swift test` build Core/ on its own, plus the voice clip generator
├─ Tests/NavigatorCoreTests/  ← 63 unit tests for Core/
├─ Tools/VoiceClips/          ← `swift run anchor-voice-clips`: records the Anchor voice (not part of the app)
├─ UBAccessNavigator.xcodeproj
└─ UBAccessNavigator/         ← everything in here is compiled into the app
   ├─ Core/        Foundation only. No UI, no ARKit. Unit-tested.
   │  ├─ Map/        CampusMap model, MapValidator, JSON loading
   │  ├─ Routing/    RoutePlanner (Dijkstra) + Route + NoRouteDiagnosis
   │  ├─ Guidance/   RouteGuidance: step-by-step state machine
   │  ├─ Depth/      DepthAnalyzer (pure math) + ProximityAlertPolicy
   │  ├─ Floors/     FloorChangeDetector: barometer readings → floor-change check
   │  ├─ Outdoor/    GPS guidance: Geo math, CampusData walkways, OutdoorRouter, InstructionBuilder, LocationFilter, OutdoorNavigator, DemoWalk
   │  └─ Speech/     SpokenPhrases (everything the app can say) + VoiceClipManifest
   ├─ Services/    AppSettings (UserDefaults), SpeechService, VoiceClipLibrary, FloorTracker (CMAltimeter), HapticsService, LocationTracker + NavigationSession (Core Location)
   ├─ Resources/   campus_map.json, Voice/ (recorded Anchor voice clips + voice_manifest.json)
   ├─ Features/
   │  ├─ Routes/     RoutesView → RouteResultView → GuidanceView, schematic
   │  ├─ Nearby/     NearbyView, NearbyViewModel, ARKit session + camera view
   │  ├─ Onboarding/ FloorIntroView (first-launch screen before the Motion & Fitness prompt)
   │  └─ Settings/   SettingsView
   ├─ App/         App entry point, AppModel (shared state)
   └─ Resources/   campus_map.json
```

Data flow for a route:

```
campus_map.json ─► CampusMap.load ─► MapValidator ─► RoutePlanner (Dijkstra)
                                                         │
                       ┌─────────────────────────────────┴───────┐
                    Route                              NoRouteDiagnosis
                       │                                         │
              RouteResultView (summary)                  "No route found"
                       │                              + what blocks it
              RouteGuidance (you confirm each step)
                       │
         GuidanceView ─► SpeechService (or VoiceOver)
```

Data flow for Nearby:

```
ARView (camera) ─► ARSession ─► DepthFrameDelegate (background queue, ≤10 Hz)
                                  ├─ center 30% of the depth map ─► DepthAnalyzer ─► DepthReading
                                  └─ whole depth map + camera pose + floor plane
                                     + Vision stick figures and hands (≈5 Hz) ─► PathScene ─► PathSnapshot
                                  ▼
                 NearbyViewModel (main actor, ticks every 0.2 s)
                   ├─ hides readings older than 0.6 s
                   ├─ "Anything in front": ProximityAlertPolicy ─► haptics / speech
                   └─ "Things in my path": PathAlertPolicy ─► haptics / speech
```

### Path-aware warnings

All of this is plain Swift in `Core/Depth/` (`PathGeometry`, `PathScene`, `PathAlertPolicy`), so it is unit-tested without an iPhone.

1. **Points in the world.** Every 4th depth pixel (about 3,000 per frame) is placed in ARKit's world space using the camera intrinsics and pose. People found by Vision are left out; they are tracked separately.
2. **Floor.** ARKit's floor plane, or the lowest points LiDAR sees, gives the floor height, so a 10 cm rock or a curb can be told apart from the floor.
3. **Short-lived map.** Points between 8 cm and 2 m above the floor go into a 10 cm floor-plan grid that forgets each cell 3 s after it was last seen. Shiny floors reflect lights and windows, which LiDAR can read as bumps just above the floor, so anything lower than 30 cm needs ARKit's *high* depth confidence and must stay in the same spot for 5 frames (about half a second) before it counts. A reflection moves as you move; a rock doesn't. Things stay known for a moment after they leave the camera view, so a sudden turn toward a post you passed is still caught.
4. **Walking direction.** ARKit's position over the last 0.6 s gives speed and direction (the phone can point slightly off to the side). Turning faster than about 115°/s, or speeding up by 0.7 m/s within half a second, counts as a sudden movement.
5. **Corridor.** The nearest map cell in a 70 cm wide corridor along the walking direction is the hazard. Its kind comes from its shape: low and wide = step; low = something on the floor; wide and tall = wall; anything else, posts and poles included, = obstacle.
6. **People.** About 5 times a second, Vision looks for body poses (stick figures) and hands. Something counts as a person only if enough of a stick figure is found: at least 5 joints, shoulders, and a head or hips, so a lone hand or arm never does. The whole stick figure (arms and hands included) and every hand, the user's own too, are left out of the map, and map cells where a person or hand now is are cleared, so an outstretched arm is never reported as an obstacle. A person's depth gives their position, and a tracker gives their walking speed. Each person's movement is then classified against yours over the next 3 s:
   - **Walking toward you** and passing within 60 cm (center to center): head-on, "Stop." Once head-on, they stay head-on until they'd clear you by 80 cm, so a noisy reading can't flip the message back and forth.
   - **Walking toward you** but passing 60 cm–1.5 m to one side, still in front of you: "passing on your left/right. Keep going." This is also what you hear when someone who was heading at you veers off to go around. It's said once per pass, and the side never flips mid-pass.
   - **Walking across** your path and coming within 70 cm: "crossing from your left/right. Wait."
   - **Ahead, going your way**, and you're catching up: "Slow down."
   - **Standing** in your way: "Person ahead, 2 meters."
   The most urgent person is announced first. Anything else in your path takes priority over someone merely passing. Each message has its own vibration: a warning buzz (stop), a strong tap (something ahead) and a light tap (passing).
7. **What gets said.** While walking, warnings start at the alert distance or 2 seconds of walking, whichever is further (up to 3.5 m). The same warning repeats at most every 3 s and only if it got closer; within 0.75 m it becomes "Stop." Standing still, only people on a collision course and what is in front of you right after a sudden movement are announced.

8. **Boxes.** Touching map cells are grouped into objects, each named from its size with the same rules, and matched to the previous frame's objects so they keep their id. Each object's 3D box is projected onto the camera view with ARKit's `projectPoint`, and the rectangle around it is drawn with its name and distance. People's boxes and stick figures come straight from Vision's joints (placed with ARKit's display transform), and any other box touching a person's box is dropped.

Limits: it only knows what the camera has seen, ramps can look like steps, kinds are rough guesses, and LiDAR misses glass and some thin or dark objects. Drop-offs (stairs down, curbs going down) are not detected.

---

## 5. Routing rules

- **Dijkstra** runs on a directed graph. Each bidirectional connection becomes two edges; a `one_way` connection becomes one.
- **Floors are changed by elevator.** Every flight of stairs carries a 10,000 m penalty, so a route takes stairs only when there is no way by elevator (for example, every elevator closed). Such a route says so in "Before you go": "This route uses stairs: there is no way there by elevator right now."
- **Unavailable connections are always excluded.** If an elevator is closed, the route goes another way (another elevator, or stairs as a last resort).
- **Unknown availability** is allowed, but the route shows a "Before you go" warning.
- **Closures are explained.** If every route needs a closed connection, the app shows "No route found" and names it, for example "Elevators, Floor 1 to Floor 3 (unavailable)". It finds this by re-running Dijkstra with closed connections penalized. That relaxed route is used only to explain the failure and is never offered.
- **Rooms are never shortcuts.** A route can start or end at a classroom or lecture hall but never passes through one (Davis 101 has doors on two sides, so this matters). Lounges and seating areas (`open_area`) can be walked through.
- **Nothing is invented.** Instructions are the authored, landmark-based text from the map. Lengths are shown only when recorded; for example, stairs and elevators have none, so the screen says "Length not recorded." No compass directions or turns are generated.

### Outdoor guidance from GPS ("My location")

On the Routes tab, the starting point is **My location (GPS)** unless you pick a landmark. Choose a destination and tap **Start guidance**: Anchor finds you, picks the route and talks you to the right Davis Hall entrance. For a room inside, it picks whichever entrance makes the shorter total walk, then offers **Continue inside** on arrival.

- **Position:** GPS readings worse than 20 m are dropped; the last 4 good ones are averaged, weighted by 1/accuracy².
- **Snapping:** the position is moved onto the nearest walkway. Farther than 25 m from every walkway, it says "Finding your position." and waits.
- **Speech:** the first instruction ("Walk east about 85 meters, then turn right."), "In 20 meters, turn right." before a turn, "Turn right now." at it, "Recalculating." after 3 updates in a row more than 10 m off the route, and "You've arrived at the Davis Hall east entrance." The same sentence is never repeated within 8 seconds. Outdoor directions use the iPhone voice.
- **Screen:** stays on during outdoor guidance, because location updates stop when the screen locks. (True background updates need a real Info.plist file with Background Modes, not added yet.)
- **Clock face:** with the compass, each new route (and Repeat) also says which way the path is from where the phone points: "The path is at your 2 o'clock." Off during the demo walk.
- **Indoors:** 3 positions in a row at least 5 m inside Davis Hall's walls pause outdoor directions ("You're at Davis Hall. Outdoor directions are paused."). They resume after 3 positions outside. The 5 m margin is there because the north walkway passes within 2 m of the building's corner.
- **Data:** `Core/Outdoor/CampusData.swift` (walkways, the two doors and the building outline, from OpenStreetMap). To move a door, stand at it, read the coordinates from Apple Maps and edit its node.
- **Demo walk:** Settings › Demo › **Simulated walk** replaces GPS with a scripted walk from the walkway west of Davis Hall (1.4 m/s, up to ±3 m of noise). **Include a wrong turn** strays 12 m off once so you hear "Recalculating." The screen and the first announcement say "Demo walk". `Resources/DavisDemoWalk.gpx` is the same walk for Xcode › Debug › Simulate Location.

### Demo scenarios (for the December 4 demo)

| Try | Expected |
|---|---|
| North entrance (C100B) → Classroom 301 | One elevator ride from Floor 1 straight to Floor 3 (no stop at Floor 2). 8 steps to confirm, each naming a landmark and an arrival cue. The floor check expects "up 2 floors". |
| The same route with VoiceOver on | Each new step is read automatically when you confirm the last one. Repeat and Previous step work. |
| Classroom 301 → North entrance | Uses the authored reverse directions: "…select Floor 1." |
| East entrance (C100) → Classroom 205 | Walks along the outside wall of the Davis 101 lecture hall, not through it, then up to Floor 2 by elevator (not stairway S103). |
| North entrance → Davis 101 lecture hall | Stays on Floor 1, about 41 m, with the single "Drafted from floor plans" warning. |
| Nearby tab, pointed at a wall about 1 m away | The camera fills the screen with a reading of about 1 m and an orange Warning banner; with alerts on, "Warning, object 1.0 meters away." and a vibration. Closer than 0.5 m: a red banner, "Back up." and a stronger vibration. |

---

## 6. Map file format (`Resources/campus_map.json`)

Each **connection** records:

| Field | Meaning |
|---|---|
| `from`, `to`, `direction` | `bidirectional` or `one_way` |
| `type` | `corridor`, `door`, `stairs`, `ramp`, `elevator`, `bridge` |
| `lengthMeters` | Recorded length, or omitted if unknown. Displayed only. |
| `routingCost` | Optional Dijkstra weight. Defaults to `lengthMeters`; use it for things like elevator waiting time. Never shown as a distance. |
| `availability` | `available` / `unavailable` / `unknown`. Right-now status, such as a stairwell closed for repairs. |
| `verification` | `status` (`simulated` / `unverified` / `verified`), `source`, `checkedOn`, `checkedBy`, `notes` |
| `instructions` | `forward` text, plus `reverse` text (required for bidirectional connections) |

The validator enforces the honesty rules:
- A `fictional_demo` map may only contain `simulated` connections, and other maps may not contain any.
- A `verified` connection needs `checkedOn` and `checkedBy`.

Map `dataStatus` values: `fictional_demo`, `floor_plan_unverified` (the current Davis Hall map: lengths are shown as "estimated from floor plan"), `surveyed_unverified` and `surveyed_verified`. Landmark `kind` values include `room` (never passed through) and `open_area` (a lounge or seating area that routes may cross).

**After walking a route in Davis Hall**, correct its cues and instructions, then set each checked connection's `verification` to `verified` with `checkedOn` and `checkedBy`. When the whole building has been walked, change the map's `dataStatus` to `surveyed_unverified` or `surveyed_verified`.

---

## 7. Accessibility notes

- All text uses system text styles, so Dynamic Type works. Guidance buttons stack vertically when large text sizes don't fit side by side.
- Primary buttons are at least 44–56 pt tall.
- **With VoiceOver on:**
  - Each new guidance step moves VoiceOver focus to the instruction, so VoiceOver reads it. The app doesn't also speak it, to avoid two voices at once.
  - Other speech (Repeat, nearby alerts) goes through VoiceOver announcements.
  - The camera preview and schematic are hidden from VoiceOver or summarized in one line, since the text conveys everything.
- **Without VoiceOver:** the recorded Anchor voice plays (see below), or the iPhone voice if chosen in Settings. Both use the navigation prompt audio mode and duck other audio.
- The colors are system colors with no custom palette, so contrast follows iOS in both light and dark mode.

**Please test on the device:** VoiceOver on, the largest accessibility text size, Bold Text, and Reduce Motion.

### Choosing a route by voice

On the Routes tab the microphone listens as soon as the tab shows; there's nothing to turn on. Say where you are and where you're going ("From Classroom 203 to Floor 3 restroom", "I'm at room 202, take me to the restroom on the third floor", or just "Floor 3 restroom" to start from your GPS position). Anchor reads the trip back, "The route is set from Classroom 203, Floor 2, to Floor 3 restroom. Say yes to start.", and "yes" opens guidance straight away, the same as the Start guidance button, with no route summary in between ("no" starts over). The microphone pauses while Anchor speaks, so it never hears itself.

- Recognition runs on the iPhone when it supports it (`Services/VoiceCommandService.swift`); the matching of place names is plain Swift and tested (`Core/Speech/VoiceRouteCommand.swift`). Room numbers count most, then words like "restroom" or "entrance", then the floor. A vague "the restroom" (one on every floor) isn't guessed.
- The confirmation for Classroom 202 or 203 → Floor 3 restroom is recorded in the Anchor voice; other trips are read in the iPhone voice.
- Needs Microphone and Speech Recognition permission (asked the first time).

### Hands-free route (Classroom 203 → Floor 3 restroom)

This route moves to the next step by itself; nothing needs confirming. The obstacle camera's motion tracking (ARKit) measures how far you've walked and which way the phone points:

- **Straight steps** end after 85% of their measured distance.
- **Steps that end with a turn** (out of the classroom, to the elevators, into the side passage, to the restrooms) end when you make that turn (45° or more within 4 s, after at least half the distance), or once you have walked the whole distance if you walk past without turning. What a straight step leaves unwalked when it ends early carries over to the next step, so the steps after it don't end late.
- **The elevator step** ends when the barometer senses Floor 3 (or ARKit sees the phone rise a floor).

**Record route distances** (Settings › Demo): walk a route once with the camera on and tap the button at each landmark (for a turn, as you turn). Each walking step's distance is saved on the iPhone (Settings shows how many) and used from then on in place of the estimate, so the steps move on exactly where that walk said. "Clear recorded distances" goes back to the estimates.

Each step also gets a direction cue, spoken before the instruction ("Once you're out of the classroom, turn left. The railing will be on your right."). Distances and cues were calibrated from a video of the walk on December 3, 2026 (pace about 0.95 m/s). They live in `Core/Guidance/HandsFree.swift`. A test replays the walk from the video and checks every step moves on by itself at the right place. "I've reached …" still works if a step moves on too early or too late. Needs the obstacle camera on (Settings) and an iPhone with LiDAR; otherwise the route works the usual way. The cues aren't recorded in the Anchor voice yet, so this route uses the iPhone voice.

**Every other route moves on by itself too**, using the map's lengths (from the floor plans, so less exact than the measured demo route) and the barometer for floor changes. There are no Repeat, Previous step or confirm buttons. The confirm button comes back only when a step can't move on by itself: the camera is off, or the step is taking far longer than it should (a slow walk at 0.5 m/s plus 30 s, or 2 minutes for an elevator). "Finish" appears on arrival.

During any route with the camera on, the camera fills the screen as in Nearby, with the step on top.

### Floor changes (barometer)

On steps that change floor (stairs, elevator), Anchor checks the change with the iPhone's **barometer** (`CMAltimeter` relative altitude) and says, for example, "Floor change sensed: you went up 1 floor." If it senses the wrong direction or a different number of floors, it says "Check your floor." It **never moves guidance forward by itself**: the person still confirms each landmark.

- **Why the barometer, not GPS:** GPS altitude is usually unavailable indoors and its error is larger than a floor. The barometer measures changes of well under a meter, indoors.
- **Permission:** Motion & Fitness, not Location. The usage text is `INFOPLIST_KEY_NSMotionUsageDescription` in the target's build settings. On first launch, a short screen (`FloorIntroView`) explains what it's for, then **Continue** shows the iOS prompt. **Not now** turns floor checks off; they can be turned on later in **Settings → Floor changes**, which also shows the permission and links to iPhone Settings if it was denied.
- **Privacy:** air pressure only, no location, nothing leaves the phone. The barometer runs only while a floor-changing step is on screen.
- **Thresholds** (in `Core/Floors/FloorChange.swift`): a change of 2 m or more counts as a floor change, and about 3.5 m counts as one floor. Readings are smoothed over 3 samples. Weather and building ventilation can shift pressure, so test these on real stairs and elevators and tune them.
- The web companion has no barometer, so it has no floor check.

### The Anchor voice (ElevenLabs)

When VoiceOver is off, directions and alerts are spoken by **Matilda**, a friendly, clear ElevenLabs voice. The clips are recorded **ahead of time** and bundled in `Resources/Voice/`:

- The app **never contacts ElevenLabs**. There is no API key in the app or the repo, no network use, no per-use cost, and speech starts instantly, even with no signal indoors.
- `Core/Speech/SpokenPhrases.swift` builds every sentence the app can say from the same code that says it. With the Davis Hall map that's 259 phrases, about 25,600 characters: 74 fixed messages (voice test, both kinds of nearby alert, the camera notice, floor and depth problems) and the rest said along routes.
- **Recorded so far: all fixed messages, plus 531 of the 575 routes** (every demo route included). Since routes change floors by elevator, the map needs 222 phrases. The 6 still missing need about 850 more characters, and the routes that use them are spoken in the iPhone voice.
- **One voice per route.** A route is spoken in the recorded voice only if every phrase of it has a clip; otherwise the iPhone voice speaks the whole route, so it never switches voice halfway. A test fails if a fixed message has no clip, or if a clip is left over from an old map.
- **Settings → Voice** switches to the iPhone voice, which follows the person's Spoken Content voice and speaking rate. Recorded clips always play at their recorded speed.
- With **VoiceOver on**, VoiceOver reads everything in its own voice, as before. Most blind iPhone users have VoiceOver on, so for them the Anchor voice is only heard if they turn VoiceOver off.

**After changing `campus_map.json`**, re-record from the repository root. Only new or changed phrases are recorded, and clips the app no longer uses are removed:

```bash
ELEVENLABS_API_KEY=sk_your_key swift run anchor-voice-clips
```

Then commit the `Resources/Voice` folder. The key is read from the environment only: never put it in a file in this repo. Other options: `--list` prints every phrase, `--dry-run` shows what would be recorded and how many characters it costs, `--budget N` spends at most N characters on the fixed messages and then as many whole routes as fit (with `--first start:destination,…` to choose routes to do first), `--fixed-only` records just the fixed messages, `--prune` only removes unused clips (no key needed), and `--voice-id` / `--voice-name` switch voices.

To record more routes with what's left of a plan, for example 10,000 characters:

```bash
ELEVENLABS_API_KEY=sk_your_key swift run anchor-voice-clips --budget 10000
``` The free ElevenLabs plan is non-commercial only and requires crediting "elevenlabs.io" (shown in Settings → About). A paid plan includes a commercial license.

---

## 8. Nearby: what to test on the iPhone

During a route: tap Start guidance. The first time, iOS asks for camera access; then you should hear the route intro, "Camera is on. Anchor will warn you about obstacles in your path.", and the first step, with the camera showing above the step. Ending the route turns the camera off.

Path mode ("Things in my path", also used during routes), holding the phone at chest height, camera pointing the way you walk:

- **Walk toward a wall:** around 2 m away at a normal pace you should hear "Wall ahead, 2 meters.", then a closer warning, then "Stop. Wall right in front of you." under 0.75 m.
- **Stand still facing the wall:** nothing is said. **Turn away and back sharply:** it's announced straight away.
- **Walk toward a lamp post or a bench:** "Obstacle ahead…".
- **Have someone stand in view and wave:** they get a stick figure and one "Person" box; their hand never gets a box of its own. Hold your own hand in front of the camera: no box, no warning.
- **Put a bag or box on the floor in your path:** "Something on the floor ahead…".
- **Walk alongside a wall:** no warnings.
- **Someone walks straight at you:** "Person walking toward you. Stop." (red banner, warning buzz). If they then step aside to go around: "Person passing on your right. Keep going." (cyan banner, light tap). Someone walking toward you a meter or so to one side: just the "passing" message. Someone walking across where you're about to be: "Person crossing from your left. Wait." Someone crossing well ahead, or who has already gone by: nothing.

Both modes:

- **First Start tap:** the camera permission prompt appears. If you deny it, you get a message with an **Open Settings app** button.
- **Permission changed while the app was in the background:** re-checked when you return.
- **Point at a wall about 1 m away:** the reading should be about 1 m. With alerts on and the distance set to 1 m, alerts fire once, then repeat at most every 3 s.
- **Cover the camera** or point at the sky: "No reliable reading." If alerts are on, you hear "Depth readings unavailable" once after about 1 s.
- **Switch tabs or background the app:** the camera stops. Returning from the background restarts it if it was running.
- **Interruption** (for example, a phone call or Siri): shows "Camera paused by the system."

Limits, also shown in the app: "Anything in front" covers only the center of the view and does not identify objects. Path mode's kinds are rough guesses from shape. Both can miss glass, thin poles, overhangs and drop-offs.

---

## 9. Not in this milestone

There is no backend, accounts, analytics, cloud uploads, paid APIs or LLM calls. Apart from finding people (Vision, on the iPhone), there is no object recognition: path mode's kinds come from shape only. There is no indoor positioning: you confirm each landmark yourself.
