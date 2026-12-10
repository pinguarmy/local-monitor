import Foundation

// Rules of the launch-argument harness that can be checked without a window.

func runHarnessRuleChecks(_ check: (Bool, String) -> Void) {
    // Interaction test: a panel that is still shown fails only where it could have closed.
    for locked in [false, true] {
        for asleep in [false, true] {
            let name = "locked=\(locked) asleep=\(asleep)"
            check(PanelCloseVerdict.judge(stillShown: false, screenLocked: locked, displayAsleep: asleep) == .closed,
                  "a closed panel is closed \(name)")
            let stuck = PanelCloseVerdict.judge(stillShown: true, screenLocked: locked, displayAsleep: asleep)
            let expected: PanelCloseVerdict = locked || asleep ? .unverified : .failed
            check(stuck == expected, "a panel that is still shown \(name)")
        }
    }
    check(PanelCloseVerdict.closed.passes && PanelCloseVerdict.unverified.passes && !PanelCloseVerdict.failed.passes,
          "only a panel that stays open in a session that can draw fails the test")

    check(HarnessOptions(arguments: ["app", "--hover-test", "20"]).hoverTestSeconds == 20
            && HarnessOptions(arguments: ["app", "--hover-test", "900"]).hoverTestSeconds == 120, "hover test window, capped")
    check(HarnessOptions(arguments: ["app", "--memory-view", "map"]).memoryView == .map
            && HarnessOptions(arguments: ["app", "--memory-view", "list"]).memoryView == .list
            && HarnessOptions(arguments: ["app", "--memory-view", "tiles"]).memoryView == nil
            && HarnessOptions(arguments: ["app"]).memoryView == nil, "--memory-view parsed")
    check(HarnessOptions(arguments: ["app"]).hoverTestSeconds == nil
            && HarnessOptions(arguments: ["app", "--hover-test"]).hoverTestSeconds == nil
            && HarnessOptions(arguments: ["app", "--hover-test", "0"]).hoverTestSeconds == nil
            && HarnessOptions(arguments: ["app", "--hover-test", "soon"]).hoverTestSeconds == nil, "no hover test without a window")
}
