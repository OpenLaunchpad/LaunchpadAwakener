// swift-tools-version: 6.2

import PackageDescription

// Every line of real code lives here; the Xcode project holds only the thin binary shells (app,
// daemon, payload and the payload's Objective-C entry file, text input helper, standalone app).
// Modules are split by which binary links them, because the app must not pull in the daemon's
// privileged dependencies and the payload must stay as small as possible — it gets mapped into
// someone else's process. The springboard itself is one module both of its hosts link: the payload
// in the Dock and the standalone app.

/// Links private frameworks whose classes `LaunchpadAwakenerPrivateInterfaces` declares. Their stubs are in
/// the SDK's `System/Library/PrivateFrameworks`, which is not searched by default; the linker resolves the
/// absolute path below inside the SDK. Linking loads them, and makes them a condition of loading at all: link only
/// what is in every process that links them already. CalendarUIKit, which draws the Calendar's icon of the day, is
/// neither linked nor loaded: it would bring AppKit, SwiftUI, EventKit and MapKit into the Dock, so the springboard
/// composes that icon itself (`CalendarIconText`).
func linkingPrivateFrameworks(_ frameworkNames: [String]) -> [LinkerSetting] {
    [.unsafeFlags(["-F/System/Library/PrivateFrameworks"])] + frameworkNames.map { .linkedFramework($0) }
}

let package = Package(
    name: "LaunchpadAwakenerPackage",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        // Linked by the app target, and the only product it links: the app core comes with it. A second
        // product on the app target risks Xcode linking the payload framework into the app as well.
        .library(name: "LaunchpadAwakenerAppUI", targets: ["LaunchpadAwakenerAppUI"]),
        // The app's logic, for its tests; the app target reaches it through LaunchpadAwakenerAppUI.
        .library(name: "LaunchpadAwakenerAppCore", targets: ["LaunchpadAwakenerAppCore"]),
        // Linked by the privileged daemon target.
        .library(name: "LaunchpadAwakenerDaemonCore", targets: ["LaunchpadAwakenerDaemonCore"]),
        // Linked by the injected payload target.
        .library(name: "LaunchpadAwakenerPayloadCore", targets: ["LaunchpadAwakenerPayloadCore"]),
        // Linked by the text input helper, the LaunchAgent that hosts the springboard's text fields.
        .library(name: "LaunchpadAwakenerTextInputCore", targets: ["LaunchpadAwakenerTextInputCore"]),
        // Linked by the standalone app, which draws the springboard in a window of its own.
        .library(name: "LaunchpadAwakenerStandaloneCore", targets: ["LaunchpadAwakenerStandaloneCore"]),
        .library(name: "LaunchpadAwakenerShared", targets: ["LaunchpadAwakenerShared"]),
        // The request types the app and the injected payload speak to each other.
        .library(name: "LaunchpadAwakenerPayloadInterface", targets: ["LaunchpadAwakenerPayloadInterface"]),
    ],
    dependencies: [
        // Privileged-helper plumbing: SMAppService installation, typed XPC request/response, and the
        // two injection paths (dlopen and mach_vm_remap).
        //
        // Pinned exactly, as DockIconOverride does: `from:` resolves forward to 0.4.0, which no
        // longer has the `InjectApplicationViaRemapRequest` the app core still sends.
        //
        // To develop against a local checkout, replace this line with:
        //   .package(path: "../../swift-helper-service")
        .package(url: "https://github.com/Mx-Iris/swift-helper-service", exact: "0.1.4"),
        // `@Loggable` and `#log` for the payload's logging, and `ObjCRuntimeToolbox` for every call into
        // and hook on a class that has no header. Already in the graph through swift-helper-service;
        // named here because the payload uses it directly.
        //
        // 0.17.2 is the floor: it declares `ObjCRuntimeToolbox-Static` `.static`, so a build that
        // would link it into two images fails instead of quietly turning it into an @rpath dylib the
        // payload could not carry into the Dock, and its `DynamicObject` hands an initialiser its
        // receiver, so `[[Class alloc] init…]` returning nil no longer over-releases inside the Dock.
        .package(url: "https://github.com/Mx-Iris/FrameworkToolbox", from: "0.18.0"),
        // The standalone app's global shortcut: a recorder for its settings and a Carbon hot key, which
        // needs no permission. Only the standalone module links it.
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
        // The two apps' interfaces are AppKit on the same stack as the scaffold's projects. None of
        // these reaches the payload, the daemon or the text input helper.
        //
        // Xibless base classes, the `hierarchy {}` DSL, stacks, and builders for toolbars and menus.
        // The trait is required: this package links AppKitPlus itself, and without the trait
        // UIFoundation declares a second `NSEdgeInsets: Equatable`, so `==` turns ambiguous wherever both
        // are visible. Xcode does not rebuild already-built dependencies when a trait changes: clear
        // the derived data after changing the trait list.
        .package(url: "https://github.com/Mx-Iris/UIFoundation", from: "0.44.0", traits: ["AppKitPlus"]),
        // UIKit's APIs spelled the AppKit way: diffable data sources, cell registrations, content
        // configurations. A binary framework with no API or ABI stability promised yet, and `from:`
        // accepts every later 0.x minor, so read the release notes before updating.
        .package(url: "https://github.com/AppKitSupportProgram/AppKitPlus-Release", from: "0.21.0"),
        // `observe {}`, `UIBinding` and the AppKit presentation and control bindings. The fork tracks
        // upstream and adds the AppKit bindings this package uses (table and outline selection).
        .package(url: "https://github.com/MxIris-Library-Forks/swift-navigation", from: "2.11.101"),
        .package(url: "https://github.com/SnapKit/SnapKit", .upToNextMajor(from: "6.0.0")),
        // Both apps update themselves through it, each from a feed of its own on the GitHub Release. A
        // binary framework; only the two apps link it. Its generate_appcast, which AppRelease runs while
        // publishing, comes from this same package, so feed and framework always agree.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // Names, versions and paths shared by all three binaries. No dependencies on purpose —
        // anything heavier would end up inside the payload.
        .target(name: "LaunchpadAwakenerShared"),

        // Declarations of the private Objective-C classes of IconServices, IconFoundation, SkyLight and
        // QuartzCore that the springboard and its hosts call directly — exported classes, declared as macOS
        // 26.6.2 and 27.2 implement them. No AppKit, since the payload imports this.
        .target(name: "LaunchpadAwakenerPrivateInterfaces"),

        // AppKit's private methods the text input helper calls, kept apart so that importing the module
        // above never brings AppKit into the payload.
        .target(
            name: "LaunchpadAwakenerAppKitPrivateInterfaces",
            dependencies: ["LaunchpadAwakenerPrivateInterfaces"]
        ),

        // What the app and the payload say to each other over their direct XPC channel. Both sides
        // link this, so it holds request types and nothing else.
        .target(
            name: "LaunchpadAwakenerPayloadInterface",
            dependencies: [
                .product(name: "HelperCommunication", package: "swift-helper-service"),
            ]
        ),

        // App side: daemon lifecycle, target-process monitoring, injection orchestration.
        .target(
            name: "LaunchpadAwakenerAppCore",
            dependencies: [
                "LaunchpadAwakenerShared",
                "LaunchpadAwakenerPayloadInterface",
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
                .product(name: "HelperClient", package: "swift-helper-service"),
                .product(name: "HelperCommunication", package: "swift-helper-service"),
                .product(name: "HelperPeer", package: "swift-helper-service"),
                // Interface-only: the app sends these requests but must not link the
                // implementations, which pull in MachInjector and only make sense as root.
                .product(name: "InjectionServiceInterface", package: "swift-helper-service"),
                .product(name: "FilesServiceInterface", package: "swift-helper-service"),
                .product(name: "InjectedEndpointRegistryServiceInterface", package: "swift-helper-service"),
            ]
        ),

        // AppKit pieces both apps use: the System Settings–style grouped form, windows sized to their
        // content, whether a launch is the one at login, and the iOS style switch both settings show.
        // Linked by the injected app's interface and by the standalone app; never by the payload or the
        // daemon.
        .target(
            name: "LaunchpadAwakenerSharedUI",
            dependencies: [
                "LaunchpadAwakenerShared",
                .product(name: "UIFoundation", package: "UIFoundation"),
                .product(name: "UIFoundationToolbox", package: "UIFoundation"),
                .product(name: "AppKitPlus", package: "AppKitPlus-Release"),
                .product(name: "AppKitNavigation", package: "swift-navigation"),
                .product(name: "SnapKit", package: "SnapKit"),
            ]
        ),

        // How both apps update themselves: Sparkle's updater, the reminders a background app shows of an
        // update a scheduled check found, and the record of a relaunch that finished an update. Linked by
        // the injected app's interface and by the standalone app, so nothing else carries Sparkle.
        .target(
            name: "LaunchpadAwakenerUpdating",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
            ]
        ),

        // The injected app's interface: its delegate, the control panel, the menu bar item and the
        // organizer window. What they show and decide comes from the app core; this module only lays it
        // out and forwards the user's actions.
        .target(
            name: "LaunchpadAwakenerAppUI",
            dependencies: [
                "LaunchpadAwakenerAppCore",
                "LaunchpadAwakenerSharedUI",
                "LaunchpadAwakenerUpdating",
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
                .product(name: "UIFoundation", package: "UIFoundation"),
                .product(name: "UIFoundationToolbox", package: "UIFoundation"),
                .product(name: "AppKitPlus", package: "AppKitPlus-Release"),
                .product(name: "AppKitNavigation", package: "swift-navigation"),
                .product(name: "SnapKit", package: "SnapKit"),
            ]
        ),

        // Daemon side: hosts the service implementations that need root.
        .target(
            name: "LaunchpadAwakenerDaemonCore",
            dependencies: [
                "LaunchpadAwakenerShared",
                .product(name: "HelperServer", package: "swift-helper-service"),
                .product(name: "HelperService", package: "swift-helper-service"),
                .product(name: "HelperCommunication", package: "swift-helper-service"),
                .product(name: "InjectionServiceImplementation", package: "swift-helper-service"),
                .product(name: "FilesServiceImplementation", package: "swift-helper-service"),
                // Remembers where each injected payload can be reached, so a relaunched app can find
                // the payloads that are still resident.
                .product(name: "InjectedEndpointRegistryServiceImplementation", package: "swift-helper-service"),
            ]
        ),

        // The springboard itself — the layout library and macOS 15's interface — for whichever process
        // draws it: the Dock through the payload, or the standalone app. It reaches its host only
        // through `SpringboardHost`, and links neither AppKit nor anything Dock-specific, since the
        // payload carries it into the Dock.
        .target(
            name: "LaunchpadAwakenerSpringboardCore",
            dependencies: [
                // For the kill switch's path, which the app's window also toggles.
                "LaunchpadAwakenerShared",
                "LaunchpadAwakenerPrivateInterfaces",
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
            ],
            // CoreServices for LaunchServices' C functions, which reach the running applications' badges;
            // IconFoundation for the live icons' layers and the canvas the Calendar's text is drawn on, CoreUI for
            // the Clock's hands, read out of the Clock's asset catalog; SkyLight for the notification that the icon
            // appearance has changed. Not CalendarUIKit: it would bring some thirty frameworks into the Dock, so the
            // Calendar's icon of the day is composed here, as CalendarUIKit composes it.
            linkerSettings: linkingPrivateFrameworks(["IconServices", "IconFoundation", "CoreUI", "SkyLight"])
                + [.linkedFramework("CoreServices")]
        ),

        // Payload side: what runs inside the host process, around the springboard — the Dock's side of
        // the host, the hooks and the entry. Keep this dependency list minimal — every library here is
        // mapped into a process that did not ask for it. `HelperPeer` and `HelperClient` are here
        // because the payload publishes an endpoint the app can reach it on; without that the app
        // cannot tell an injected Dock from an uninjected one, or say that the hooks did not go in.
        //
        // `ObjCRuntimeToolbox-Static` for the hooks and every call into the Dock's own classes, which no
        // framework exports: rather than the `.dynamic` product, because the payload has to be
        // self-contained, with nothing to find through @rpath inside the Dock. Its state is then per image,
        // which is fine as long as the Dock holds one copy.
        .target(
            name: "LaunchpadAwakenerPayloadCore",
            dependencies: [
                "LaunchpadAwakenerShared",
                "LaunchpadAwakenerPrivateInterfaces",
                "LaunchpadAwakenerSpringboardCore",
                "LaunchpadAwakenerPayloadInterface",
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
                .product(name: "ObjCRuntimeToolbox-Static", package: "FrameworkToolbox"),
                .product(name: "HelperClient", package: "swift-helper-service"),
                .product(name: "HelperPeer", package: "swift-helper-service"),
                .product(name: "InjectedEndpointRegistryServiceInterface", package: "swift-helper-service"),
            ]
        ),

        // Standalone app side: the springboard's other host — a window of its own over the whole screen,
        // the replicas of the Dock's layer classes, the wallpaper from its file — and the app around it:
        // its delegate, main menu and settings window. Links AppKit.
        .target(
            name: "LaunchpadAwakenerStandaloneCore",
            dependencies: [
                "LaunchpadAwakenerPrivateInterfaces",
                "LaunchpadAwakenerSpringboardCore",
                "LaunchpadAwakenerSharedUI",
                "LaunchpadAwakenerUpdating",
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "UIFoundation", package: "UIFoundation"),
                .product(name: "UIFoundationToolbox", package: "UIFoundation"),
                .product(name: "AppKitPlus", package: "AppKitPlus-Release"),
                .product(name: "AppKitNavigation", package: "swift-navigation"),
                .product(name: "SnapKit", package: "SnapKit"),
            ],
            linkerSettings: linkingPrivateFrameworks(["IconServices", "IconFoundation", "SkyLight"])
        ),

        // Text input helper: hosts the search and rename fields in a window that never goes on screen, so
        // that input methods work in them; the payload shows the window in the Dock and forwards the keys.
        .target(
            name: "LaunchpadAwakenerTextInputCore",
            dependencies: [
                "LaunchpadAwakenerAppKitPrivateInterfaces",
                "LaunchpadAwakenerShared",
                .product(name: "OSToolbox", package: "FrameworkToolbox"),
            ]
        ),

        // Shared test infrastructure: fixtures and helpers. Not a product, so nothing outside the
        // package can link it and it never ends up in a shipped binary.
        .target(
            name: "TestingSupport",
            dependencies: ["LaunchpadAwakenerSpringboardCore"],
            path: "Tests/TestingSupport"
        ),
        .testTarget(name: "TestingSupportTests", dependencies: ["TestingSupport"]),

        // The springboard's logic — the data layer, the interface's rules and its layers drawn off screen.
        // Nothing in these tests creates a window or touches the Dock.
        .testTarget(
            name: "LaunchpadAwakenerSpringboardCoreTests",
            dependencies: ["LaunchpadAwakenerSpringboardCore", "TestingSupport"],
            // macOS 15.5's own copy, which the exclusion list and default layout are checked against; and
            // what NSGlassEffectView set up in a key window on 26 and 27, which the glass tables are.
            resources: [.copy("Resources/LaunchPadLayout.plist"), .copy("Resources/GlassActiveReadings.json")]
        ),

        // The standalone host's own rules: which picture of a dynamic wallpaper shows, the icon style
        // table, the room left for the Dock. Nothing here opens a window.
        .testTarget(
            name: "LaunchpadAwakenerStandaloneCoreTests",
            dependencies: ["LaunchpadAwakenerStandaloneCore"]
        ),

        // The shared AppKit pieces' rules: the grouped form's rows and separators, where a window sized
        // to its content opens, how a launch at login is told apart. Nothing here goes on screen.
        .testTarget(
            name: "LaunchpadAwakenerSharedUITests",
            dependencies: ["LaunchpadAwakenerSharedUI", "LaunchpadAwakenerShared"]
        ),

        // The updater's rules: which feed a build reads, when a background app reminds of an update rather
        // than letting Sparkle show it, the relaunch record. Nothing here checks for an update.
        .testTarget(
            name: "LaunchpadAwakenerUpdatingTests",
            dependencies: ["LaunchpadAwakenerUpdating"]
        ),

        // The organizer window's views in a window that is never ordered front: where a drop on the
        // sidebar lands, and how the status bar lays out its message. A stand-in for the payload channel
        // feeds the view model a layout, so nothing here touches the Dock.
        .testTarget(
            name: "LaunchpadAwakenerAppUITests",
            dependencies: [
                "LaunchpadAwakenerAppUI",
                "LaunchpadAwakenerAppCore",
                "LaunchpadAwakenerPayloadInterface",
            ]
        ),

        // The app's decision-making: daemon repair, which targets to inject, when displayed state has
        // gone stale, what the window's banner says. The daemon needs root and the payload only means
        // anything inside the Dock, so neither is exercised here.
        .testTarget(
            name: "LaunchpadAwakenerAppCoreTests",
            dependencies: [
                "LaunchpadAwakenerAppCore",
                "LaunchpadAwakenerShared",
                // For the one test that renders the assembled icon bundle the way the payload does.
                "LaunchpadAwakenerPrivateInterfaces",
                "LaunchpadAwakenerSpringboardCore",
                // For the stand-in daemon, which answers the same request type the real channel carries.
                .product(name: "HelperCommunication", package: "swift-helper-service"),
            ]
        ),

        // The Dock's side: the build profiles, read from the Dock binaries' facts, never from a live Dock, and
        // the client of the text input helper, against an anonymous XPC listener in the test process.
        .testTarget(
            name: "LaunchpadAwakenerPayloadCoreTests",
            dependencies: ["LaunchpadAwakenerPayloadCore", "TestingSupport"]
        ),

        // The text input channel: its messages sent through real XPC inside this process, an anonymous
        // listener standing in for the helper's Mach service. Nothing here puts a window on screen.
        .testTarget(
            name: "LaunchpadAwakenerTextInputCoreTests",
            dependencies: ["LaunchpadAwakenerTextInputCore", "LaunchpadAwakenerShared", "TestingSupport"]
        ),
    ]
)
