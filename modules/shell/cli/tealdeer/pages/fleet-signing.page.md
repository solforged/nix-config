# fleet-signing

> Local commits stay unsigned until push. Sign only the outgoing work you reviewed.

- Inspect outgoing commits and signature status on a tracking branch:

`git log --format='%h %G? %s' '@{upstream}..HEAD'`

- Sign the outgoing commits, then verify the new tip:

`git sign && git verify-commit HEAD`

- Push the signed branch:

`git push`

- Check for a signed update on sigil without activating it:

`sudo nix-config-auto-update --check-only`

- Read phone approval and trusted signer instructions:

`fleet-doc signing`
