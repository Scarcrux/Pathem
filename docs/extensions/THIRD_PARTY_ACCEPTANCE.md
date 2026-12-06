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
