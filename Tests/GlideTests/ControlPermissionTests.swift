import Foundation
import Testing
@testable import Glide

struct ControlPermissionTests {
    @Test(arguments: [
        (false, nil, ControlGrant.off), (false, true, .off), (true, nil, .full), (true, true, .full), (true, false, .someApps),
    ] as [(Bool, Bool?, ControlGrant)])
    func onlyAGrantForEveryAppCounts(trusted: Bool, allApps: Bool?, expected: ControlGrant) {
        #expect(ControlGrant(trusted: trusted, allApps: allApps) == expected)
    }

    /// A lookup that read the variable's address as the string would crash or give another value.
    @Test func constantsAreReadByName() {
        #expect(AXAccess.constant("kAXTrustedCheckOptionPrompt") == "AXTrustedCheckOptionPrompt")
        #expect(AXAccess.constant("kAXNoSuchConstant") == nil)
    }

    @Test(arguments: [
        (14, 0, ControlPage.accessibility), (26, 7, .accessibility), (27, 0, .deviceControl), (27, 2, .deviceControl),
        (27, 3, .protectionOverride), (28, 0, .protectionOverride),
    ])
    func eachMacOSNamesItsOwnPage(major: Int, minor: Int, expected: ControlPage) {
        #expect(ControlPage(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)) == expected)
    }

    /// Choose Apps is the easy wrong choice, so every text with the steps warns against it.
    @Test @MainActor func theStepsWarnAgainstChooseApps() throws {
        let page = ControlPage.protectionOverride
        let texts = [
            page.help(.off, asked: true, isAdmin: true), page.help(.off, asked: true, isAdmin: false), page.help(.someApps, asked: false, isAdmin: true),
            HealthCheck.controlProblem(.off, page: page)?.fix, HealthCheck.controlProblem(.someApps, page: page)?.fix,
            SetupCheck.problems(.link(.connected), probe: .works, mac: .init(missing: ["Accessibility"]), page: page).first?.text,
        ]
        for text in texts {
            let text = try #require(text)
            #expect(text.contains("Override System Protections (not Choose Apps)"))
            #expect(!text.localizedCaseInsensitiveContains("switch on") && !text.contains("Drag"))
        }
        #expect(page.help(.off, asked: false, isAdmin: true) == nil)
        #expect(page.help(.full, asked: true, isAdmin: true) == nil)
    }

    @Test @MainActor func olderMacOSKeepsItsWords() {
        for page in [ControlPage.accessibility, .deviceControl] {
            #expect(page.help(.off, asked: true, isAdmin: true) == nil)
            #expect(HealthCheck.controlProblem(.off, page: page)?.fix == "Turn on Glide in System Settings > Privacy & Security > \(page.title).")
            #expect(HealthCheck.controlProblem(.full, page: page) == nil)
        }
        #expect(ControlPage.accessibility.refusal("click or type", .off)
            == "Glide can't click or type because Accessibility is off. The user can turn it on in Glide's Settings > Permissions.")
        #expect(SetupCheck.problems(.link(.connected), probe: .works, mac: .init(missing: ["Accessibility"]), page: .accessibility).map(\.text)
            == ["Glide needs Accessibility. Turn it on in System Settings, then reopen Glide."])
    }

    @Test func someAppsIsNotSaidToBeOff() {
        let page = ControlPage.protectionOverride
        #expect(Dictation.reason(page.refusal("click or type", .someApps))
            == "Glide can't click or type because System & App Protection Override is not on for all apps. Turn it on in Settings > Permissions.")
        #expect(OutsideControl.missingPermissionMessage(control: .someApps, page: page, screenRecording: true)
            == "Missing permission: System & App Protection Override for all apps. Ask the user to turn it on in Glide's Settings > Permissions, then call start_control again.")
        #expect(OutsideControl.missingPermissionMessage(control: .full, page: page, screenRecording: true) == nil)
    }

    /// Resetting on macOS 27.3 deletes a grant that still works.
    @Test func resetIsNotOfferedWhereItLosesAWorkingGrant() throws {
        let control = try #require(Permission.all.first { $0.title == "Accessibility" })
        let screen = try #require(Permission.all.first { $0.title == "Screen Recording" })
        #expect(control.canReset(.accessibility) && control.canReset(.deviceControl))
        #expect(!control.canReset(.protectionOverride))
        #expect(screen.canReset(.protectionOverride))
    }
}
