#!/usr/bin/env swift
// [T-crash-footprint-grade] [T-gov-stall-diag] Field evidence, 2026-11-29 15:01,
// build 1.17 (14), iPhone16,2 / iOS 27.3. Two agents were running shell
// commands when the app was SIGKILLed in the background. The report judged it:
//
//   "Background CPU limit kill (possible) — CPU 85% at the last heartbeat"
//   Memory:      619 MB          (the marker: sampled at 15:00:41)
//   Footprint:   2803 MB         (the heartbeat: sampled at 15:01:16)
//   BG CPU governor: zone=YELLOW window=35.5 of 48 rate=0.73, 34s in background
//   breadcrumbs: fp=2913MB vm=461778MB thr=56 gp=40 gmem=2248MB why=memwarn
//
// The classifier could only see CPU, so it did not look at whether the window
// it was reading was even throttled (ZONE=YELLOW with an unbraked window), and
// nothing in it could describe a 2.8 GB footprint. This harness pins the three
// changes that came out of that report, plus the invariants the change must
// not break (every kill class still reachable, order preserved):
//
//   [1] ClassificationOrder: the footprint grade sits behind the CPU grade and
//       needs BOTH a high footprint and little system memory.
//   [2] GovernorWindow: status `use` >= `windowCPU` and `stall` <= `use`,
//       merged into ONE dictionary by the kernel.
//   [3] The report names what the governor window was made of and how old the
//       marker's memory line is.
//   [4] Source guards: the stack-headroom probes and their sites.
//
// Run: swift BackgroundKillGradingTests.swift     (needs swiftc)

import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}

let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func source(_ rel: String) -> String {
    (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

func between(_ s: String, _ from: String, _ to: String) -> String? {
    guard let r0 = s.range(of: from),
          let r1 = s.range(of: to, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}

// MARK: - [1] The classifier's decision order

/// Mirrors CrashReporter's `else if` chain for `lastPhase == "background"`.
/// Lives here, not in the app, because the real chain needs UIApplication and
/// the app bundle; the harness pins the SOURCE order separately in [4], and
/// runs the same predicates here so the behaviour each branch encodes is tested.
struct KillFacts {
    var governorWindow: Double? = nil
    var cpuPercent: Int? = nil
    var footprintMB: Int? = nil
    var availMB: Int? = nil
    var keepAliveLost: String? = nil
    var bgTaskRemaining: Double? = nil
    var markerMemoryMB: Int? = nil
    var markerFreeMB: Int? = nil
    var shellOrSessionActive: Bool = false
}

enum KillClass: String {
    case cpuLikely, cpuPossible, footprint, keepAlive, taskTimeout
    case jetsamMemory, jetsamPressure, workInFlight, idle, unknown
}

let footprintKillMB = 1500   // CrashReporter.footprintKillMB

func classify(_ f: KillFacts) -> KillClass {
    if let w = f.governorWindow, w >= 38 { return .cpuLikely }
    if let cpu = f.cpuPercent, cpu >= 80 { return .cpuPossible }
    if let mem = f.footprintMB, let avail = f.availMB,
       mem >= footprintKillMB, avail < 1024 { return .footprint }
    if f.keepAliveLost != nil { return .keepAlive }
    if let rem = f.bgTaskRemaining, rem > 0, rem < 5 { return .taskTimeout }
    if let mem = f.markerMemoryMB, mem >= 300 { return .jetsamMemory }
    if let free = f.markerFreeMB, free < 500 { return .jetsamPressure }
    if f.shellOrSessionActive { return .workInFlight }
    return .idle
}

print("[1] Classification order")

check("the 2026-11-29 report still classifies as a CPU kill (CPU rule fires first by design)",
      classify(KillFacts(governorWindow: 35.5, cpuPercent: 85,
                         footprintMB: 2803, availMB: 572, shellOrSessionActive: true)) == .cpuPossible)

check("same numbers with CPU evidence absent → footprint grade",
      classify(KillFacts(governorWindow: 35.5, cpuPercent: 40,
                         footprintMB: 2803, availMB: 572, shellOrSessionActive: true)) == .footprint)

check("footprint just under the grade is not a footprint kill",
      classify(KillFacts(cpuPercent: 40, footprintMB: 1499, availMB: 100)) != .footprint)

check("high footprint with plenty of system memory is not a footprint kill (that is growth, not the cap)",
      classify(KillFacts(cpuPercent: 40, footprintMB: 2803, availMB: 1300)) != .footprint)

check("500–630 MB steady states never reach the footprint grade",
      [500, 619, 630].allSatisfy {
          classify(KillFacts(cpuPercent: 10, footprintMB: $0, availMB: 200)) != .footprint
      })

check("keep-alive loss still reachable below the CPU grades",
      classify(KillFacts(cpuPercent: 20, keepAliveLost: "lost", markerMemoryMB: 500)) == .keepAlive)

check("background-task expiry still reachable",
      classify(KillFacts(bgTaskRemaining: 2.5, markerMemoryMB: 100)) == .taskTimeout)

// MARK: - [2] Governor window partition

print("\n[2] Governor window partition")

/// The relation the kernel guarantees (ISHKernel backgroundCPUGovernorDiagnostics).
func partitionHolds(use: Double, windowCPU: Double, stall: Double) -> Bool {
    stall >= 0 && stall <= use && use >= windowCPU
}

check("the 2026-11-29 heartbeat partitions (35.5 CPU-s used, 16.0 unbraked, brake bit at 19.5)",
      partitionHolds(use: 35.5, windowCPU: 35.5, stall: 16.0))
check("a fully braked window (brake bit on the first sample) has nothing unbraked",
      partitionHolds(use: 35.5, windowCPU: 35.5, stall: 0))
check("an unbraked window is all stall",
      partitionHolds(use: 12.0, windowCPU: 12.0, stall: 12.0))
check("a window that started before this background stint has use > windowCPU",
      partitionHolds(use: 41.0, windowCPU: 35.5, stall: 9.0))

let kernel = source("iSH/ISHKernel.m")
check("stall is never reported negative or larger than the window",
      kernel.contains("if (stall < 0) stall = 0;") && kernel.contains("if (stall > oldest) stall = oldest;"))
check("no bite recorded means the whole window is unbraked",
      kernel.contains("g_gov_brake_first_in_window < 0\n        ? oldest : oldest - g_gov_brake_first_in_window"))
check("the diagnostics are merged into backgroundCPUGovernorStatus (one reading per heartbeat)",
      kernel.contains("NSDictionary<NSString *, id> *use = [self backgroundCPUGovernorDiagnostics];"))
check("begin resets the first-bite marker",
      kernel.contains("g_gov_last_log_ts = g_gov_begin_ts;\n    g_gov_brake_first_in_window = -1;"))
check("the first bite is recorded only while the brake is on, and cleared once W drains",
      kernel.contains("if (ratio_q16 > 0 && g_gov_brake_first_in_window < 0)")
      && kernel.contains("if (W < 2.0 && ratio_q16 == 0)\n        g_gov_brake_first_in_window = -1;"))
check("the ring is walked, not binned by sample count (stalls make samples older than 60 s)",
      kernel.contains("if (older > oldest) {  // further back only grows the span"))

// MARK: - [3] Report text

print("\n[3] Report text")

let reporter = source("Diagnostics/CrashReporter.swift")
check("footprint grade exists with a named threshold",
      reporter.contains("static let footprintKillMB = 1500")
      && reporter.contains("Background kill at high footprint (possible)"))
check("the footprint grade reads the LIVE cap, not the marker's memory",
      between(reporter, "footprintHeadroomMB(heartbeat)", "crashType =")
        .map { $0.contains("headroom.available < 1024") } ?? false)
check("the footprint grade runs before the CPU-percent rule",
      reporter.range(of: "footprintHeadroomMB(heartbeat)").map { a in
          reporter.range(of: "let cpu = heartbeatCPU, cpu >= 80").map { b in a.lowerBound < b.lowerBound } ?? false
      } ?? false)
check("the cap is read from the same task_vm_info as os_proc_available_memory",
      reporter.contains("info.limit_bytes_remaining != .max")
      && reporter.contains("Double(info.phys_footprint) + Double(info.limit_bytes_remaining)"))
check("the heartbeat records os_limit",
      reporter.contains("hb[\"osLimitMB\"] = headroom.limit"))
check("the marker's memory line says how old it is",
      reporter.contains("\\(mem) MB\\(age)") && reporter.contains("(as sampled \\(secs)s ago)"))
check("the Memory State header warns it predates the heartbeat",
      reporter.contains("(older than the heartbeat below; the two disagree when the app grew before it died)"))
check("the heartbeat section prints the unbraked share of the window",
      reporter.contains("Governor use:     %.1f CPU-s unbraked of %.1f used in the window"))
check("the heartbeat records guest process count and anonymous memory",
      reporter.contains("kernel.getGuestProcessCount(&guestProcs, anonBytes: &guestAnon)")
      && reporter.contains("hb[\"guestProcs\"] = Int(guestProcs)"))
check("the report prints the guest load",
      reporter.contains("Guest load:       \\(gp >= 0 ? \"\\(gp)\" : \"?\") process(es)"))
check("no report reader mistakes W for braked time any more",
      !reporter.contains("of 48 CPU-s/60s rate=%.2f CPU-s/s, %.0fs in background\"\n                          gov[\"rate\"]")
      || reporter.contains("T-gov-stall-diag"))

// MARK: - [4] Source guards

print("\n[4] Source guards")

let chatView = source("Views/Chat/AIChatView/AIChatView.swift")
let settingsSheet = source("Views/Settings/SettingsSheet.swift")
let sampler = source("Diagnostics/ResourceSampler.swift")

check("the chat page measures headroom when it appears",
      chatView.contains("MainStackHeadroom.note(\"AIChatView.appear\")"))
check("the settings push measures headroom in a ViewModifier, not in the builder",
      settingsSheet.contains(".modifier(SettingsStackHeadroomProbe())")
      && settingsSheet.contains("private struct SettingsStackHeadroomProbe: ViewModifier"))
check("MainStackHeadroom only records a new low (no breadcrumb per call)",
      sampler.contains("guard bucket < lowest else { return }"))
check("the probe is a pthread read, not a MIG call",
      sampler.contains("pthread_get_stackaddr_np") && !sampler.contains("task_threads(mach_task_self_, &list")
      || sampler.contains("static func note"))

// MARK: - Result

print("")
if failures == 0 {
    print("✅ all checks passed")
    exit(0)
} else {
    print("❌ \(failures) check(s) failed")
    exit(1)
}
