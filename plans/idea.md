Ubuntu LTS init scripts

Reusable, opinionated Ubuntu LTS initialization scripts, after provisioning.

The configuration used are very opinionated, it works for me but not necessarily others. Adjust the scripts so they work for you.

The scripts work for aarch64 and x86_64/amd64.

Minimal install may cause more issues than benefits, if you start a VM with Ubuntu LTS minimal, `unminimize` it.

Use system-wide user level ~/.editorconfig`

Align with Google's Bash styling guide: https://google.github.io/styleguide/shellguide.html

Use cases
1. Rancher RKE2 cluster
2. Ubuntu Server for deploying 3x-ui, WireGuard VPN, nebula overlay network
3. Ubuntu Server for Hermes Agent, OpenClaw, nanobot, etc.
