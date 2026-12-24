// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Sleepless",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Sleepless", targets: ["Sleepless"])],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "3.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "Sleepless",
            dependencies: [.product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")],
            path: ".",
            exclude: [
                "assets", "build", "tests", "CHANGELOG.md", "CONTRIBUTING.md", "GLOSSARY.md",
                "Info.plist", "KeyboardShortcuts-LICENSE.txt", "LICENSE", "README.md",
                "SCHEDULING.zh-CN.md", "SECURITY.md", "build.sh", "schedule.example.json",
                "sleepless", "sleepless.sudoers.template",
            ],
            sources: [
                "App.swift", "Diagnostics.swift", "InteractionSounds.swift", "WakeSession.swift", "Schedule.swift", "CLI.swift", "LidWarning.swift", "TemporaryWake.swift",
                "WakeModePicker.swift", "WeeklyPlanEditor.swift", "PowerActions.swift", "PowerShortcuts.swift",
                "SettingsWindow.swift", "PowerIntents.swift", "PowerCommand.swift",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PowerKeyReleaseTests",
            dependencies: ["Sleepless"],
            path: "tests",
            exclude: ["LidWarningTests.swift", "ScheduleTests.swift", "TemporaryWakeTests.swift"],
            sources: ["PowerKeyReleaseTests.swift", "PowerCommandTests.swift", "WakePickerTests.swift", "WakeSessionTests.swift"]
        ),
    ]
)
