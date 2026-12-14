# Security Policy

TetherKitNext runs a privileged background component (root) and handles USB
and network traffic, so security reports are taken seriously.

## Supported versions

Only the latest release receives security fixes. The app updates itself
(Settings › Updates), so staying current is one click.

| Version | Supported |
|---|---|
| Latest release | ✅ |
| Older releases | ❌ (update first) |

## Reporting a vulnerability

**Please do not open a public issue for a security problem.**

Report it privately through GitHub: on this repository, open the **Security**
tab and click **Report a vulnerability** (GitHub private vulnerability
reporting). Include:

* what an attacker can do and under which conditions (local user, another app,
  a malicious USB device, the network);
* the affected version and macOS version;
* steps or a proof of concept, if you have one.

You will get an acknowledgement within a few days. We will agree on a
disclosure date with you, fix the issue, publish an advisory, and credit you
unless you prefer otherwise.

## Scope

In scope: the app, the privileged daemon and its XPC interface, the
command-line tool, the C/C++ driver, the self-update path (Sparkle feed and
signature checks), and the build and release workflows.

Out of scope: vulnerabilities in macOS itself or in a phone's tethering
implementation (report those to Apple or the vendor), and issues that need an
attacker who already has root on the Mac.

The project's own security review is in [docs/SECURITY-AUDIT.md](docs/SECURITY-AUDIT.md).
