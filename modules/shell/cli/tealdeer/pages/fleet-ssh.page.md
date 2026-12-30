# fleet-ssh

> OpenSSH uses TCP 22 on the tailnet. Tern remote uses UDP 8376 and a separate key list. Leave Tailscale SSH and macOS Remote Login off.

- Check the tailnet and published services:

`tailscale status; tailscale serve status`

- Check the SSH agent on a controller, then trace a connection:

`ssh-add -L; ssh -vvv {{sigil}}`

- Inspect the macOS listener behind Tailscale Serve:

`sudo launchctl print system/org.nixos.nix-config-tailnet-sshd`

- Inspect the NixOS OpenSSH listener and the Tern user service:

`systemctl status sshd; systemctl --user status tern-remote`

- Read the controller, leaf and YubiKey recovery instructions:

`fleet-doc signing`
