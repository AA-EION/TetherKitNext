# macOS Networking Notes for `feth`

Reference notes on how macOS network services treat `feth` interfaces, with the commands used to verify each fact. They explain why the C ABI configures addresses through `IPConfiguration` and `SCNetworkService` instead of raw socket ioctls. The GUI and helper design is in [GUI-ARCHITECTURE.md](GUI-ARCHITECTURE.md).

---

## 1. Summary

| Capability | Verdict | Evidence |
|---|---|---|
| USB device enumeration | **No root needed** | `libusb` as a normal user (`uid 501`) |
| Creating `feth` interfaces | **Requires root** | `SIOCIFCREATE2` returns `EPERM` without root |
| Assigning IPv4 via `SIOCAIFADDR` | **Works** | The kernel keeps the address, but `configd` ignores it (no service, no scoped DNS, no default route) |
| Subnet / specific routes | **Works** | Generated automatically when an IPv4 address is assigned |
| System DHCP client (`IPConfiguration`) | **Works** | Acquires a lease (`State: BOUND`) on `feth0` |
| Scoped DNS and default route | **Configured automatically** | By `IPConfiguration` / `SCNetworkService` |
| Overriding the global default route | **Needs an explicit step** | Only when a higher-priority interface is already online |

---

## 2. `feth` Has No IOKit Node

This is the common root cause of most macOS networking quirks with `feth`.

`if_fake` (`feth`) interfaces are created via `SIOCIFCREATE` and `ifnet_attach`. They do not register an IOKit `IONetworkInterface` provider.

```
IOKit IONetworkInterface:  en0-en7, anpi0/1/3, vmenet0/1   (no feth)
NetworkInterfaces.plist:   0 occurrences of feth
ipconfig getiflist:        en4 en5 en6 bridge0 en0 en7     (no feth until a service is attached)
SCDynamicStore:            State:/Network/Interface/feth0/Link is present
```

`configd`'s dynamic store sees `feth` link state (fed by routing sockets and kernel events). `SCNetworkInterfaceCopyAll()` does not enumerate `feth`, because it walks the IOKit registry.

---

## 3. Service Registration

### 3.1 Persistent `SCPreferences` + `SCNetworkService` (used)

`SCNetworkInterfaceCopyAll()` omitting `feth` does not prevent constructing an `SCNetworkInterfaceRef`. `SystemConfiguration` has a long-standing SPI that builds an interface object from a BSD name using `SIOCGIFFLAGS`, without touching IOKit:

```c
SCNetworkInterfaceRef
_SCNetworkInterfaceCreateWithBSDName(CFAllocatorRef allocator,
                                     CFStringRef    bsdName,
                                     UInt32         flags);
```

With that reference, the public APIs (`SCNetworkServiceCreate`, `SCNetworkSetAddService`, `SCPreferencesCommitChanges`) register `feth` as a service visible in System Settings > Network and in `networksetup -listallnetworkservices`. The SPI is resolved through `dlsym` with a fallback (AGENTS.md pitfall 22).

Why a persistent service matters: `ipconfig set feth0 DHCP` alone creates a transient `State:`-only service without a `Setup:` entry. Ordinary socket traffic works, but NetworkExtension VPN packet-tunnel providers (FortiClient, for example) refuse to use an underlying interface that has no registered `Setup:` service and fail with "No network route to host". Registering a persistent `SCNetworkService` fixes this (`src/capi/managed_network_service.cc`).

### 3.2 Injecting service keys into `SCDynamicStore` (does not work)

Writing `State:/Network/Service/<uuid>/IPv4` and `/DNS` directly into `SCDynamicStore` is ignored. `IPMonitor` only honors `State:` service entries that belong to a service instantiated from `Setup:` or registered by `IPConfiguration` itself; `scutil --dns` never adopts the injected resolvers.

---

## 4. Network Configuration Capabilities

### 4.1 Kernel-level configuration (`SIOCAIFADDR`)

- Assigning IPv4 addresses and netmasks via `SIOCAIFADDR` works and persists without `configd` removing them.
- Subnet routes and interface-scoped default routes (`RTF_IFSCOPE`) work as expected.
- `configd` ignores these addresses, so they are not enough on their own.

### 4.2 DHCP via the system `IPConfiguration` client

macOS's built-in `IPConfiguration` agent supports `feth` interfaces directly:

```bash
sudo ipconfig set feth9 DHCP     # exit=0
ipconfig getiflist               # ... feth9 appears immediately
ipconfig getsummary feth9        # ConfigMethod: DHCP, ServiceID: DHCP-feth9
```

`ipconfig getiflist` lists only interfaces that currently have an active IPConfiguration service attached, not all configurable interfaces. A physical Thunderbolt Ethernet card is absent until configured as well.

### 4.3 What one command provides

When `feth0` is paired with `feth1` and connected to a phone's DHCP server, `sudo ipconfig set feth0 DHCP` completes four steps:

| Outcome | Verification |
|---|---|
| Acquires an IPv4 lease | `ipconfig getifaddr feth0` returns an address (`State: BOUND`) |
| Configures scoped DNS | `scutil --dns` shows `nameserver ... if_index (feth0) ... Scoped` |
| Installs a scoped default route | `netstat -rn` shows `default <router> UGScIg feth0` |
| Publishes the service to `SCDynamicStore` | `State:/Network/Service/.../{DHCP,DNS,IPv4}` (`IsPublished: TRUE`) |

### 4.4 Taking over the global default route

If the Mac already has another primary interface (such as Wi-Fi), `feth0` receives a scoped default route and unbound traffic keeps using the primary interface. With "Route all traffic through this interface", the helper updates the default route and promotes the managed service in `ServiceOrder`:

```bash
sudo route -n change default $(ipconfig getoption feth0 router)
```

### 4.5 Consequences for the implementation

Because `IPConfiguration` and `SCNetworkService` handle leases, DNS publishing and route installation, TetherKitNext has no user-space DHCP state machine. Teardown clears the `SCNetworkService` or runs `sudo ipconfig set feth0 NONE`. Interface names that must be destroyed after a crash are recorded in `/var/run/tetherkitnext-interfaces` (`src/capi/orphan_cleanup.cc`).

---

## 5. Verification Commands

```bash
# Check whether feth appears in IOKit (expected: absent)
ioreg -c IONetworkInterface -r -d1 | grep '"BSD Name"' | sort -u

# Verify IPConfiguration accepts feth (expected: exit=0 and appears in getiflist)
sudo ifconfig feth9 create
sudo ipconfig set feth9 DHCP && ipconfig getiflist
sudo ipconfig set feth9 NONE && sudo ifconfig feth9 destroy

# End-to-end check on a live RNDIS session
sudo ipconfig set feth0 DHCP
ipconfig getifaddr feth0                     # lease IP
scutil --dns | grep -A3 feth0                # scoped DNS (lower section; do not truncate with head)
netstat -rn -f inet | grep -E "^default"     # scoped default route
ipconfig getsummary feth0 | grep -E "State|IsPublished|Router"
sudo ipconfig set feth0 NONE                 # teardown

# Verify SIOCAIFADDR address assignment on feth (expected: succeeds)
sudo ifconfig feth9 create
sudo ifconfig feth9 inet 10.99.99.1 netmask 255.255.255.0 up
netstat -rn -f inet | grep 10.99.99
sudo ifconfig feth9 destroy
```

A trailing `!` on interface routes in `netstat -rn` output marks a scoped route (`RTF_IFSCOPE`), not an error. Standard `en0` and `bridge` routes carry it as well.
