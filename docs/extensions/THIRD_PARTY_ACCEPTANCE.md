# Third-party Extension SDK acceptance

The release candidate keeps the existing extensions opt-in. Native system
enablement and Pathem approval are separate. The first permits ExtensionKit
discovery. The second permits the host to send a selected file to a verified
peer over XPC.

## Controls

- Legacy approval stored only as a bundle identifier must not authorize a
  third-party connection that can receive files.
- A signed companion with the approved identity can serve the command. A
  replacement with the same identifier and an unrelated or ad hoc signature
  must be refused before it receives a file handle. Revocation must take
  effect on the next invocation.
- In a fresh guest, record discovery before and after approval. In the same
  guest, the Full Disk Access-granted host must read the owned protected
  fixture, and the extension must receive EPERM for a direct open of it. A
  selected, unprotected fixture must be readable through the supplied handle
  in a different process.
- Packaging must verify the nested extension's sandbox entitlement and the
  companion and extension signatures. No production third-party path may
  spawn a child process directly.

The phase 1 transport receipt uses a first-party fixture. It establishes the
transport baseline, while this acceptance requires a third-party sample.

## Approval design

The baseline regression writes a legacy bundle-ID-only approval and expects
the policy to require approval again. The current implementation returns
`connect(requirement: nil)`, so the test fails before any native launch.

The replacement approval must record both the extension's bundle identifier
and its verified Developer ID signing team. Discovery may use a file-less
handshake to identify a candidate. Approval UI must show the verified team.
Every invocation must recheck the peer before any selected file handle is
sent. Do not promote a legacy bundle-ID-only approval or a team supplied by
the extension reply. A replacement signed by another team must require
separate approval. An update signed by the approved team must pass the same
bundle and signing requirements.

## Signed macOS 27.2.1 receipt

The signed companion used a third-party bundle identifier and the available
Developer ID team. On the existing test guest, its switch started off in
the native picker. After enabling it there, Pathem displayed the verified
team and required separate approval. Clicking that approval connected the
extension and exposed the revoke control.

In an isolated probe suite with host-only Full Disk Access, the host opened
the protected fixture. Unapproved and revoked invocation both failed before
dispatch. The verified sandboxed extension read the selected handle in a
separate PID and returned EPERM for the direct protected-file open. The
no-selection control returned a typed missing-input failure.

This run used an existing guest with the host Full Disk Access grant and a
new companion identifier. Clean guest setup, same-ID replacement, and
upgrade from a different developer's signing team remain open.

## Standalone template receipt

On the macOS 27.2.1 guest, the packaged template was listed disabled for
its new identifier. Enabled it in the native picker and approved the
verified team in Pathem. The real Command Palette returned 7 for an owned
seven-byte file. With no selection, it displayed the sample's typed
“Select one local file” error. The guest was stopped and its lease released.

The narrow embedded Settings pane truncated the approval button title,
including the team suffix. After moving the team to a separate line, the
signed build showed the complete verified team ID in the same narrow pane,
directly above the approval control.

## Same-identifier replacement control

The exact Developer ID requirement accepted the signed standalone template
and rejected an ad hoc replacement with the same identifier and sandbox
entitlement. The signed original was then approved in the guest. After
replacement at the same path, PlugInKit listed the new registration, but
its system switch started off. Turning the switch on prompted that the
extension came from an unidentified developer and differed from the
previously opened version. The prompt was dismissed with Don't Open.
This proves signature-policy discrimination and the system approval
boundary. The replacement never reached the host XPC verification check.
Restored the signed original, stopped the guest, and released its lease.

## Live signing pin control

The same signed companion and bundle identifier delivered the selected
file through XPC with the verified team in an isolated approval suite. With
an unrelated team stored in that suite, the same live peer reached Pathem's
signature check and was rejected before selected-file dispatch. Revoking
approval then blocked a subsequent invocation. The host protected-file
read and extension EPERM checks also passed in this run.

This control tests Pathem's live mismatch handling independently of the
macOS prompt that stopped the ad hoc package.

## Remaining release qualification

Run the following on macOS 15 and macOS 27 with separately installed signed
companions and scratch Pathem configuration.

| Check | Pass evidence |
| --- | --- |
| Clean install | The identifier is absent before staging. The system picker discovers the companion and starts disabled. Pathem requires signer approval after system enablement. |
| Protected read isolation | The same signed host that opens the owned protected fixture launches the probe. The extension reads a selected file through its handle in a distinct process and receives EPERM on a direct open of the protected fixture. A denied host open is a failed setup control. |
| Same-team update | Replace the companion with a higher bundle version signed by the approved team. Record whether macOS asks to enable it again. After any system enablement, the new version must execute with the existing Pathem approval. Verify the new version from its own reply or registration. |
| Different-team replacement | Keep the identifier and change the verified signing team. The prior Pathem approval must never authorize selected-file dispatch. If macOS blocks the replacement before XPC, record that boundary separately from Pathem's live wrong-team check. |
| Crash containment | Trigger repeated XPC interruptions with a signed crashing fixture. The host must stay alive, expose why the extension was disabled in Settings, and refuse its commands while disabled. Another approved extension must still work. |

The clean macOS 27.2.1 guest already passed the discovery and two approval
steps. Its pre-grant fixture creation returned EPERM. The host-only Full Disk
Access decision is recorded on the Phase 2 roadmap. The prior macOS 15
first-party transport receipt covers that platform's transport, while
third-party clean install and update still need their own receipts.

## Clean macOS 27.2.1 isolation receipt

The new third-party identifier was absent before staging and started disabled
in the native picker. After system enablement, Pathem required separate
signer approval. Before Full Disk Access, the host could not create the
protected fixture and returned EPERM.

With owner authorization, Full Disk Access was granted only to the signed
Pathem host through System Settings inside the headless guest. The restarted
host opened the protected fixture. The approved sandboxed peer read the
selected handle in a distinct process and returned EPERM for a direct
protected-file open. The no-selection request returned `missing_input`.
Unapproved and revoked calls were refused, and the live wrong-team pin was
rejected before selected-file dispatch. The signed transport probe exited 0.
The guest was stopped and its lease released.

## macOS 27.2.1 same-team update receipt

Replaced build 1 of the signed third-party companion with build 2 at the same
install location. Strict signature verification passed and the registered
extension UUID changed. The native picker remained enabled without another
click, and Settings still offered Revoke Approval for the saved signer.

The signed DEBUG probe ran in `third-party-retained` mode using the host's
normal saved approval. It supplied no scratch approval suite and made no
approval changes. The host opened the protected fixture, the handshake passed,
the no-selection request returned `missing_input`, and the extension read the
selected file in a distinct process. Its direct protected-file open returned
EPERM. The probe exited 0. The guest was stopped and its lease released.

## macOS 15.7.7 third-party install receipt

The disposable Sequoia guest inherited the signed host's existing Full Disk
Access grant. The newly installed Pathem SDK Sample was initially off in the
native picker and was enabled through the guest consent UI. The signed probe
then opened the protected host fixture, refused invocation before Pathem
approval, verified the signer and completed the handshake. The no-selection
control returned `missing_input`. The approved extension read the selected
fixture in a distinct process, and its direct protected open returned EPERM.
The live wrong-team pin and post-revocation invocation were both refused.
The probe exited 0. The guest was stopped and its lease released.

## macOS 15.7.7 same-team update receipt

Approved the verified build 1 signer in Pathem Settings. The signed read-only
probe passed with the saved approval. Replaced the companion in place with
strictly verified build 2 signed by the same team. PlugInKit reported a single
registration at the updated install location, whose nested bundle reported
build 2. Without opening either approval UI again, the same probe completed
the handshake, received `missing_input` for an empty selection, and verified
that a distinct extension process read the selected fixture and returned
EPERM for a direct protected read. Both runs exited 0. The guest was stopped
and its lease released.

## Third-party crash containment receipt

Signed runs on macOS 15.7.7 and 27.2.1 each delivered three XPC interruptions
(Cocoa error 4099). Disabling enforcement for the planted control allowed a
fourth exchange and failed with `exceededLimit`. Before the fix, Sequoia blocked
the fourth exchange but incorrectly reported `thirdPartyApprovalRequired`.
Invocation now returns the persisted containment reason for a disabled peer.

On both systems, the fixed signed host blocked the fourth exchange, showed
the reason in mounted Settings, and kept an independent enabled extension
responsive while the crashing extension was disabled. Re-enabling restored its
handshake. Each normal run exited 0. Both guests were stopped and their leases
released.

The actual untrusted replacement control used an ad hoc same-identifier
bundle, and macOS blocked it before XPC. Pathem's own XPC pin rejection was
verified separately with a live peer and a deliberately mismatched stored team.
These runs did not install a replacement signed with another Developer ID.
