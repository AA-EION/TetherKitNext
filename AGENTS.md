# AGENTS.md — TetherKitNext Implementation Reference

> This file serves as the **working memory** for AI agents and human maintainers.
> Update the corresponding sections after completing a commit. Read this file before starting any work to avoid repeating known pitfalls.
>
> **Shared-runner policy is mandatory**: before pushing anything, read [Section 10](#10-ci--shared-macos-runner-policy-mandatory-always). Every push can start macOS jobs on runners that other projects share.
>
> **Self-hosted runner**: the maintainer's Mac can run selected jobs for trusted events; see [Section 12](#12-self-hosted-macos-runner-maintainers-mac) before changing any `runs-on`.
>
> **Writing and hygiene rules are mandatory**: comments, docs, secrets and leftover files follow [Section 11](#11-comments-documentation-and-repository-hygiene-mandatory-always).
>
> **Naming**: Starting in 1.0, this project was renamed **TetherKitNext** (maintained by Issen Software Group, forked from `XiaoMiku01/TetherKit`). Identifiers in the historical entries prior to row 42 of Section 5 were batch-renamed alongside the codebase and describe behavior at the time they were written (originally named `TetherKit` / `tetherkit-cli` / `com.tetherkit.*`).

---

## 1. Project Summary

A macOS **user-space** RNDIS driver: communicates with RNDIS devices (such as Android USB tethering) over USB via `libusb`, and reads/writes raw Ethernet frames on the host side via a `feth` virtual Ethernet pair + BPF, exposing the USB device as a native network interface to macOS.

---

## 2. Empirically Verified Environment Facts (**Do Not Re-Verify; Cite Directly**)

Verified on: macOS 26.5.1 (Darwin 25.5.0), Apple Silicon `arm64`, Apple Clang 21.0.0.

### 2.1 Toolchain

| Fact | Conclusion | How Verified |
|---|---|---|
| C++23 on Apple Clang 21 | **Available**: `std::expected`, `std::byteswap`, `std::format`, `jthread`, `stop_token`, `latch`, `counting_semaphore` all compile and run | Compiled and executed |
| `std::expected` / `std::byteswap` under `-std=c++20` | **Unavailable** (C++23 library features). Project therefore requires C++23 | Compile test |
| `std::format` floating-point formatting | Depends on libc++ `std::to_chars`, which carries an availability annotation requiring **deployment target ≥ macOS 13.3** | `-mmacosx-version-min=13.0` fails with `'to_chars' is unavailable: introduced in macOS 13.3` |
| `std::hardware_destructive_interference_size` | **Do not use** on Apple libc++ (either absent or reports 256). Define explicit cache-line constants instead | Compile test |
| **Cache line size** | **128 bytes** (not 64!) `hw.cachelinesize: 128`. False-sharing padding in SPSC rings must align to 128 bytes | `sysctl hw.cachelinesize` |
| L1D cache | 65536 bytes | `sysctl hw.l1dcachesize` |
| CPU | 10 logical cores, including **4 Performance cores** (`hw.perflevel0.logicalcpu = 4`). Data-path threads request P-cores via QoS | `sysctl hw.ncpu hw.perflevel0.logicalcpu` |
| `-mcpu=apple-m1` / `-mcpu=native` | Supported, but **off by default** (see trade-offs in `cmake/Optimizations.cmake`) | Compile test |
| `ninja` | **Not assumed installed**; use default Unix Makefiles generator | `which ninja` |
| CMake | 4.3.3 on the dev machine; minimum 3.24 (`cmake_minimum_required` in `CMakeLists.txt`) | `cmake --version` |

### 2.2 `libusb`

| Fact | Conclusion |
|---|---|
| Version | 1.0.30 (`scripts/build-libusb.sh` for universal release builds, or `/opt/homebrew/opt/libusb` for local dev) |
| `pkg-config` | Available. Header path is `.../include/libusb-1.0` (handled by `FindLibUSB.cmake`) |
| Hotplug | `libusb_has_capability(LIBUSB_CAP_HAS_HOTPLUG)` returns **1** (supported) |
| Link dependencies | Darwin backend requires `IOKit`, `CoreFoundation`, and `Security` frameworks |
| **Physical USB devices** | **Do not assume a physical RNDIS device is attached when running tests.** All USB logic is abstracted behind mockable interfaces (`MockControlChannel`, `MockDataChannel`) so unit tests and benchmarks run offline |

### 2.3 BPF (Darwin)

| Fact | Conclusion |
|---|---|
| **Zero-copy BPF** | **Does not exist on Darwin.** `net/bpf.h` has **no** `BIOCSETZBUF` / `BIOCGETZMAX` / `BIOCROTZBUF` (FreeBSD has them; Darwin does not). Use classic BPF with a large `BIOCSBLEN` + batched `read()` |
| Available public ioctls | `BIOCGBLEN`(102R) `BIOCSBLEN`(102WR) `BIOCSETF`(103) `BIOCFLUSH`(104) `BIOCPROMISC`(105) `BIOCGDLT`(106) `BIOCGETIF`(107) `BIOCSETIF`(108) `BIOCSRTIMEOUT`(109) `BIOCGRTIMEOUT`(110) `BIOCGSTATS`(111) `BIOCIMMEDIATE`(112) `BIOCVERSION`(113) `BIOCGRSIG`(114) `BIOCSRSIG`(115) `BIOCGHDRCMPLT`(116) `BIOCSHDRCMPLT`(117) `BIOCGSEESENT`(118) `BIOCSSEESENT`(119) `BIOCSDLT`(120) `BIOCGDLTLIST`(121) `BIOCSETFNR`(126) |
| `struct bpf_hdr` | `{ struct BPF_TIMEVAL bh_tstamp; bpf_u_int32 bh_caplen; bpf_u_int32 bh_datalen; u_short bh_hdrlen; }` — iteration **must** advance by `bh_hdrlen`, never `sizeof(bpf_hdr)` |
| Alignment macro | `BPF_ALIGNMENT = sizeof(int32_t) = 4`, `BPF_WORDALIGN(x) = ((x)+3) & ~3` |
| Device nodes | `/dev/bpf0..3` exist initially (Darwin clones additional nodes on demand) |
| **Batch write** | ✅ **Supported (macOS 14+)**: private ioctl `BIOCSBATCHWRITE = _IOW('B',143,int) = 0x8004428f`. Buffer layout mirrors `read()` (contiguous `bpf_hdr + frame` records aligned with `BPF_WORDALIGN`) and requires `BIOCSHDRCMPLT=1`. Unsupported on macOS 13 and earlier → must probe at runtime and fall back to per-frame `write()` |
| Private ioctl numbers | `BIOCSBATCHWRITE=0x8004428f`, `BIOCSNOTSTAMP=0x80044291` (disables per-frame `microtime`), `BIOCSWRITEMAX=0x8004428c`, `BIOCSDIRECTION=0x8004428a`, `BIOCSHEADDROP=0x80044280` (moved to `net/bpf_private.h` in macOS 26, omitted from public SDK) |
| `BIOCSBLEN` cap | `sysctl debug.bpf_bufsize_cap` = **33554432 (32 MiB)**. Oversized values **do not return an error**; the kernel silently clamps the size and writes the actual value back into the `_IOWR` parameter |
| `read()` buffer length | **Must equal `bd_bufsize` exactly**, otherwise `bpfread` immediately returns `EINVAL`. Always allocate using the value written back by `BIOCSBLEN` |
| `BIOCSHDRCMPLT` | **Must be set to 1.** When 0 on `feth`, `bpfwrite` fails with `ENXIO` (`if_fake` cannot handle the `AF_UNSPEC` header-rebuild branch). Batch writes also require `BIOCSHDRCMPLT=1` |
| Max single-frame write length | `BPF_WRITE_LEEWAY = 18`; when `hdrcmplt=1`, total frame length must be ≤ interface MTU + 18 (1518 for MTU=1500) |
| `BIOCSRTIMEOUT` resolution | **10 ms** (`kern.clockrate hz=100`). Passing `{0,0}` blocks indefinitely |
| Optimal read model | `BIOCIMMEDIATE=1` + **dedicated blocking `read()` thread** (no `kqueue`). Wakes on the first arriving packet and drains all packets accumulated in the meantime in a single syscall |
| `/dev/bpf` cloning node | **Does not exist** (`ls /dev/bpf` → No such file). Must iterate `/dev/bpf%d` (`EBUSY` tries next, `ENOENT` stops; opening the last node causes XNU to clone another up to `sysctl debug.bpf_maxdevices = 256`) |
| `access_bpf` group | **Does not exist on macOS** (`/dev/bpf*` is `0600 root:wheel`; root is required) |

### 2.4 `feth` (`if_fake`)

| Fact | Conclusion |
|---|---|
| Availability | Built into macOS (`sysctl net.link.fake.*`) |
| Key sysctls | `net.link.fake.max_mtu = 2048`, `tx_headroom = 32`, `buflet_size = 512`, `qset_cnt = 4`, `link_layer_aggregation_factor = 96` |
| Creation privilege | **Requires root**: `ifconfig feth0 create` as non-root returns `SIOCIFCREATE2: Operation not permitted` |
| `struct ifdrv` | Omitted from public `net/if.h`; declared manually with `#pragma pack(4)`, `sizeof == 40` on LP64. Guarded by `static_assert` (`SIOCSDRVSPEC = 0x8028697b`, `SIOCGDRVSPEC = 0xc028697b`) |
| `net/if_fake_var.h` | Omitted from public SDK. `struct if_fake_request` = `uint64_t reserved[4]` (32 bytes, **must be all zeros**) + 128-byte union = **160 bytes total**. `IF_FAKE_S_CMD_SET_PEER = 1`, `IF_FAKE_G_CMD_GET_PEER = 1` |
| Private ABI stability | **Extremely stable**: `if_fake_var.h` has the exact same MD5 across XNU from `xnu-7195` (macOS 11) through `xnu-12377` (macOS 26); Apple's own `ifconfig fethN peer fethM` uses this ABI |
| `SET_PEER` kernel checks | Five checks (any failure returns `EINVAL`): ① `ifd_len >= 160`; ② `reserved` all zero; ③ peer is also `feth` (`IFT_ETHER`); ④ neither interface already has a peer; ⑤ caller is root |
| Data-flow semantics (`feth_output_common()`) | Frames transmitted by the host out of `feth0` arrive on `feth1` in the **input** direction; frames we `write()` to `feth1`'s BPF fd go out `feth1` and enter `feth0` as **input** to the host IP stack without looping back to `feth1`. Thus a single BPF descriptor on `feth1` handles both RX and TX |
| `BIOCSSEESENT=0` | Sets `bd_direction = BPF_D_IN`, filtering out frames we wrote into `feth1` ourselves. **Omitting this creates a packet loop** |
| `IFF_UP` requirement | `bpfwrite` checks `if ((ifp->if_flags & IFF_UP) == 0) return ENETDOWN` → `feth1` must be UP; `feth0` must also be UP for the host IP stack to process frames |
| **Creation-time sysctl snapshot** | ⚠️ `hwcsum`, `fcs`, `tso_support`, `lro`, `trailer_length`, `separate_frame_header`, and `max_mtu` are snapshotted into the interface inside `feth_clone_create()`. Changing sysctls after creation has no effect. `VerifyFethSysctls()` checks them before creating `feth` |
| Kernel-assigned MAC | `'f','e','t','h', unit>>8, unit&0xff` → `feth0 = 66:65:74:68:00:00` (`0x66` has bit 1 set → valid locally administered unicast MAC) |
| MAC assignment strategy | Assign the device's `OID_802_3_PERMANENT_ADDRESS` to the **host side** (`feth0`) before setting `IFF_UP`; **keep the kernel-assigned MAC on the driver side (`feth1`)** so IPv6 link-local addresses do not collide |
| `BIOCPROMISC` | **Not needed on `feth`**: `feth_output_common` unconditionally delivers frames to the peer and taps BPF without MAC filtering |
| DHCP | GUI registers a **persistent** `SCNetworkService` via `SCPreferences` + `_SCNetworkInterfaceCreateWithBSDName` (resolved via `dlsym`) so NetworkExtension VPNs recognize the route and ServiceOrder can be adjusted. CLI uses `sudo ipconfig set feth0 DHCP` |
| Ceiling note | Community reports note `feth` mbuf exhaustion above ~5–8 Gbps; RNDIS over USB 2.0 HS (~300 Mbps) / USB 3 (~1–2 Gbps) operates far below that ceiling |
| Public socket ioctls (`sys/sockio.h`) | `SIOCSIFFLAGS`(i,16) `SIOCGIFFLAGS`(i,17) `SIOCSIFMTU`(i,52) `SIOCSIFLLADDR`(i,60) `SIOCIFCREATE`(i,120) `SIOCIFDESTROY`(i,121) `SIOCIFCREATE2`(i,122) `SIOCSDRVSPEC`(i,123) `SIOCGDRVSPEC`(i,123) |
| `IFNAMSIZ` | 16 |

### 2.5 Development & CI Environment Constraints

- **Non-root default**: standard test runs execute without root and cannot create `feth` or open `/dev/bpf*`. Root-dependent tests must be opt-in via `TETHERKITNEXT_ROOT_TESTS=1` and skip cleanly otherwise.
- **Offline USB testing**: automated tests must never require a physical USB device attached.

---

## 3. Directory Structure

```
TetherKitNext/
├── AGENTS.md              Agent and maintainer working memory (section 10: CI policy)
├── README.md              User-facing documentation (English)
├── CONTRIBUTING.md        How to contribute, incl. the shared-runner CI rules
├── CODE_OF_CONDUCT.md     Contributor Covenant 2.1
├── SECURITY.md            Private vulnerability reporting, supported versions
├── LICENSE, NOTICE.md     MIT license; upstream attribution and third-party notices
├── CMakeLists.txt         Top-level CMake build configuration
├── .clang-format          Code formatting rules (Google style base, 100 columns)
├── .clang-tidy            Static analysis and naming rules
├── cmake/
│   ├── FindLibUSB.cmake        libusb-1.0 discovery (pkg-config + Homebrew fallback)
│   ├── CompilerWarnings.cmake  Warning flags INTERFACE target
│   ├── Sanitizers.cmake        ASan/UBSan/TSan options
│   ├── Optimizations.cmake     Data-path optimization flags and trade-offs
│   └── tetherkitnext_exports.txt  Exported-symbol allowlist for libtetherkitnext (`_tk_*`)
├── include/tetherkitnext/     Public headers (organized by module)
│   ├── common/                 Errors, logging, i18n (messages.def: all C++ user-facing strings, zh + en), rings, stats
│   ├── rndis/ usb/ net/ core/  Protocol codec + state machine, libusb transport, feth/BPF, bridge + runtime
│   └── capi/                   C ABI — sole extern "C" boundary in the project
├── src/                   C++ implementation (same modules as include/)
│   ├── version.cc.in           CMake version template
│   ├── common/ rndis/ usb/ net/ core/
│   ├── capi/                   C ABI implementation (sessions, network config, logs, orphan cleanup)
│   └── app/                    CLI entry point
├── gui/                   SwiftUI application (SwiftPM package; see docs/GUI-ARCHITECTURE.md)
│   ├── Sources/CTetherKitNext/     Module map for the C ABI (symlinked header)
│   ├── Sources/TetherKitNextIPC/   Shared between App and helper: XPC protocol, models, auth, i18n
│   ├── Sources/TetherKitNextCore/  Swift wrapper around the C ABI
│   ├── Sources/TetherKitNextHelper/  Privileged helper daemon (root, launched via SMAppService / launchd)
│   ├── Sources/TetherKitNextUIModel/ Testable UI logic (sidebar panes, interface traffic); no libtetherkitnext dependency
│   ├── Sources/TetherKitNextApp/   SwiftUI user interface
│   ├── Tests/                  TetherKitNextIPCTests, TetherKitNextUIModelTests (XCTest)
│   ├── Resources/              App-Info.plist, LaunchDaemon plist, AppIcon, third-party license texts (Sparkle)
│   └── Scripts/                Build and helper uninstall scripts
├── scripts/               libusb build, release build, CI certificate import, DMG packaging (dmg/ assets), Sparkle appcast + signature check, comment-only change check
├── .github/               CI + release workflows (SHA-pinned actions), Dependabot, release notes template, PR template, issue forms
├── tests/                 doctest unit test suite
├── benchmarks/            Lightweight benchmark harness and microbenchmarks
├── third_party/           Vendored doctest 2.4.12 (tests only) and its CMakeLists.txt
└── docs/                  Design documentation, protocol reference, benchmarks, security audit
```

Dependency direction is **strictly unidirectional**:

```
tk_common  ← (no dependencies)
   ↑
tk_rndis / tk_net / tk_usb  ← tk_common
   ↑
tk_core    ← common + rndis + net + usb
   ↑
tetherkitnext (CLI) ← core
tk_capi (C ABI)     ← core          → packaged as shared library libtetherkitnext
   ↑
gui/ (Swift)        ← libtetherkitnext
```

Swift targets only import `libtetherkitnext` (exporting only `_tk_*` symbols via `cmake/tetherkitnext_exports.txt`).

---

## 4. Coding Conventions (Enforced by `.clang-tidy`)

| Category | Convention | Example |
|---|---|---|
| Namespace | `lower_case` | `tetherkitnext`, `tetherkitnext::rndis` |
| Types (`class`/`struct`/`enum`/alias) | `CamelCase` | `RndisStateMachine`, `BpfLink` |
| Functions & Methods | `CamelCase` | `SendEncapsulatedCommand()` |
| Local variables & parameters | `lower_case` | `frame_len`, `max_transfer_size` |
| Private / protected member variables | `lower_case_` (trailing underscore) | `handle_`, `request_id_` |
| Constants (`constexpr` / enum values) | `k` + `CamelCase` | `kMaxFrameSize`, `kCacheLineSize` |
| Macros | `UPPER_CASE` | |
| Filenames | `snake_case`, `.cc` and `.h` | `spsc_ring.h`, `bpf_link.cc` |

Error-handling tiers:

- **Initialization / Control path**: `std::expected<T, Error>`, carrying `errno`, `libusb` error codes, RNDIS status codes, and localized context strings.
- **Data hot path**: **Never** return `std::expected`, never throw, never allocate heap memory. Use return counts + atomic statistics counters.

### User-Facing Strings and Localization (Chinese / English)

**Never hardcode user-facing string literals in source code**; all user-visible text goes through the localization tables:

| Aspect | C++ (Library + CLI) | Swift (GUI + Helper) |
|---|---|---|
| String table | `include/tetherkitnext/common/messages.def` (X-macro) | `gui/Sources/TetherKitNextIPC/LocalizedStrings.swift` (exhaustive `switch`) |
| Parameterized lookup | `Tr(Msg::kFoo, args...)` (`std::format` syntax) | `L(.foo, args...)` (`String(format:)` printf syntax) |
| Logging | `TETHERKITNEXT_INFO_TR(Msg::kFoo, ...)` macros | — |
| Unparameterized | `Text(Msg::kFoo)` returns `string_view` (zero allocation) | `L10n.text(.foo)` |
| Missing translation guard | Static array bounds + `common.i18n` test | **Compile-time error** (exhaustive `switch`) |
| Placeholder mismatch guard | `common.i18n` validates argument indices & types | `LocalizationTests` validates positions & types |

Three mandatory rules:

1. **Forbidden on hot paths.** `Tr()` and `L()` allocate and format; only use them on initialization and control paths. Use `Text(Msg::kFoo)` (`noexcept` table lookup) on hot paths.
2. **Placeholders in both languages must match in count, index, and type.** Use positional arguments (`{0}`/`{1}` in C++, `%1$@`/`%2$ld` in Swift) when word order differs.
3. **In Swift, always format integers with `%ld` and cast to `Int` at call sites.**

**Switching languages in the GUI must update all three targets together (`AppModel.applyLanguage`)**: Swift string table (`L10n.apply`), `libtetherkitnext` (`tk_set_language`), and the helper daemon (`setLanguage` over XPC).

---

## 5. Implementation History

Legend: `✅ Completed` `🚧 In Progress` `⬜ Not Started`

| # | Commit | Status | Notes |
|---|---|---|---|
| 1 | `chore: initialize project scaffold and build system` | ✅ | CMake + clang-format/tidy + vendored doctest + version injection |
| 2 | `feat(common): infrastructure layer` | ✅ | Error / logging / byte order / lock-free rings / stats / thread QoS |
| 3 | `feat(bench): benchmark harness and microbenchmarks` | ✅ | Built-in harness outputting Markdown to `docs/` |
| 4 | `feat(rndis): RNDIS protocol layer` | ✅ | Constants + control message codec + packet codec |
| 5 | `feat(net): feth virtual NIC and BPF link layer` | ✅ | Includes private ABI declarations and `LoopbackLink` |
| 6 | `perf(common): lock-free ring batch publishing` | ✅ | 2.4× speedup for 1514B, 5.0× for 64B |
| 7 | `feat(usb): USB transport layer` | ✅ | Device discovery / claim / control channel / async transfer pool |
| 8 | `feat(rndis): RNDIS state machine` + CTest fix | ✅ | Fixed quoted `--test-suite` CTest bug |
| 9 | `feat(core): data-path bridge` | ✅ | 3-thread model + backpressure + stats |
| 10 | `feat(app): runtime orchestration and CLI` | ✅ | Startup/teardown order, signal handling, CLI |
| 11 | `docs: design doc, protocol reference, performance guide` | ✅ | |
| 12 | `feat(capi): C ABI boundary and non-root capabilities` | ✅ | Version / preflight / device list; log ring buffer + polling |
| 13 | `refactor(core): self-hosted control thread in Runtime` | ✅ | Non-blocking `Start`, consistent snapshots, event sink |
| 14 | `feat(capi): session lifecycle, status snapshots, event polling` | ✅ | Enum alignment locked down with `static_assert` |
| 15 | `feat(capi): network configuration and orphan cleanup` | ✅ | DHCP / static IP; persistent `feth` registry |
| 16 | `build: output shared library libtetherkitnext` | ✅ | `tk_capi` as `OBJECT` library; exported symbol allowlist |
| 17 | `feat(gui): SwiftPM scaffold, C interop, and XPC protocol` | ✅ | Symlinked header to prevent drift |
| 18 | `feat(gui): privileged helper and authorization verification` | ✅ | LaunchDaemon + `AuthorizationRef` |
| 19 | `feat(gui): SwiftUI design system and main dashboard` | ✅ | Status / device / throughput / log cards |
| 20 | `feat(gui): network configuration UI` | ✅ | DHCP / static IP + active state readback |
| 21 | `build(gui): packaging scripts and GUI architecture docs` | ✅ | |
| 22 | `feat(gui): live menu bar speed and background mode` | ✅ | `MenuBarExtra` + menu-bar-only mode + adaptive polling |
| 23 | `feat(gui): in-app helper installation and uninstallation` | ✅ | Legacy AEWP installer (superseded in #36) |
| 24 | `feat(gui): application icon` | ✅ | Full `.icns` icon set |
| 25 | `feat(gui): update checker (check-only)` | ✅ | GitHub `releases/latest` + semantic version comparison |
| 26 | `feat!: rename CLI to tetherkitnext-cli` | ✅ | |
| 27 | `build(ci): add GUI build to CI` | ✅ | |
| 28 | `chore(release): v0.1.2` | ✅ | |
| 29 | `chore(release): v0.1.3 — preserve device names during active session` | ✅ | `ReconcileDeviceStrings` cache + helper busy check fix |
| 30 | `feat(i18n): full Chinese/English localization` | ✅ | ~390 C++ strings + ~220 Swift strings; `--lang`, `tk_set_language`, XPC rev 3 |
| 31 | `chore(release): v0.1.4` | ✅ | |
| 32 | `feat(gui): prompt to update helper when version mismatches App` | ✅ | Compares library version and build ID |
| 33 | `chore(release): v0.1.5` | ✅ | |
| 34 | `fix(core): park RX injection thread on futex doorbell instead of spinning on yield` | ✅ | Fixes upstream issue #5 (100% idle CPU core → ~0.03%) |
| 35 | `fix(capi): record owner PID in orphan registry; sanitize child env` + harden PR #4 | ✅ | `SCNetworkService` via `dlsym` + `SCPreferencesLock` for VPN compatibility |
| 36 | `feat!: signed universal DMG distribution + SMAppService daemon + bundled CLI` | ✅ | Removed AEWP/setuid installer; bidirectional XPC Team ID verification; universal `libusb`; Intel CI |
| 37 | `feat(gui): Swift 6, Liquid Glass redesign, menu-bar-only mode fix` | ✅ | Sidebar navigation, Settings page, fixed-width menu bar rate, `NSWindow` Dock icon policy |
| 38 | `feat(gui): automatically apply network configuration after connecting (default DHCP)` | ✅ | Reuses auth token grace period |
| 39 | `build(release): prerelease path + user-focused README` | ✅ | |
| 40 | `fix(capi): promote managed service to top of ServiceOrder when routing all traffic` | ✅ | Switches both default route and primary DNS cleanly |
| 41 | `fix(gui): detect stale background daemon across same-version rebuilds via git SHA build ID` | ✅ | |
| 42 | `feat!: rename to TetherKitNext 1.0.0; new icon; guided DMG layout; Issen Software Group` | ✅ | Preserves `HelperConstants.Legacy` (`com.tetherkit.helper`) for clean upgrades |
| 43 | `feat(gui): Touch ID confirmation for privileged actions (1.1.0)` | ✅ | `LAContext` + Team ID XPC pinning + `admin` group check; XPC rev 5 |
| 44 | `fix(gui): make background component restart reliable on first click (1.1.1)` | ✅ | `HelperInstaller.reregister()` waits for `launchd` state transition and retries |
| 45 | `feat(gui): add Spanish/Japanese/German/Korean i18n, donations, licenses sheet, and graceful disconnect (1.2.0)` | ✅ | Full 6-language L10n tables; non-blocking deadSession teardown in helper; LicensesSheet fallback; GUI supports 6 languages but the C++ library only en/zh (`Language.cValue` falls back to English); failed sessions stay visible (no forced reset to idle) |
| 46 | `security` + `feat(gui)`: local-link devices, Sparkle self-update, Simple/Detailed layouts, hardening, macOS 27 and shared-runner CI | 🚧 | Draft PR #8. (1) Local-link devices (drones, controllers, goggles, gadget boards), Sparkle self-update, Simple/Detailed layouts with opt-in auto-connect. (2) Hardening: SHA-pinned actions, spawn fd hygiene, review-driven fixes (pitfalls 37-44, 47). (3) Infrastructure: macOS 27 CI, UI snapshots, shared-runner CI policy (section 10). See docs/MACOS-27.md, docs/ADVANCED-TOOLS.md, docs/LOCAL-DEVICES.md and the SECURITY-AUDIT addendum |

### Current Status

- **Distribution**: Signed and notarized universal DMG (`scripts/build-release.sh`, shared across CI and releases). In-app updates through **Sparkle 2.10.1** (user-confirmed; EdDSA feed at `releases/latest/download/appcast.xml`, stable releases only) when the release has the `SPARKLE_ED_PRIVATE_KEY` secret and the `SPARKLE_ED_PUBLIC_KEY` variable; otherwise check-only. Security audit documented in [docs/SECURITY-AUDIT.md](docs/SECURITY-AUDIT.md).
- **Privileged Daemon**: `SMAppService` with label `com.tetherkitnext.helperd`, executed in-place from the `.app` bundle; automatically cleans up legacy `com.tetherkit.helper` installs on first run. XPC protocol revision 5.
- **Tests**: 24 CTest suites (incl. `core.peer_address`); SwiftPM suites (`TetherKitNextIPCTests`: localization, helper constants, authorization, code signing, rate formatting; `TetherKitNextUIModelTests`: panes, interface traffic, link assessment, auto-connect policy, interface style, session failure). Test names and messages are English; only test data that checks multibyte handling or the zh table itself is Chinese.
- **CI** (tiered by the shared-runner policy, section 10): Native builds and tests on `macos-15`, `macos-26`, `macos-15-intel` and `xcode-27` (macOS 27 Golden Gate), universal `.app` + DMG packaging, Intel hardware DMG installation smoke test, ThreadSanitizer, `feth` ABI gate (also on macOS 27), and a macOS 27 GUI build + launch smoke test. All third-party actions are pinned to commit SHAs (Dependabot updates them). **CodeQL** (`codeql.yml`: c-cpp, swift, actions, python; security-extended; weekly + PRs; pinned to macOS 26 / Xcode 26) and **Lint** (`lint.yml`: clang-format 18 on changed lines, blocking; clang-tidy on changed sources, advisory). **UI snapshots** (`ui-snapshots.yml`) run only on the triggers in section 10. The `CI result` job in `ci.yml` is the single required check. Section 10 says what runs when.

### GUI & Architecture Notes

**Read [docs/GUI-ARCHITECTURE.md](docs/GUI-ARCHITECTURE.md) before modifying the GUI, C ABI, or `Runtime` threading model.** It documents critical invariants that do not fail at compile time if broken (UTF-8 codepoint boundary truncation, `static_assert` enum alignment, `cp -a` symlink preservation, inside-out re-signing after `install_name_tool`, `AuthorizationRef` flags, and `SMAppService` lifecycle transitions).

---

## 6. Verification Checklist (Requires Root or Physical RNDIS Device)

### 6.1 Verified: USB Side (**No Root Required**)

1. **`libusb_open` succeeds without root on macOS.** Enumeration, opening devices, claiming interfaces, and submitting bulk/control/interrupt transfers all work as an unprivileged user (`uid 501`). Root is required **only** for `feth` creation and `/dev/bpf*`.
2. **⚠️ `libusb_kernel_driver_active() == 1` on macOS does NOT imply `libusb_claim_interface` will fail.** Empirically tested on a composite Android RNDIS device:

| Interface Signature | Matched Kernel / DriverKit Driver | `kernel_driver_active` | `libusb_claim_interface` |
|---|---|---|---|
| `02/02/ff` RNDIS Control | **None** | 0 | ✅ Succeeds |
| `0a/00/00` RNDIS Data | `AppleUserECMData` (DriverKit dext) | **1** | ✅ **Still succeeds** |
| `02/02/01` CDC-ACM Control | `AppleUSBACMControl` (kext) | 1 | ❌ `LIBUSB_ERROR_ACCESS` |
| `03/00/00` HID | `AppleUserUSBHostHIDDevice` | 1 | ❌ `LIBUSB_ERROR_ACCESS` |
| `ff/42/01` Vendor Specific | Matched | 1 | ❌ `LIBUSB_ERROR_ACCESS` |

`kernel_driver_active` only indicates that an IOKit driver **matched**, not that it seized exclusive access. `com.apple.DriverKit.AppleUserECM` matches `0a/00/00` without exclusive seizure, so `libusb_claim_interface` succeeds. **Never fail early based on `kernel_driver_active`; always attempt `libusb_claim_interface` directly.**

### 6.2 Verified: `feth` / BPF Side (**Requires Root**)

Reproduce via `sudo TETHERKITNEXT_ROOT_TESTS=1 build/bin/tetherkitnext_tests --test-suite=net.feth`.

3. **`feth` peer pairing private ABI (`SIOCSDRVSPEC` + `struct if_fake_request`)** works on macOS 11–26: create, pair, set MTU/MAC, bring `IFF_UP`, and destroy all pass.
4. **Private BPF ioctls (`BIOCSBATCHWRITE` and `BIOCSNOTSTAMP`)** both succeed on macOS 14–26.
5. **`BIOCSBLEN` effective upper limit is 32 MiB** (`debug.bpf_bufsize_cap`), not `debug.bpf_maxbufsize` (which reports 512 KiB):

| Requested `BIOCSBLEN` | Effective Value Read Back via `BIOCGBLEN` After `BIOCSETIF` |
|---|---|
| 4 KiB / 1 / 4 / 8 / 16 / 32 MiB | Applied verbatim |
| 64 MiB, 2 GiB | Silently clamped to **32 MiB** (`0x2000000`) |

6. **BPF `write()` on driver-side `feth1` delivers frames into the host IP stack on `feth0`** (verified via closed-loop ARP request/reply test in `net.feth`), and `BIOCSSEESENT=0` prevents self-loopback.
7. **End-to-end RNDIS handshake → `feth` pair creation → BPF attachment → graceful `SIGTERM` teardown** leaves zero residual `feth` interfaces.

### 6.3 Completed & Open Verification Items

Completed:

- [x] End-to-end throughput → RX 324–327 Mbps / TX 239–302 Mbps (see Section 6.4).
- [x] Closed-loop ARP round-trip test in `net.feth` (`TETHERKITNEXT_ROOT_TESTS=1`).
- [x] Android RNDIS aggregation parameters (`MaxPacketsPerMessage=10`, `MaxTransferSize=15800`).
- [x] Root cause and fix of high-load TX frame drops (see Section 6.5).
- [x] Graceful `Ctrl-C` / `SIGTERM` shutdown with `WaitForSendCapacity` verified in a real terminal.

Open items for future investigation:

- [ ] Bimodal TCP TX throughput (~240 vs. ~300 Mbps stable modes, both with 0 retransmissions).
- [ ] Bidirectional RTT inflation (0.4 ms idle → 16.6 ms under full RX load).
- [ ] Static IPv4 DNS adoption across macOS network transitions (DHCP path is verified).
- [ ] Survey of RNDIS parameters across Android OEM kernels (sampled so far: vivo with 10 packets / 15800 bytes, mainline Linux gadget with 1 packet / 1580 bytes).

### 6.4 Verified: Real-Device End-to-End (Android USB Tethering)

**Device**: vivo iQOO Z10x (`2d95:600b`, Wireless RNDIS `e0/01/03`, Android 15, USB 2.0 High-Speed). Negotiated parameters:

```
RNDIS negotiation complete: version 1.0, MTU 1500, device aggregation limit 15800 bytes / 10 packets, TX alignment 1 byte
```

(`MaxPacketsPerMessage=10`, `MaxTransferSize=15800`, `PacketAlignmentFactor=0` — 10× larger than mainline Linux gadget's `1 packet / 1580 bytes`). Note that Android randomizes the RNDIS MAC address on every session, so never cache the device MAC as a persistent identifier.

### 6.5 Fixed: High-Load TX Frame Drops

**Root cause**: `Bridge::RunTransmitExtractor` discarded the rest of a batch when the 4-slot USB bulk OUT pool was full, instead of waiting for a transfer completion.

**Fix**: `SendFrames` returns `SendOutcome{consumed, sent_frames, sent_bytes, skipped}`; when `consumed == 0` the bridge calls `WaitForSendCapacity(50ms)`, and the 4 MiB kernel BPF buffer absorbs bursts. The full analysis is in [docs/BENCHMARKS.md](docs/BENCHMARKS.md).

| Metric | Before Fix | After Fix |
|---|---:|---:|
| TetherKitNext TX frame drops | 1889 | **0** |
| TCP TX retransmissions | 3829 | **0** |
| Bidirectional concurrent TX | 4.8 Mbps | **87 Mbps** |
| Unidirectional TCP RX (regression check) | 324–327 Mbps | 326–327 Mbps |

---

## 7. Known Pitfalls and Safeguards (**Do Not Repeat**)

1. **Cache line size is 128 bytes** (`kCacheLineSize = 128`), not 64.
2. **`std::format` requires `CMAKE_OSX_DEPLOYMENT_TARGET >= 13.3`** (`std::to_chars` availability).
3. **Never use `std::hardware_destructive_interference_size` on Apple libc++.**
4. **BPF has no zero-copy (`BIOCSETZBUF`) on Darwin, but supports batch writes (`BIOCSBATCHWRITE`) on macOS 14+.**
4b. **`BpfLink::WriteFramesBatched` probes `BIOCSBATCHWRITE` at runtime** and automatically falls back to per-frame `write()` on macOS 13.
5. **`BIOCSBLEN` and `BIOCSHDRCMPLT=1` must be called before `BIOCSETIF`.**
6. **Iterate BPF buffers using `bh_hdrlen`, never `sizeof(struct bpf_hdr)`.**
7. **macOS `libusb` does not support `libusb_detach_kernel_driver`.**
8. **Never assume a physical USB device or root privileges in default unit test runs.**
9. **Never quote arguments in CMake `add_test(COMMAND ...)`** — write `--test-suite=${_suite}` without quotes so `doctest` matches the suite name.
10. **Use `FAIL_REGULAR_EXPRESSION` (not `PASS_REGULAR_EXPRESSION`) in CTest**, because `PASS_REGULAR_EXPRESSION` overrides non-zero exit codes.
11. **Time-dependent classes (`PeriodicTimer`) must accept an explicit start timestamp** rather than reading the clock inside the constructor.
12. **⚠️ Synchronous `libusb_interrupt_transfer` blocks forever on macOS**, ignoring `timeout`:
   ```
   Poll → WaitForNotification → do_sync_bulk_transfer
        → sync_transfer_wait_for_completion → handle_events → poll(∞)
   ```
   Darwin sets `USBI_TRANSFER_OS_HANDLES_TIMEOUT` while `submit_interrupt_transfer` calls `ReadPipeAsync` (the no-timeout IOKit variant). Always use a persistent **asynchronous** interrupt transfer (`UsbControlChannel::StartNotificationListener`).
13. **`timeout = 0` in `libusb` on Darwin means block indefinitely**, not non-blocking poll (`kProbeOnlyTimeoutMillis`).
14. **Omitting `BIOCSHDRCMPLT = 1` causes BPF `write()` on `feth` to fail immediately with `ENXIO`** (`Device not configured`), because `if_fake` cannot handle the `AF_UNSPEC` header-rebuild branch.
15. **`osascript ... with administrator privileges` swallows inter-process `SIGTERM` delivery.** Always verify graceful `Ctrl-C` / `SIGTERM` shutdown in a real interactive terminal (`sudo build/bin/tetherkitnext-cli`).
16. **Question "deliberately / on purpose" comments by checking orders of magnitude** (e.g., 256 frames needing 26 transfer slots against a 4-slot pool).
17. **Best-effort USB string descriptors must never overwrite cached valid names with empty strings** when a device is busy (`ReconcileDeviceStrings`), and helper busy checks must track `sessionStarting` + `runState ∈ {starting, running, stopping}`.
18. **SwiftUI does not know when global localization tables change**; bind `.id(model.languageRevision)` on root views and `AppMenuItems`, and use computed properties instead of `static let` for localized strings.
19. **Derive Dock icon visibility from `NSWindow` notifications in `AppDelegate`**, not SwiftUI `onDisappear`.
20. **Pin `TETHERKITNEXT_LANG=en` in CI scripts that grep log output.**
21. **Ad-hoc signed builds cannot register `SMAppService` daemons**; sign with an Apple Development or Developer ID identity (`TETHERKITNEXT_SIGN_IDENTITY`) when testing locally.
22. **Never hard-link private framework SPIs** (`_SCNetworkInterfaceCreateWithBSDName`); always resolve via `dlsym` with a fallback (`managed_network_service.cc`).
23. **Changing the default route alone does not switch DNS**; promote the managed `SCNetworkService` to the top of `ServiceOrder` when routing all traffic through the phone.
24. **The `SMAppService` daemon does not automatically restart when `.app` is replaced**; compare `build <git sha>` build IDs in addition to semantic versions so the UI prompts to restart the background component.
25. **Preserve legacy identifiers (`com.tetherkit.helper`, `libtetherkit*`, `"TetherKit"` service prefix) in cleanup code** during renames so upgrades clean up prior installations.
26. **`dmgbuild` background images fail to render in Finder on macOS 15/26**; `scripts/make-dmg.sh` applies the DMG window layout using Finder via AppleScript on a temporary read-write image.
27. **`SMAppService.unregister()` returning does not mean `launchd` has finished removing the job**; always use `HelperInstaller.reregister()` (which waits for state transitions and retries) to restart the daemon.
28. **macOS 26+ draws window chrome by the `LC_BUILD_VERSION` `sdk` stamp, not by what the code was compiled against.** A SwiftPM link can stamp the deployment target (14.0), so the app gets legacy chrome. `build-gui.sh` rewrites `sdk` with `vtool` (keeping `minos`) and fails if the signed app is below 26. Any other packaging path (e.g. a Homebrew formula) must do the same.
29. **Don't reintroduce a SwiftUI `Window` scene for the main window.** With a `MenuBarExtra`, SwiftUI resurrects it when the app is activated. `MainWindowController` owns an `NSWindow`; reopen via `MainWindowController.shared?.present()`. Without a window scene there is no default File ▸ Close, so keep the explicit ⌘W `CommandGroup`, and use `@AppStorage` (no `@SceneStorage`, there is no scene).
30. **`getifaddrs` byte counters (`struct if_data`) are 32-bit and wrap at 4 GiB.** Read 64-bit counters from the `NET_RT_IFLIST2` sysctl (`if_msghdr2.ifm_data`, `if_data64`); a decrease then always means the interface was recreated (`feth` pairs are, every session).
31. **Root child processes must be spawned with `POSIX_SPAWN_CLOEXEC_DEFAULT`** (`process_runner.cc`), or they inherit the daemon's BPF / socket / libusb descriptors.
32. **Pin GitHub Actions to full commit SHAs** (the signing jobs hold the Developer ID certificate and notary key) and keep `persist-credentials: false` on checkouts. Bump them via Dependabot, not by retagging.
33. **⚠️ A libusb built on macOS 27 / with the macOS 27 SDK segfaults in device enumeration on macOS 15 and 26** (`capi.basics` → `tk_list_devices`), even with `MIN_MACOS=13.3`. Found when CI's xcode-27 job shared the libusb cache with macos-15/26; root cause not yet known. Shipping builds therefore select **Xcode 26** explicitly (`Xcode_26*`, not "newest"), and the libusb cache key includes the SDK + OS version. The `macos-15` DMG smoke job (`tetherkitnext-cli --list`) catches a regression.
34. **Never persist a device's "kind" (internet vs local link).** A phone that is slow to hand out a lease or whose upstream is down would be remembered as a local device. `LinkAssessment` is recomputed from live facts every poll; addresses applied for local devices are session-only (`AppModel.sessionOnlyAddress`) and must never be written to `networkConfiguration`. Never probe internet reachability to decide it (docs/LOCAL-DEVICES.md).
35. **"Route all traffic" must follow the router, not the request.** `ConfigureManagedDhcpService(make_primary: true)` reorders services before the lease exists; `ApplyDhcp` demotes the service again when no stable router appears (`DemoteManagedNetworkService`). Keep that pairing in any new DHCP path.
36. **Learn the peer address only from on-link-only frames** (ARP sender; IPv4 to 255.255.255.255 or 224.0.0.0/24). A phone forwards internet traffic, so ordinary unicast sources are remote hosts.
37. **`tx_free_slots_` is strictly SPSC: only the libusb completion callback pushes.** The send thread must never push a slot back (two producers lose slots and the 4-slot pool drains for good); an unused slot goes to `held_tx_slot_` and is reused first.
38. **Control replies are matched by RequestId, not just type** (`StateMachine::awaited_request_id_`). A late reply to a timed-out QUERY would otherwise answer the next QUERY of the same type. RESET_CMPLT is the only completion without an id.
39. **A failed `Bridge::Start` must shut the data channel down itself**: `running_` stays false, so `Stop()` won't, and in-flight bulk IN callbacks would write into the destroyed `rx_ring_`.
40. **Each `DirectionCounters` has one writer.** RX drops seen by the injector thread go to `rx_inject_counters_` and are merged in `Bridge::Snapshot()`.
41. **The orphan registry is rewritten atomically** (temp file with `O_EXCL|O_NOFOLLOW`, then `rename`), and re-creating a known interface name takes the new owner PID; a stale dead PID would make the next startup destroy a live interface.
42. **XPC calls time out after `HelperConstants.requestTimeout`** (`HelperClient.invoke`), so a daemon that never replies cannot wedge `isBusy` and polling. Only clear the cached connection from *its own* invalidation handler.
43. **After clearing a configuration or destroying the interface, reconcile the kernel default route with configd** (`ReconcileSystemDefaultRoute`, called from `ApplyNone` and the interface-destroyed callback). Manual-mode "route all traffic" changes the kernel route behind configd's back, so configd never reinstalls the primary service's route on its own. Read `State:/Network/Global/IPv4` for the target; never cache the previous gateway (stale after a network change or helper restart), and never touch a default route through another interface (VPNs).
44. **Before talking to a device, re-enumerate and pass VID/PID with the bus address** (`AppModel.startSession`). Android re-enumerates when tethering is toggled; the C filter ANDs every given field, so a stale address can never select another device.
45. **Format changed C/C++ lines with clang-format 18 before pushing**: `git clang-format --binary clang-format-18 --extensions c,h,cc,cpp,hpp --diff origin/main` must print no hunks (the Lint workflow blocks otherwise). Don't reformat untouched code. `.clang-format` declares `NamespaceMacros: [TEST_SUITE]` so doctest suites keep their unindented bodies.
46. **CodeQL must stay on macOS 26 / Xcode 26** until CodeQL supports traced builds on macOS 27 and Swift 6.4; libusb (and, for the Swift job, the C++ library) are built before `init` so only our code is analyzed.
47. **The daemon reports `.failed` exactly once, then drops the dead session** (the next `sessionStatus` is `.idle`). Every reader of `sessionStatus` in the app must hand a failed status to `AppModel.apply(status:)`, which keeps it as `lastFailure` until the user dismisses it or starts a new session. Classify failures only by the libusb error *name* (`SessionFailureCause`), never by localized wording.
48. **Sparkle self-update invariants.** (a) `CFBundleVersion` is the Release workflow's run number and Sparkle compares it, so releases must only come from `release.yml` (another workflow's run numbers are unrelated and could go backwards). (b) The public key (`SPARKLE_ED_PUBLIC_KEY` variable) and private key (`SPARKLE_ED_PRIVATE_KEY` secret) must be a pair; the release job proves it with `scripts/verify-sparkle-signature.swift` before publishing. Never skip that step. (c) Copy `Sparkle.framework` with `ditto` and re-sign it inside-out before the app (Downloader.xpc keeps its entitlements). (d) Keep `SUAllowsAutomaticUpdates` off: updates are always user-confirmed. (e) Replacing the app does not restart the daemon; `restartHelperAfterUpdateIfNeeded()` does, only with no session running.
49. **Layouts and auto-connect.** (a) `InterfaceStylePreference.migrateIfNeeded` must run first in `AppModel.start()`: "existing install" is measured as "the preferences domain was non-empty before this launch wrote anything", and the decision is stored once (`interfaceStyleDecided`), so a new user who quit mid-setup is not later treated as existing. (b) The layout chooser comes **after** the setup assistant (the daemon must work first). (c) Auto-connect never starts a session while the Mac has Wi-Fi/Ethernet (NWPathMonitor; our `feth*` excluded; unknown = online), fires once per plug-in, treats a running/stopped session as "handled", and needs a stable 10 s offline period before failover. All of it is in `AutoConnectPolicy` (unit-tested); keep the rules there, not in views. (d) The simple window is fixed-size (`SimpleView.windowSize`); `MainWindowController.applyLayout` remembers the detailed frame across launches.
50. **Never waste shared macOS runners** (section 10). One push used to start ~35 macOS jobs (push + pull_request duplicates, a matrix per workflow, about ten pushes in a day), and a single snapshot job then queued for over half an hour. Keep PRs draft while iterating, batch pushes, test locally, don't re-run macOS jobs for cosmetic changes, and justify any new macOS job.
51. **Comments state the current why; docs describe the present; nothing secret, personal or generated is committed** (section 11). A comment or doc cleanup is proven comment-only with `scripts/check-comment-only.py` before it is pushed.

---

## 8. Common Commands

```bash
# Configure + build (warnings as errors)
cmake -S . -B build -DTETHERKITNEXT_WARNINGS_AS_ERRORS=ON && cmake --build build -j10

# Run unit tests
ctest --test-dir build --output-on-failure

# Run ThreadSanitizer on lock-free rings
cmake -S . -B build-tsan -DTETHERKITNEXT_ENABLE_TSAN=ON && cmake --build build-tsan -j10 \
  && ctest --test-dir build-tsan --output-on-failure

# Run benchmarks (must use a Release build without sanitizers)
cmake -S . -B build-rel -DCMAKE_BUILD_TYPE=Release && cmake --build build-rel -j10 \
  && ./build-rel/bin/tetherkitnext_bench

# GUI: build, test, and package (requires Xcode 26)
TETHERKITNEXT_LIB_DIR=$PWD/build/lib swift build --package-path gui
TETHERKITNEXT_LIB_DIR=$PWD/build/lib swift test  --package-path gui
./gui/Scripts/build-gui.sh

# Full release build: universal libusb + universal C++ + tests + App + DMG
./scripts/build-release.sh

# Smoke-test CLI localization (English & Chinese)
./build/bin/tetherkitnext-cli --lang en --help
./build/bin/tetherkitnext-cli --lang zh --list
ctest --test-dir build -R common.i18n --output-on-failure
```

---

## 9. Release Signing & Self-Update Setup (Maintainer's Mac) — **Open To-Do**

> **Status: not done yet.** The code for self-update (Sparkle) is in place, but no signing key exists yet, so no build updates itself. An agent running **on the maintainer's Mac** (with Xcode 26, the maintainer's Keychain and an authenticated `gh` CLI) should carry out the steps below when asked to "build, sign and publish". A cloud/Linux agent cannot do this: it needs the Keychain and `codesign`/`notarytool`.

### 9.1 What the Release workflow needs

| Name | Kind | Required for | Content |
|---|---|---|---|
| `MACOS_CERTIFICATE_P12` | secret | stable releases | base64 of the "Developer ID Application" certificate + private key exported as .p12 |
| `MACOS_CERTIFICATE_PASSWORD` | secret | stable releases | the .p12 export password |
| `NOTARY_KEY_P8` | secret | stable releases | base64 of an App Store Connect API key (.p8) |
| `NOTARY_KEY_ID` | secret | stable releases | that key's ID |
| `NOTARY_ISSUER_ID` | secret | stable releases | App Store Connect issuer ID |
| `SPARKLE_ED_PRIVATE_KEY` | secret | self-update | Sparkle EdDSA private key (export of `generate_keys -x`) |
| `SPARKLE_ED_PUBLIC_KEY` | **variable** (not secret) | self-update | the matching public key, base64 |

Check what already exists before creating anything: `gh secret list` and `gh variable list`. **Never overwrite an existing `SPARKLE_ED_*` value** without the maintainer's explicit approval: replacing the key pair strands every installed copy (they would reject all future updates and need a manual download).

### 9.2 One-time Sparkle key setup

1. Get Sparkle's tools from the exact version the app uses (2.10.1, `gui/Package.swift`). Either build the GUI once (`swift build --package-path gui`) and use `gui/.build/artifacts/sparkle/Sparkle/bin/`, or download `Sparkle-2.10.1.tar.xz` from the Sparkle GitHub release.
2. Create the key pair (stored in the login Keychain; prints the public key):
   ```bash
   gui/.build/artifacts/sparkle/Sparkle/bin/generate_keys
   ```
   If a key already exists in the Keychain, it prints that one instead: reuse it, do not create another.
3. Store both in GitHub **without the private key ever appearing in a chat, log, command line or commit**:
   ```bash
   umask 077
   gui/.build/artifacts/sparkle/Sparkle/bin/generate_keys -x "$TMPDIR/sparkle_private_key"
   gh secret set SPARKLE_ED_PRIVATE_KEY --repo AA-EION/TetherKitNext < "$TMPDIR/sparkle_private_key"
   rm -P "$TMPDIR/sparkle_private_key"
   gh variable set SPARKLE_ED_PUBLIC_KEY --repo AA-EION/TetherKitNext --body "<public key printed in step 2>"
   ```
4. Remind the maintainer to back up the Keychain item ("Private key for signing Sparkle updates"). Losing it means installed apps can never auto-update again.

### 9.3 Publishing a release

1. Bump `VERSION` in `CMakeLists.txt` (the tag must match it) and commit on `main`.
2. Tag and push: `git tag -a vX.Y.Z -m "TetherKitNext X.Y.Z" && git push origin vX.Y.Z` (a `-beta.N`/`-rc.N` suffix makes a prerelease, which gets no appcast).
3. The Release workflow builds, signs, notarizes, and for stable tags with the Sparkle key: signs the DMG, verifies it against the key inside the built app (`scripts/verify-sparkle-signature.swift`), and uploads `appcast.xml`, `TetherKitNext-X.Y.Z.dmg` and `TetherKitNext.dmg`.
4. Verify after publishing:
   ```bash
   curl -fsSL https://github.com/AA-EION/TetherKitNext/releases/latest/download/appcast.xml | head -30
   ```
   The `<sparkle:version>` must be greater than the previous release's, and the enclosure URL must download.
5. **Releases come only from `release.yml`** (pitfall 48): `CFBundleVersion` is its run number.

### 9.4 Local signed build (optional, for testing on the Mac)

```bash
export TETHERKITNEXT_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)"
export TETHERKITNEXT_SPARKLE_PUBLIC_KEY="<public key>"   # omit to build a check-only app
./scripts/build-release.sh
```

To test an update end to end, install an older signed build, publish a newer one (or serve a local appcast through `TETHERKITNEXT_SPARKLE_FEED_URL` at build time; it must be https), and use **Check for Updates…**.

---

## 10. CI & Shared macOS Runner Policy (**Mandatory, Always**)

GitHub-hosted macOS runners are shared and scarce. GitHub's documented limit is **5 concurrent macOS jobs** on Free/Pro/Team plans (50 on Enterprise), and "during periods of high demand, jobs that run on macOS runners may take longer to start." AI-driven development multiplies branches, pushes and runs. This project must stay a good neighbour **without weakening what is checked before a merge or a release**. Every agent and maintainer follows these rules; changing them needs the maintainer's explicit approval.

### 10.1 What runs when (implemented in the workflows; keep it this way)

| Trigger | macOS jobs |
|---|---|
| Docs-only change (`*.md`, `docs/`, licence, issue templates) | **None** (`ci.yml` `plan` job; CodeQL `paths-ignore`) |
| Push to a **draft** PR | **Fast set, 2 jobs**: `C++ + feth ABI · macos-26`, `Universal app + DMG`. CodeQL runs its Linux languages only; clang-tidy is skipped |
| PR **ready for review** (and pushes to it), push to `main`, weekly schedule, manual run | **Full set**: C++ + feth ABI on macos-15/26/15-intel/xcode-27, universal app, Intel/old-macOS DMG install test, macOS 27 GUI, ThreadSanitizer, CodeQL C/C++ + Swift, clang-tidy (when C++ sources changed) |
| DMG layout scripts changed (`scripts/make-dmg.sh`, `scripts/dmg/`) on a full run | + Finder DMG window check |
| `ui-snapshots` label, PR leaving draft with GUI changes, or manual run | UI snapshots (macOS 26 + 15) |
| `v*` tag | Release build (one job) |

With `MACOS_SELF_HOSTED=true`, the universal app/DMG job, the release build and the `xcode-27` jobs run on the maintainer's **self-hosted runner** for trusted events (section 12); pull requests from forks always use GitHub's runners.

- `push` triggers only on `main`; branches are covered by their PR. **Never** add `push: branches: ["**"]` back: it doubled every run.
- Concurrency groups use `github.event.pull_request.number || github.ref`, so a new push cancels the previous run of the same PR.
- `CI result` (`ci.yml` `result` job) is the single required check: it always reports, so skipped jobs never block a merge. It is an **allowlist**: only `success` and `skipped` pass. Anything else fails it, including `abandoned` (a job no runner ever picked up, seen on 2026-12-01 when the macOS queue was saturated). Never turn it back into a denylist of `failure`/`cancelled`.
- One VM per OS: build once, run unit tests and the root `feth` gate in the same job. Don't split jobs that run on the same OS without a reason.

### 10.2 Rules for agents and contributors

1. **Open PRs as draft and iterate there.** Mark ready for review only when the work is complete; that triggers the full set once.
2. **Batch pushes.** Commit freely, push related commits together. Don't push to "see if it compiles" what you can compile or test locally; on a Mac, run `ctest` and `swift test` first.
3. **Run local checks first**: clang-format on changed lines (pitfall 45), unit tests, script syntax, `actionlint` for workflow edits, and `scripts/check-comment-only.py` for comment-only changes.
4. **Docs-only or workflow-only commits that need no run**: add `[skip ci]` to the commit message (works for `push` and `pull_request`; it must be the PR's HEAD commit).
5. **Never re-run macOS jobs for cosmetic checks**, never "Re-run all jobs" for one failure (re-run the failed job only), and never re-trigger a run to "refresh" results. Don't push while a needed macOS run is still queued: it cancels that run and puts a new one at the back of the queue.
6. **UI screenshots on purpose**: request them once per batch of UI changes (label or manual run), never per push.
7. **No new macOS jobs, matrix entries, schedules or longer timeouts without a written reason** in the PR. Move anything that doesn't need macOS to Linux.
8. **Report queue time honestly.** If a macOS job is queued, say so and wait (or work on something else); don't retrigger it.

---

## 11. Comments, Documentation and Repository Hygiene (**Mandatory, Always**)

Much of this codebase was written or translated with AI agents. A repository-wide audit (December 2026) found ~60 stale or history-narrating comments, 14 "this machine" translation slips, 1,409 over-long comment lines, contradictory docs, and an unreferenced screenshot. These rules keep that from coming back. They apply to people and agents alike.

### 11.1 Code comments

1. **Explain why, not what or when.** A comment states a constraint, an invariant or a reason the code cannot show (a Darwin quirk, an ABI fact, a threading or security rule). Don't restate the next line.
2. **No change narration.** No "used to", "previously", "the old implementation", "now that", "we fixed", "back then", "regression for the bug where", dates of changes, or references to sessions, agents or reviews. State the current rule and its reason. History belongs in commit messages and PR descriptions.
3. **No issue or PR numbers as the explanation.** Write the reason ("fixed width so the menu bar item does not jitter"), not "upstream issue #1". External references that document a platform quirk are fine (e.g. libusb issue #1288).
4. **Say what is true everywhere.** Never "this machine", "on my Mac" or a single measurement stated as a universal fact. Cite the measured value with its source ("2048 on macOS 26, see section 2.4") or say "this Mac" / "the host" when that is what is meant.
5. **Plain style.** No "★ … ★" or `* Title *` banners (use a plain first line or `// MARK: -`), no "deliberately"/"on purpose" filler (pitfall 16), at most one or two **bold** words per comment, no `--` as a dash in prose (use a comma, colon, semicolon or parentheses).
6. **Line length.** C/C++ comments ≤ 100 columns (`.clang-format`); Swift comments ≤ 120; shell/YAML/Python comments ≤ 100. Wrap when you touch a comment.
7. **One home per explanation.** When the same quirk matters in several files, explain it fully once (or in a pitfall here) and point to it elsewhere ("see AGENTS.md pitfall 12").
8. **No commented-out code and no finished TODOs.** Delete them; git keeps history.
9. **Comment-only changes must be proven comment-only.** After any comment or wording cleanup, run `scripts/check-comment-only.py` (against `HEAD` for uncommitted work, or `origin/main` for a branch). It strips comments from both versions and fails on any other difference. Then run clang-format on the changed C/C++ lines (pitfall 45).

### 11.2 Documentation

1. **Docs describe the present.** No dated "Current Status (date)" headings, no "this change", no "(new)", no struck-through rows. Dated content is only for audits and reviews (e.g. SECURITY-AUDIT addenda, MACOS-27 review date).
2. **One source of truth.** Facts live in one place and other docs link to it: coding conventions (section 4), pitfalls (section 7), open verification items (section 6.3), CI policy (section 10). Don't copy them into other files.
3. **Verify against the code before writing.** Job names, file paths, versions, counts, minimums (CMake 3.24, macOS 14 to run / 15 + Xcode 26 to build), language lists (GUI: six; C++ library and CLI: English and Chinese) must match the code. When you change behaviour, update every doc that describes it in the same change.
4. **Remove, don't annotate.** When a feature or file is removed, delete its docs (or move still-true facts to a reference note) instead of adding "removed" remarks. Spike and history documents are trimmed to what is still true.
5. **No instructions that destroy content** (e.g. "regenerate by redirecting into this hand-written file").
6. **Links must resolve.** Check relative links and anchors after renaming or deleting a doc, including citations in code comments.

### 11.3 Secrets, personal data and environment values

1. **Never commit secrets**: keys, tokens, certificates (.p12, .p8, .pem, .cer, .key, .mobileprovision), Sparkle private keys, passwords, `.env` files. `.gitignore` blocks the usual files; don't override it. Workflows read secrets only from `secrets.*`, never echo them, never put them on a command line, never enable `set -x` near them; pass keys through stdin or a `RUNNER_TEMP` file that is deleted afterwards.
2. **No personal or machine-specific values in tracked files**: no `/Users/<name>`, `/home/<name>`, `/private/var/folders`, agent scratch paths (`/tmp/claude`, scratchpads), real names in signing identities, personal emails or hostnames. Use placeholders (`Developer ID Application: <Name> (<TEAMID>)`). The public donation address is a maintainer decision, not something agents add or spread.
3. **If a secret is ever committed**: stop, tell the maintainer, rotate the secret, and only then discuss rewriting history. Removing it from the tip is not enough.
4. **Scan before large pushes** of new files: a secret scanner (e.g. `detect-secrets scan --all-files`) or at least a grep for key prefixes and personal paths, over the tree and the branch's history.

### 11.4 Leftover files

1. **Nothing generated or temporary is committed**: build output, logs, screenshots, reports, plans, `.orig`/`.rej`/`.bak` files, agent notes or summaries. Agent scratch work stays outside the repository.
2. **Every committed asset is referenced** (by the README, a doc, a script or the build). Delete unreferenced images and scripts.
3. **Reports to the user go in the chat or PR, not in new Markdown files**, unless the maintainer asks for a document.

---

## 12. Self-Hosted macOS Runner (Maintainer's Mac)

GitHub's Apple Silicon queue can stay saturated for hours (on 2026-12-01 two release attempts were cancelled after ~15 min each with "The job was not acquired by Runner of type hosted"). The maintainer runs a private self-hosted runner for the jobs whose result does not depend on testing a particular older macOS.

### 12.1 What runs where (implemented in the workflows)

Opt-in: nothing uses the self-hosted runner until the repository variable **`MACOS_SELF_HOSTED` is `true`**. Jobs are matched by **capability labels** that the maintainer adds to the runner (Settings › Actions › Runners › the runner › labels), never by the host's macOS version alone:

| Runner label | Meaning | Jobs |
|---|---|---|
| `tkn-xcode26` | Xcode 26 installed as `/Applications/Xcode_26.<n>.app` (any macOS host that runs it) | Release build (`release.yml`), universal app + DMG (`ci.yml` `package`) |
| `tkn-macos27` | macOS 27 host with Xcode 27 installed as `/Applications/Xcode_27.<n>.app` | `xcode-27` entries: C++ + feth ABI on macOS 27, GUI build + launch on macOS 27 |

- **Trusted events only**: pushes, tags, schedules, manual runs, and pull requests whose head branch is in this repository. Each `runs-on` checks `github.event.pull_request.head.repo.full_name == github.repository`; never remove that check, or outside code runs on the maintainer's machine.
- **Stays on GitHub's runners**: every job that tests macOS 15 or 26 itself (C++ + feth ABI on macos-15/26/15-intel, ThreadSanitizer, the DMG install and Finder checks), CodeQL (it cannot trace builds on macOS 27, pitfall 46), clang-tidy, UI snapshots, all Linux jobs, and every job of a pull request from a fork.
- **Release builds use Xcode 26 even on a macOS 27 host** (pitfall 33). The `macos-15` DMG install job in the full CI set is what proves such a build still runs on older systems; run the full set before publishing a stable release built there.
- A label that no online runner has leaves its job waiting in the queue. Remove the label or set `MACOS_SELF_HOSTED=false` when the runner is offline or being rebuilt.

### 12.2 Machine requirements

1. **Apple hardware** running macOS (a VM in UTM, Parallels or Tart preferred over the everyday Mac). The current runner, `macos-27-dev`, is a macOS 27 machine.
2. **Xcode, named like GitHub's images**: `/Applications/Xcode_26.<n>.app` for `tkn-xcode26`, `/Applications/Xcode_27.<n>.app` for `tkn-macos27` (rename the app or symlink it). Open each once to accept the licence and install components. The workflows select Xcode by these names.
3. **Homebrew** packages: `cmake llvm libusb python gh`.
4. **Passwordless `sudo` for the runner's user**: the workflows run `xcode-select`, `sysctl` and the root `feth` tests with `sudo`.
5. **Logged-in GUI session** (automatic login for the runner user, runner installed with `./svc.sh install` as a LaunchAgent): the DMG layout is applied through Finder via AppleScript. Approve **Automation → Finder** once when macOS asks.
6. Never sleeps (System Settings › Energy), at least 60 GB free, network access to github.com, Apple's notary service and Homebrew.

### 12.3 Protection (the repository is public)

1. **Fork pull requests never reach the runner** (12.1). Also set **Settings › Actions › General › Fork pull request workflows → Require approval for all external contributors**.
2. **Repository-scoped runner** (or, at organization level, a runner group limited to this repository and to selected workflows).
3. **Dedicated machine or VM**: no personal accounts, Apple ID, browser profiles, SSH keys, cloud credentials or other repositories' runners on it. Use a dedicated standard macOS user for the runner (its only extra right is passwordless `sudo`). Keep a clean snapshot and restore it after anything suspicious, or periodically.
4. **Secrets pass through it**: the release job imports the Developer ID certificate and the notary key into a temporary keychain that is deleted at the end, and pipes the Sparkle key to `sign_update`. Treat the runner as being as sensitive as those keys: FileVault on, firewall on, automatic macOS security updates, no inbound services (no Screen Sharing or SSH exposed to the internet).
5. **Workflows stay pinned** (SHA-pinned actions, pitfall 32) and `persist-credentials: false`, so a job cannot reuse the repository token after checkout.
6. **If the machine may be compromised**: set `MACOS_SELF_HOSTED=false`, remove the runner (Settings › Actions › Runners), restore the VM from snapshot, and rotate the Developer ID certificate, the notary API key and, if a release ran there, review the Sparkle key with the maintainer (section 9).

### 12.4 Maintenance

- The runner application updates itself; keep macOS and Xcode 26 updated within the 26.x line.
- `actions/checkout` cleans the workspace, but `_work` caches grow: clear `~/actions-runner/_work/_tool` and old `_work` folders occasionally.
- Keep the labels truthful: when Xcode 26 is removed, remove `tkn-xcode26`; when the host is upgraded, revisit `tkn-macos27`. Shipping builds must keep using Xcode 26 (pitfall 33).

